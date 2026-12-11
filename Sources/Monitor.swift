import CFNetwork
import Foundation
import Security
import SystemConfiguration

func primaryInterfaceName() -> String? {
  for family in ["IPv4", "IPv6"] {
    let key = "State:/Network/Global/" + family
    if let state = SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any],
      let name = state[kSCDynamicStorePropNetPrimaryInterface as String] as? String { return name }
  }
  return nil
}

enum AccessKey {
  private static var base: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "org.singboxmenu.controller",
      kSecAttrAccount as String: "127.0.0.1",
    ]
  }
  static func read() -> String {
    var query = base
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
  static func save(_ value: String) -> Bool {
    if value.isEmpty {
      let code = SecItemDelete(base as CFDictionary)
      return code == errSecSuccess || code == errSecItemNotFound
    }
    let attrs = [kSecValueData as String: Data(value.utf8)]
    let result = SecItemUpdate(base as CFDictionary, attrs as CFDictionary)
    if result == errSecItemNotFound {
      return SecItemAdd(base.merging(attrs) { _, b in b } as CFDictionary, nil) == errSecSuccess
    }
    return result == errSecSuccess
  }
}

// Read stdout before waiting: the peer list can exceed the pipe buffer.
final class TailCommand: @unchecked Sendable {
  private let lock = NSLock()
  private var process: Process?
  private var cancelled = false
  func cancel() {
    lock.lock()
    defer { lock.unlock() }
    cancelled = true
    if let p = process, p.isRunning { p.terminate() }
  }
  static func locate() -> URL? {
    let paths = [
      "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale",
      "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
      NSHomeDirectory() + "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    ]
    let searchPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
      .filter { $0.hasPrefix("/") }.map { String($0) + "/tailscale" }
    return (paths + searchPath).first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
  }
  func run(_ executable: URL, _ arguments: [String]) async throws -> Data {
    try await withTaskCancellationHandler(
      operation: {
        try await withCheckedThrowingContinuation { continuation in
          DispatchQueue.global(qos: .utility).async { [self] in
            let p = Process()
            let pipe = Pipe()
            p.executableURL = executable
            p.arguments = arguments
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            self.lock.lock()
            if self.cancelled {
              self.lock.unlock()
              continuation.resume(throwing: CancellationError())
              return
            }
            do { try p.run() } catch {
              self.lock.unlock()
              continuation.resume(throwing: error)
              return
            }
            self.process = p
            self.lock.unlock()
            let timeout = DispatchWorkItem { [weak self] in self?.cancel() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            timeout.cancel()
            self.lock.lock()
            self.process = nil
            self.lock.unlock()
            // A stopped client can return status JSON with a nonzero exit, and a timed-out
            // ping can still contain a pong. Each caller validates its own response.
            continuation.resume(returning: bytes)
          }
        }
      }, onCancel: { self.cancel() })
  }
}

struct Failure: LocalizedError {
  var errorDescription: String? { message }
  let message: String
  init(_ message: String) { self.message = message }
}

private final class SocketObserver: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
  let opened: @Sendable () -> Void
  init(_ opened: @escaping @Sendable () -> Void) { self.opened = opened }
  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
    didOpenWithProtocol protocol: String?
  ) { opened() }
  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
  ) {}
}

struct TerminalProxy {
  let port: Int
  var socks = false
  var command: String {
    socks
      ? "export all_proxy=socks5h://127.0.0.1:\(port)"
      : "export http_proxy=http://127.0.0.1:\(port) https_proxy=http://127.0.0.1:\(port)"
  }
  static func discover(override: Int, config: ControllerConfig?, system: [String: Any]) -> Self? {
    for (p, socks) in [
      (override, false), (config?.mixedPort ?? 0, false), (config?.port ?? 0, false),
      (config?.socksPort ?? 0, true),
    ] where (1...65535).contains(p) {
      return Self(port: p, socks: socks)
    }
    for name in ["HTTP", "SOCKS"] {
      if system[name + "Enable"] as? Int == 1, let host = system[name + "Proxy"] as? String,
        ["localhost", "127.0.0.1"].contains(host.lowercased()),
        let p = system[name + "Port"] as? Int, (1...65535).contains(p)
      {
        return Self(port: p, socks: name == "SOCKS")
      }
    }
    return nil
  }
}

@MainActor final class Monitor {
  enum Change { case all, traffic, connections, routes, peers, progress }
  var onChange: (Change) -> Void = { _ in }
  var port = UserDefaults.standard.integer(forKey: "port")
  var key: String
  private let locateTailscale: () -> URL?
  private var tailscaleURL: URL?
  var hasTailscale: Bool { tailscaleURL != nil }
  var mergePeers: Bool { hasTailscale && UserDefaults.standard.bool(forKey: "mergePeers") }
  private(set) var total: Rate?, history: [(TimeInterval, Rate)] = []
  private(set) var flows = Flows(), peers = Peers(), proxies: [String: Outbound] = [:]
  private(set) var config: ControllerConfig?
  private(set) var events: [CoreEvent] = [], logState = localized("Connecting…")
  private var logJob: Task<Void, Never>?, logGeneration = 0
  private var configRevision = 0, proxyRevision = 0
  private enum Operation { case idle, testing, switching }
  private var operation = Operation.idle
  var busy: Bool { operation == .switching }
  var testing: Bool { operation == .testing }
  private(set) var probes: [String: (time: Date, result: ProbeResult?)] = [:]
  private(set) var probingPeer: String?
  var preferredPeer: String? { UserDefaults.standard.string(forKey: "preferredPeer") }
  var peerID: String? {
    if let preferredPeer, peers.items[preferredPeer] != nil { return preferredPeer }
    return sortedPeers.first { peers.items[$0]?.Online != false } ?? sortedPeers.first
  }
  var sortedPeers: [String] {
    peers.items.keys.sorted { a, b in
      let left = peers.items[a]!
      let right = peers.items[b]!
      let lr = !(left.PrimaryRoutes ?? []).isEmpty
      let rr = !(right.PrimaryRoutes ?? []).isEmpty
      return lr == rr ? ((left.HostName ?? ""), a) < ((right.HostName ?? ""), b) : lr
    }
  }
  var outboundGroups: [String] {
    let groups = proxies.keys.filter { $0 != "GLOBAL" && proxies[$0]?.all != nil }.sorted()
    let selected = proxies["GLOBAL"]?.now
    let first = selected.flatMap { groups.contains($0) ? $0 : nil }
      ?? groups.first { proxies[$0]?.type.lowercased() == "selector" && !$0.localizedCaseInsensitiveContains("ipv6") }
    guard let first else { return groups }
    return [first] + groups.filter { $0 != first }
  }
  var primaryOutbounds: [String] {
    let global = proxies["GLOBAL"]
    let selected = global?.now.flatMap { proxies[$0] == nil ? nil : $0 }
    switch config?.mode?.lowercased() {
    case "direct": return []
    case "global": return global?.type.lowercased() == "selector" ? ["GLOBAL"] : [selected ?? outboundGroups.first].compactMap { $0 }
    default: break
    }
    let groups = outboundGroups
    guard let first = groups.first else { return [selected].compactMap { $0 } }
    let rest = groups.dropFirst()
    let secondary = rest.first { $0.caseInsensitiveCompare("IPv6") == .orderedSame }
      ?? rest.first { $0.localizedCaseInsensitiveContains("ipv6") }
      ?? rest.first { proxies[$0]?.type.lowercased() == "selector" }
    return [first, secondary].compactMap { $0 }
  }
  var hideIdle: Bool { UserDefaults.standard.bool(forKey: "hideIdle") }
  var terminalProxy: TerminalProxy? {
    TerminalProxy.discover(
      override: UserDefaults.standard.integer(forKey: "httpProxyPort"), config: config,
      system: CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:])
  }
  private(set) var apiStatus = localized("Connecting…"), peerStatus = localized("Awaiting sample"),
    detailsStatus = localized("Waiting for data")
  private(set) var actionStatus = ""
  private(set) var open = false
  private var trafficJob: Task<Void, Never>?, flowJob: Task<Void, Never>?,
    proxyJob: Task<Void, Never>?
  private var peerJob: Task<Void, Never>?, probeJob: Task<Void, Never>?,
    actionJob: Task<Void, Never>?
  let session: URLSession
  init(key: String? = nil, configuration: URLSessionConfiguration = .ephemeral,
       locateTailscale: @escaping () -> URL? = TailCommand.locate) {
    self.locateTailscale = locateTailscale
    self.key = key ?? AccessKey.read()
    if port == 0 { port = 9090 }
    let config = configuration
    config.timeoutIntervalForRequest = 8
    config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
    session = URLSession(configuration: config)
    UserDefaults.standard.register(defaults: ["autoDetectTailscale": true])
  }
  private func request(_ parts: [String], ws: Bool = false, query: [URLQueryItem] = []) throws
    -> URLRequest
  {
    var url = URLComponents()
    url.scheme = ws ? "ws" : "http"
    url.host = "127.0.0.1"
    url.port = port
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/%?#")
    url.percentEncodedPath =
      "/"
      + parts.compactMap { $0.addingPercentEncoding(withAllowedCharacters: allowed) }.joined(
        separator: "/")
    url.queryItems = query.isEmpty ? nil : query
    guard let address = url.url else { throw Failure(localized("Invalid controller address")) }
    var req = URLRequest(url: address)
    if !key.isEmpty { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
    return req
  }
  private func http(
    _ parts: [String], query: [URLQueryItem] = [], method: String = "GET",
    json: [String: String]? = nil
  )
    async throws -> Data
  {
    var req = try request(parts, query: query)
    req.httpMethod = method
    if let json {
      req.httpBody = try JSONEncoder().encode(json)
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await session.data(for: req)
    try checkControllerResponse(response)
    return data
  }
  func checkControllerResponse(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    if http.statusCode == 401 {
      throw Failure(
        key.isEmpty
          ? localized("API secret required (HTTP 401)")
          : localized("API secret rejected (HTTP 401)"))
    }
    guard (200..<300).contains(http.statusCode) else {
      throw Failure(localized("Controller returned HTTP %ld", http.statusCode))
    }
  }
  // sing-box sends one JSON object per line on GET /traffic. Reading the HTTP
  // stream directly also preserves the controller's status on authentication errors.
  private func trafficStream(consume: (TrafficMessage) -> Void) async throws {
    let (bytes, response) = try await session.bytes(for: request(["traffic"]))
    defer { bytes.task.cancel() }
    try checkControllerResponse(response)
    for try await line in bytes.lines where !line.isEmpty {
      try Task.checkCancellation()
      consume(try JSONDecoder().decode(TrafficMessage.self, from: Data(line.utf8)))
    }
    throw URLError(.networkConnectionLost)
  }
  private func stream(
    _ path: String, query: [URLQueryItem] = [], observer: SocketObserver? = nil,
    consume: (Data) throws -> Void
  ) async throws {
    let socket = session.webSocketTask(with: try request([path], ws: true, query: query))
    socket.delegate = observer
    socket.maximumMessageSize = 12 * 1024 * 1024
    defer { socket.cancel(with: .goingAway, reason: nil) }
    try await withTaskCancellationHandler(
      operation: {
        try Task.checkCancellation()
        socket.resume()
        while !Task.isCancelled {
          let message = try await socket.receive()
          try Task.checkCancellation()
          switch message {
          case .data(let data): try consume(data)
          case .string(let string): try consume(Data(string.utf8))
          @unknown default: break
          }
        }
      }, onCancel: { socket.cancel(with: .goingAway, reason: nil) })
  }
  func start() {
    trafficJob?.cancel()
    logJob?.cancel()
    actionJob?.cancel()
    operation = .idle
    if !open { stopDetails() }
    events = []
    startLogs()
    total = nil
    config = nil
    history = []
    proxies = [:]
    syncPeerSampling()
    actionStatus = ""
    apiStatus = localized("Connecting…")
    onChange(.all)
    trafficJob = Task {
      var backoff: UInt64 = 1
      var reconnecting = false
      while !Task.isCancelled {
        var average = WindowRate()
        var last: TimeInterval?
        do {
          try await trafficStream { frame in
            let t = ProcessInfo.processInfo.systemUptime
            let dt = last.map { t - $0 } ?? 1
            guard dt > 0 else { return }
            if dt > 5 {
              average = WindowRate()
              history.removeAll()
              last = t
              total = nil
              onChange(.traffic)
              return
            }
            if reconnecting {
              reconnecting = false
              startRoutePolling()
            }
            last = t
            backoff = 1
            let rate = average.push(
              Rate(down: frame.down, up: frame.up).scaled(1 / dt), end: t, seconds: dt)
            total = rate
            history.removeAll { t - $0.0 > 60 }
            history.append((t, rate))
            apiStatus = localized("Connected")
            onChange(.traffic)
          }
        } catch {
          if Task.isCancelled { return }
          reconnecting = true
          total = nil
          history = []
          let message: String
          if let failure = error as? Failure {
            message = failure.message
          } else if error is DecodingError {
            message = localized("Invalid Clash API traffic response")
          } else {
            message = error.localizedDescription
          }
          apiStatus = message
          onChange(.traffic)
        }
        try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
        backoff = min(30, backoff * 2)
      }
    }
    if open { startDetails() } else { startRoutePolling() }
  }
  func setOpen(_ value: Bool) {
    guard open != value else { return }
    open = value
    if value { startDetails() } else {
      stopDetails()
      startRoutePolling()
    }
    syncPeerSampling()
    onChange(.all)
  }
  func syncPeerSampling() {
    let executable = UserDefaults.standard.bool(forKey: "autoDetectTailscale") ? locateTailscale() : nil
    let changed = executable != tailscaleURL
    tailscaleURL = executable
    let sample = executable != nil && (open || mergePeers)
    if changed || !sample {
      peerJob?.cancel()
      peerJob = nil
      peers = Peers()
      peerStatus = localized("Awaiting sample")
      if changed { discardMissingProbes() }
    }
    guard sample, let executable, peerJob == nil else { return }
    peerJob = Task {
      while !Task.isCancelled {
        let oldPeers = peers, oldStatus = peerStatus
        var seconds: UInt64 = open ? 3 : 10
        do {
          let data = try await TailCommand().run(executable, ["status", "--json"])
          try Task.checkCancellation()
          let state = try JSONDecoder().decode(TailStatus.self, from: data)
          peers.ingest(state, at: ProcessInfo.processInfo.systemUptime)
          if state.BackendState != "Running" {
            peerStatus = localized("Disconnected")
            seconds = 15
          } else if peers.items.isEmpty {
            peerStatus = localized("No peers")
          } else {
            peerStatus = peers.total == nil ? localized("Sampling…") : localized("Peers counted separately")
          }
        } catch {
          if Task.isCancelled { return }
          if !FileManager.default.isExecutableFile(atPath: executable.path) {
            peerJob = nil
            syncPeerSampling()
            onChange(.all)
            return
          }
          seconds = 20
          peers = Peers()
          peerStatus = localized("Standalone client unavailable")
        }
        discardMissingProbes()
        if open, probingPeer == nil, let id = peerID { probeIfDue(id) }
        onChange(peerStatus == oldStatus && peers.sameDevices(as: oldPeers) ? .traffic : .peers)
        try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
      }
    }
  }
  private func startRoutePolling() {
    proxyJob?.cancel()
    proxyJob = Task {
      while !Task.isCancelled {
        if open || UserDefaults.standard.string(forKey: "menuStyle") == "node" { await loadRouting() }
        else { await loadMode() }
        try? await Task.sleep(nanoseconds: open ? 15_000_000_000 : 60_000_000_000)
      }
    }
  }
  func receiveConnections(_ snapshot: Snapshot) {
    flows.ingest(snapshot.connections ?? [], at: ProcessInfo.processInfo.systemUptime)
    detailsStatus = ""
    onChange(.connections)
  }
  private func startDetails() {
    stopDetails()
    startRoutePolling()
    flowJob = Task {
      while !Task.isCancelled {
        do {
          try await stream("connections") { data in
            receiveConnections(try JSONDecoder().decode(Snapshot.self, from: data))
          }
        } catch {
          if Task.isCancelled { return }
          flows = Flows()
          detailsStatus = localized("Connection details unavailable")
          onChange(.connections)
        }
        try? await Task.sleep(nanoseconds: 5_000_000_000)
      }
    }
  }
  private func stopDetails() {
    flowJob?.cancel()
    proxyJob?.cancel()
    if testing {
      actionJob?.cancel()
      operation = .idle
      actionStatus = ""
    }
    cancelProbe()
    flows = Flows()
    detailsStatus = localized("Waiting for data")
  }
  func loadRouting() async {
    async let mode: Void = loadMode()
    do { try await loadProxies() } catch {
      if Task.isCancelled { return }
      proxies = [:]
      onChange(.routes)
    }
    await mode
  }
  private func loadMode() async {
    configRevision += 1
    let revision = configRevision
    let config: ControllerConfig?
    do {
      let data = try await http(["configs"])
      config = try JSONDecoder().decode(ControllerConfig.self, from: data)
    } catch {
      config = nil
    }
    guard !Task.isCancelled, revision == configRevision else { return }
    guard self.config != config else { return }
    self.config = config
    onChange(.routes)
  }
  private func loadProxies() async throws {
    proxyRevision += 1
    let revision = proxyRevision
    let data = try await http(["proxies"])
    try Task.checkCancellation()
    guard revision == proxyRevision else { return }
    let updated = try JSONDecoder().decode(Outbounds.self, from: data).proxies
    guard proxies != updated else { return }
    proxies = updated
    onChange(.routes)
  }
  private func cancelProbe() {
    probeJob?.cancel()
    probeJob = nil
    probingPeer = nil
  }
  private func discardMissingProbes() {
    for id in probes.keys where peers.items[id] == nil { probes.removeValue(forKey: id) }
    if let id = probingPeer, peers.items[id] == nil { cancelProbe() }
  }
  func probe(_ id: String) {
    guard let executable = tailscaleURL, open, peers.items[id]?.Online != false, let ip = peers.items[id]?.TailscaleIPs?.first, isIPAddress(ip) else {
      return
    }
    probeJob?.cancel()
    probingPeer = id
    onChange(.peers)
    probeJob = Task {
      let data = try? await TailCommand().run(executable, ["ping", "--c", "3", "--timeout", "2s", ip])
      guard !Task.isCancelled else { return }
      let now = Date()
      let pong = data.flatMap { String(decoding: $0, as: UTF8.self).split(separator: "\n").last { $0.contains("pong from") } }
      probes[id] = (now, pong.flatMap { ProbeResult(line: String($0), at: now) })
      probingPeer = nil
      probeJob = nil
      onChange(.peers)
    }
  }
  private func startLogs() {
    logGeneration += 1
    let generation = logGeneration
    logState = localized("Connecting…")
    logJob = Task { [self] in
      var retry: UInt64 = 1
      var refreshPending = false
      while !Task.isCancelled {
        let observer = SocketObserver { [weak self] in
          Task { @MainActor in
            guard let self, generation == self.logGeneration else { return }
            self.logState = ""
            self.onChange(.connections)
          }
        }
        do {
          try await stream("logs", query: [.init(name: "level", value: "warn")], observer: observer)
          { data in
            if let event = CoreEvent(try JSONDecoder().decode(LogFrame.self, from: data)) {
              retry = 1
              events.insert(event, at: 0)
              if events.count > 100 { events.removeLast() }
              guard open, !refreshPending else { return }
              refreshPending = true
              Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                refreshPending = false
                if open && generation == logGeneration { onChange(.connections) }
              }
            }
          }
        } catch {
          if Task.isCancelled { return }
          logState = localized("Core log stream unavailable")
          onChange(.connections)
        }
        try? await Task.sleep(nanoseconds: retry * 1_000_000_000)
        retry = min(30, retry * 2)
      }
    }
  }
  private func probeIfDue(_ id: String) {
    guard open, probingPeer != id, let minutes = Double(UserDefaults.standard.string(forKey: "probeCadence") ?? "5"),
      Date().timeIntervalSince(probes[id]?.time ?? .distantPast) >= minutes * 60 else { return }
    probe(id)
  }
  func selectPeer(_ id: String) {
    UserDefaults.standard.set(id, forKey: "preferredPeer")
    probeIfDue(id)
    onChange(.peers)
  }
  private func perform(_ message: String, test: Bool = false, work: @escaping @MainActor () async throws -> String) {
    guard !busy, !(test && testing) else { return }
    if testing { actionJob?.cancel() }
    operation = test ? .testing : .switching
    actionStatus = message
    onChange(.all)
    actionJob = Task {
      do {
        try Task.checkCancellation()
        let result = try await work()
        try Task.checkCancellation()
        actionStatus = result
      } catch {
        if Task.isCancelled { return }
        actionStatus = error.localizedDescription
      }
      operation = .idle
      onChange(.all)
    }
  }
  func selectMode(_ name: String) {
    guard config?.modes?.contains(name) == true, config?.mode != name else { return }
    perform(localized("Switching mode…")) { [self] in
      _ = try await http(["configs"], method: "PATCH", json: ["mode": name])
      await loadMode()
      guard config?.mode?.lowercased() == name.lowercased() else {
        throw Failure(localized("Mode change unconfirmed"))
      }
      return ""
    }
  }
  func selectNode(group: String, node: String, confirmed: @escaping () -> Void = {}) {
    guard proxies[group]?.type.lowercased() == "selector",
      proxies[group]?.all?.contains(node) == true
    else { return }
    perform(localized("Switching nodes…")) { [self] in
      _ = try await http(["proxies", group], method: "PUT", json: ["name": node])
      try await loadProxies()
      guard proxies[group]?.now == node else { throw Failure(localized("Node change unconfirmed")) }
      confirmed()
      return ""
    }
  }
  func testableNodes(in group: String? = nil) -> [String] {
    let candidates = group.map { proxies[$0]?.all ?? [] } ?? primaryOutbounds
    var seen = Set<String>()
    return candidates.compactMap { candidate in
      let tag = selectedPath(from: candidate, in: proxies).last ?? candidate
      guard let p = proxies[tag], p.all == nil, !["direct", "block", "reject", "dns"].contains(p.type.lowercased()),
        seen.insert(tag).inserted else { return nil }
      return tag
    }
  }
  func testExits(group: String? = nil) {
    let leaves = testableNodes(in: group)
    guard !leaves.isEmpty else { return }
    perform(localized("Testing URL latency…"), test: true) { [self] in
      var failed: [String] = []
      var remaining = leaves.makeIterator()
      await withTaskGroup(of: (String, Bool).self) { tasks in
        func enqueue(_ tag: String) {
          tasks.addTask { [self] in
            do {
              let data = try await http(
                ["proxies", tag, "delay"],
                query: [
                  .init(name: "url", value: "https://www.gstatic.com/generate_204"),
                  .init(name: "timeout", value: "5000"),
                ])
              _ = try JSONDecoder().decode(Outbound.Sample.self, from: data)
              return (tag, true)
            } catch { return (tag, false) }
          }
        }
        for _ in 0..<min(4, leaves.count) { if let tag = remaining.next() { enqueue(tag) } }
        var completed = 0
        while let (tag, ok) = await tasks.next() {
          guard !Task.isCancelled else { break }
          completed += 1
          actionStatus = localized("Testing URL latency…") + "  " + "\(completed)/\(leaves.count)"
          onChange(.progress)
          if !ok { failed.append(tag) }
          if let next = remaining.next() { enqueue(next) }
        }
      }
      try Task.checkCancellation()
      try await loadProxies()
      return failed.isEmpty
        ? localized("Latencies updated")
        : localized("Test failed: %@", failed.joined(separator: ", "))
    }
  }
  func refreshPanel() {
    guard open, !busy else { return }
    if total == nil { start(); return }
    syncPeerSampling()
    startDetails()
    if let id = peerID { probe(id) }
    onChange(.all)
  }
}
