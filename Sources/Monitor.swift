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

struct ControllerAddress: Equatable {
  let host: String
  let origin: String
  let isLocal: Bool

  init?(_ input: String) {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let explicit = text.contains("://")
    let address = explicit ? text : "http://" + text
    guard address.range(of: #"^https?://([a-z0-9.-]+|\[[0-9a-f:.]+\])(:[0-9]{1,5})?/?$"#, options: .regularExpression) != nil,
      let url = URLComponents(string: address), let scheme = url.scheme, let host = url.host,
      explicit || url.port != nil else { return nil }
    let port = url.port ?? (scheme == "https" ? 443 : 80)
    guard (1...65535).contains(port) else { return nil }
    let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if name.contains(":") || name.allSatisfy({ $0.isNumber || $0 == "." }) {
      guard isIPAddress(name), name != "0.0.0.0", name != "::" else { return nil }
    } else {
      guard name.count <= 253, name.split(separator: ".", omittingEmptySubsequences: false)
        .allSatisfy({ (1...63).contains($0.count) && $0.first != "-" && $0.last != "-" }) else { return nil }
    }
    self.host = name
    let authority = (name.contains(":") ? "[\(name)]" : name) + ":\(port)"
    origin = scheme + "://" + authority
    isLocal = ["127.0.0.1", "localhost", "::1"].contains(name)
  }

  func account(in defaults: UserDefaults) -> String {
    defaults.string(forKey: "keychain." + origin) ?? origin
  }

  static func load(_ defaults: UserDefaults) -> Self {
    if let saved = defaults.string(forKey: "controllerAddress").flatMap(Self.init) { return saved }
    // Builds 22–24 used UUIDs for Keychain accounts. Reuse them without reading other secrets.
    struct Previous: Decodable {
      let id, endpoint: String
      let proxy, legacyAccount: String?
    }
    let port = defaults.integer(forKey: "port")
    let local = Self("127.0.0.1:\(port)") ?? Self("127.0.0.1:9090")!
    let address: Self
    if let data = defaults.data(forKey: "profiles"),
      let saved = try? JSONDecoder().decode([Previous].self, from: data), let first = saved.first {
      let selected = defaults.string(forKey: "activeProfile")
      let active = saved.first { $0.id == selected } ?? first
      address = Self(active.endpoint) ?? local
      for item in saved where item.id == active.id || item.endpoint != active.endpoint {
        let account = item.legacyAccount ?? item.id
        if account != item.endpoint { defaults.set(account, forKey: "keychain." + item.endpoint) }
      }
      if let proxy = first.proxy, let url = URL(string: proxy), url.host == "127.0.0.1", let port = url.port {
        defaults.set(port, forKey: "httpProxyPort")
      }
    } else {
      address = defaults.stringArray(forKey: "controllers")?.first.flatMap(Self.init) ?? local
      defaults.set("127.0.0.1", forKey: "keychain." + local.origin)
    }
    defaults.set(address.origin, forKey: "controllerAddress")
    return address
  }
}

protocol ControllerKeys {
  func read(_ account: String) throws -> String
  func save(_ value: String, for account: String) throws
}

struct AccessKey: ControllerKeys {
  private func base(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: "org.singboxmenu.controller", kSecAttrAccount as String: account]
  }
  func read(_ account: String) throws -> String {
    var query = base(account)
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return "" }
    guard status == errSecSuccess, let data = result as? Data else { throw Failure(localized("Could not read Keychain.")) }
    return String(decoding: data, as: UTF8.self)
  }
  func save(_ value: String, for account: String) throws {
    let base = base(account)
    var status: OSStatus
    if value.isEmpty {
      status = SecItemDelete(base as CFDictionary)
      if status == errSecItemNotFound { return }
    } else {
      let attrs = [kSecValueData as String: Data(value.utf8)]
      status = SecItemUpdate(base as CFDictionary, attrs as CFDictionary)
      if status == errSecItemNotFound {
        status = SecItemAdd(base.merging(attrs) { _, b in b } as CFDictionary, nil)
      }
    }
    guard status == errSecSuccess else { throw Failure(localized("Could not save to Keychain.")) }
  }
}

// Read stdout before waiting: the peer list can exceed the pipe buffer.
final class TailCommand: @unchecked Sendable {
  // This only lists waiting metadata. "file get" would move the actual files.
  static func waitingCount(_ cli: URL) async throws -> Int {
    struct WaitingFile: Decodable { let Name: String }
    let data = try await TailCommand().run(cli, ["debug", "--file=get"])
    return try JSONDecoder().decode([WaitingFile]?.self, from: data)?.count ?? 0
  }

  // "wrote <original> as <actual path> (<size> bytes)" includes any conflict suffix.
  static func receivedFiles(_ output: Data, in folder: URL) -> [URL] {
    let marker = " as " + (folder.path == "/" ? "/" : folder.path + "/")
    return String(decoding: output, as: UTF8.self).split(separator: "\n").compactMap { line in
      guard line.hasPrefix("wrote "), line.hasSuffix(" bytes)"),
        let path = line.range(of: marker), let size = line.range(of: " (", options: .backwards),
        path.upperBound < size.lowerBound else { return nil }
      let name = line[path.upperBound..<size.lowerBound]
      guard name != ".", name != "..", !name.contains("/") else { return nil }
      return folder.appendingPathComponent(String(name), isDirectory: false)
    }
  }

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
  func run(_ executable: URL, _ arguments: [String], transfer: Bool = false) async throws -> Data {
    try await withTaskCancellationHandler(
      operation: {
        try await withCheckedThrowingContinuation { continuation in
          DispatchQueue.global(qos: .utility).async { [self] in
            let p = Process()
            let pipe = Pipe()
            p.executableURL = executable
            p.arguments = arguments
            p.standardOutput = pipe
            p.standardError = transfer ? pipe : FileHandle.nullDevice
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
            if !transfer { DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout) }
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            timeout.cancel()
            self.lock.lock()
            self.process = nil
            self.lock.unlock()
            // Status and ping may return useful output even on failure. File transfers must succeed.
            if transfer && p.terminationStatus != 0 {
              let detail = bytes.split(separator: 10).last.map { String(decoding: $0.prefix(512), as: UTF8.self) }
              continuation.resume(throwing: Failure(detail ?? localized("Transfer interrupted")))
              return
            }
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

func controllerError(_ error: Error) -> String {
  if error is DecodingError { return localized("Invalid Clash API traffic response") }
  guard let url = error as? URLError else { return error.localizedDescription }
  switch url.code {
  case .timedOut: return localized("Timeout")
  case .cannotFindHost, .dnsLookupFailed: return localized("Host name not found. Check DNS or try the device IP.")
  case .cannotConnectToHost: return localized("Can’t reach the Clash API. Check its listening address and port.")
  case .appTransportSecurityRequiresSecureConnection: return localized("macOS blocked HTTP for this address. Use HTTPS.")
  default: return url.localizedDescription
  }
}

final class SocketObserver: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
  static let shared = SocketObserver {}
  // A controller must not redirect requests to a different endpoint.
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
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
  enum Change { case all, traffic, connections, routes, peers, inbox, inboxProgress, progress, transfer, transferProgress }
  var onChange: (Change) -> Void = { _ in }
  let defaults: UserDefaults
  private let keys: ControllerKeys
  private(set) var controller: ControllerAddress
  private(set) var key: String?
  private let locateTailscale: () -> URL?
  private var tailscaleURL: URL?
  enum TailnetPage { case peers, inbox }
  var tailnetPage: TailnetPage? {
    didSet {
      guard oldValue != tailnetPage || !open else { return }
      // A saved row already shows its result. An empty inbox needs no reminder.
      if oldValue == .inbox && savedOnVisibleRows { transfer = nil }
      if let job = transfer, case .finished = job.phase, case .receiveAll = job.action,
        job.completed == 0 { transfer = nil }
      syncInbox()
    }
  }
  private var inboxSource: FileTransfer.Source?
  private var inboxJob: Task<Void, Never>?, readJob: Task<Void, Never>?
  private var deleteJobs: [String: Task<Void, Never>] = [:]
  var deletingFiles: Bool { !deleteJobs.isEmpty }
  func deleting(_ file: InboxFile) -> Bool { deleteJobs[file.name] != nil }
  private(set) var inboxFiles: [InboxFile]?, inboxError: String?
  private(set) var standaloneWaiting: Int?
  private(set) var tailnetAPI: TailnetAPI?
  private var activeEndpoint: String?
  var taildrop: FileTransfer.Source? {
    if let api = tailnetAPI {
      guard let activeEndpoint, peers.inbox != nil else { return nil }
      return .singBox(TailnetAPI(address: api.address, tag: activeEndpoint, secret: api.secret))
    }
    guard let tailscaleURL, peers.backend == "Running" else { return nil }
    return .tailscale(tailscaleURL)
  }
  func sendTarget(_ id: String) -> String? {
    guard let peer = peers.items[id], peer.Online == true else { return nil }
    switch taildrop {
    case .singBox: return peer.ID == id && peer.canReceiveFiles == true ? id : nil
    case .tailscale:
      // ipnstate.TaildropTargetAvailable in tailscale status --json.
      guard peer.TaildropTarget == 1, let ip = peer.TailscaleIPs?.first, isIPAddress(ip) else { return nil }
      return ip.contains(":") ? "[\(ip)]:" : ip + ":"
    case nil: return nil
    }
  }
  var hasTailscale: Bool { tailnetAPI != nil || tailscaleURL != nil }
  var mergePeers: Bool { tailscaleURL != nil && defaults.bool(forKey: "mergePeers") }
  private(set) var total: Rate?, history: [(TimeInterval, Rate)] = []
  private(set) var flows = Flows(), peers = Peers(), proxies: [String: Outbound] = [:]
  private(set) var config: ControllerConfig?
  private(set) var isMihomo: Bool?
  var coreName: String { isMihomo == true ? "Mihomo" : config?.declaredModes != nil ? "sing-box" : "Clash API" }
  private(set) var events: [CoreEvent] = [], logState = localized("Connecting…")
  private var logJob: Task<Void, Never>?, logGeneration = 0
  private var configRevision = 0, proxyRevision = 0
  private enum Operation { case idle, testing, switching }
  private var operation = Operation.idle
  var busy: Bool { operation == .switching }
  var testing: Bool { operation == .testing }
  private(set) var probes: [String: (time: Date, result: ProbeResult?)] = [:]
  private(set) var probingPeer: String?
  var preferredPeer: String? { defaults.string(forKey: "preferredPeer") }
  var peerID: String? {
    if let preferredPeer, peers.items[preferredPeer] != nil { return preferredPeer }
    let ids = sortedPeers
    return ids.first { peers.items[$0]?.Online != false } ?? ids.first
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
    let groups = proxies.compactMap { name, node in
      name != "GLOBAL" && node.all != nil && node.hidden != true ? name : nil
    }.sorted()
    // Mihomo's GLOBAL.now is independent of Rule mode.
    let selected = isMihomo == true
      ? proxies["GLOBAL"]?.all?.first { proxies[$0]?.type.lowercased() == "selector" && proxies[$0]?.hidden != true }
      : proxies["GLOBAL"]?.now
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
    guard let first = groups.first else { return isMihomo == true ? [] : [selected].compactMap { $0 } }
    let rest = groups.dropFirst()
    let secondary = rest.first { $0.caseInsensitiveCompare("IPv6") == .orderedSame }
      ?? rest.first { $0.localizedCaseInsensitiveContains("ipv6") }
      ?? rest.first { proxies[$0]?.type.lowercased() == "selector" }
    return [first, secondary].compactMap { $0 }
  }
  var terminalProxy: TerminalProxy? {
    guard controller.isLocal else { return nil }
    return TerminalProxy.discover(
      override: defaults.integer(forKey: "httpProxyPort"), config: config,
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
  private let session: URLSession
  private var transferJob: Task<Void, Never>?
  private(set) var transfer: FileTransfer?
  private(set) var savedFiles: [InboxFile: URL] = [:]

  var savedOnVisibleRows: Bool {
    guard let job = transfer, case .finished = job.phase, case .save(let files, _) = job.action,
      let inboxFiles else { return false }
    return Set(files).isSubset(of: inboxFiles) && files.allSatisfy { savedFiles[$0] != nil }
  }
  var unsavedFiles: [InboxFile] {
    (inboxFiles ?? []).filter { $0.received == nil && savedFiles[$0] == nil }
  }
  func filesToReveal(_ urls: [URL]) -> [URL] {
    let missing = Set(urls.filter { !FileManager.default.fileExists(atPath: $0.path) })
    if !missing.isEmpty { savedFiles = savedFiles.filter { !missing.contains($0.value) } }
    if let job = transfer, case .finished = job.phase, job.savedURLs == urls { dismissTransfer() }
    else if !missing.isEmpty { onChange(.transfer) }
    return urls.filter { !missing.contains($0) }
  }

  init(defaults: UserDefaults = .standard, keys: ControllerKeys = AccessKey(),
       configuration: URLSessionConfiguration = .ephemeral,
       locateTailscale: @escaping () -> URL? = TailCommand.locate) {
    self.locateTailscale = locateTailscale
    self.defaults = defaults
    self.keys = keys
    controller = ControllerAddress.load(defaults)
    configuration.timeoutIntervalForRequest = 8
    configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
    configuration.urlCache = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    session = URLSession(configuration: configuration)
    defaults.register(defaults: ["autoDetectTailscale": true, "keepClosed": true,
      "hoverFreeze": true, "mergeApps": true, "dimIdle": true])
    readKey()
    if let saved = defaults.stringArray(forKey: "tailnetAPI"), saved.count == 2,
      let address = ControllerAddress(saved[0]) {
      var api = TailnetAPI(address: address, tag: saved[1])
      api.secret = try? keys.read(api.account)
      tailnetAPI = api
    }
  }
  private func readKey() {
    do { key = try keys.read(controller.account(in: defaults)) }
    catch { apiStatus = error.localizedDescription }
  }
  func save(_ address: ControllerAddress, secret: String, tailnet: TailnetAPI? = nil, detectTailscale: Bool? = nil) throws {
    func store(_ input: String, previous: String?, account: String) throws -> String {
      if input == previous { return input }
      if input.isEmpty && previous == nil { return try keys.read(account) }
      try keys.save(input, for: account)
      return input
    }
    var next = tailnet
    if var api = next {
      guard api.address != address else { throw Failure(localized("Enter a separate sing-box API port")) }
      let previous = api.address == tailnetAPI?.address ? tailnetAPI?.secret : nil
      api.secret = try store(api.secret ?? "", previous: previous, account: api.account)
      next = api
    }
    let value = try store(secret, previous: address == controller ? key : nil, account: address.account(in: defaults))
    let detectionChanged = detectTailscale.map { $0 != defaults.bool(forKey: "autoDetectTailscale") } ?? false
    if let detectTailscale { defaults.set(detectTailscale, forKey: "autoDetectTailscale") }
    let restartPeers = next != tailnetAPI || detectionChanged || (next != nil && (peers.backend == nil || address != controller))
    if next != tailnetAPI {
      savedFiles.removeAll()
      dismissTransfer()
      defaults.set(next.map { [$0.address.origin, $0.tag] }, forKey: "tailnetAPI")
      tailnetAPI = next
    }
    if restartPeers { stopPeers() }
    if address != controller || key != value {
      defaults.set(address.origin, forKey: "controllerAddress")
      controller = address
      key = value
      start()
    } else if restartPeers {
      syncPeerSampling()
      onChange(.all)
    }
  }
  func request(_ parts: [String], ws: Bool = false, query: [URLQueryItem] = []) throws -> URLRequest {
    guard let key else { throw Failure(apiStatus) }
    var url = URLComponents(string: controller.origin)!
    if ws { url.scheme = url.scheme == "https" ? "wss" : "ws" }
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
    try Task.checkCancellation()
    var req = try request(parts, query: query)
    req.httpMethod = method
    if let json {
      req.httpBody = try JSONEncoder().encode(json)
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await session.data(for: req, delegate: SocketObserver.shared)
    try Task.checkCancellation()
    try checkControllerResponse(response)
    return data
  }
  func checkControllerResponse(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    if http.statusCode == 401 {
      throw Failure(
        (key ?? "").isEmpty
          ? localized("API secret required (HTTP 401)")
          : localized("API secret rejected (HTTP 401)"))
    }
    guard (200..<300).contains(http.statusCode) else {
      throw Failure(localized("Controller returned HTTP %ld", http.statusCode))
    }
  }
  // Both cores send one JSON object per line on GET /traffic. Reading the HTTP
  // stream directly also preserves the controller's status on authentication errors.
  private func trafficStream(consume: (TrafficMessage) -> Void) async throws {
    let (bytes, response) = try await session.bytes(for: request(["traffic"]), delegate: SocketObserver.shared)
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
    socket.delegate = observer ?? SocketObserver.shared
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
    guard key != nil else { return }
    trafficJob?.cancel()
    actionJob?.cancel()
    operation = .idle
    events = []
    isMihomo = nil
    logState = localized("Connecting…")
    syncLogs()
    total = nil
    config = nil
    history = []
    proxies = [:]
    syncPeerSampling()
    actionStatus = ""
    apiStatus = localized("Connecting…")
    restartDetails()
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
            // Mihomo reports bytes/s. sing-box sends the interval's byte counts.
            let sample = Rate(down: frame.down, up: frame.up)
            let rate = average.push(isMihomo == true ? sample : sample.scaled(1 / dt), end: t, seconds: dt)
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
          apiStatus = controllerError(error)
          onChange(.traffic)
        }
        try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
        backoff = min(30, backoff * 2)
      }
    }
  }
  func setOpen(_ value: Bool) {
    guard open != value else { return }
    open = value
    if !open { tailnetPage = nil }
    syncLogs()
    restartDetails()
    syncPeerSampling()
    onChange(.all)
  }
  private func stopPeers(clearProbes: Bool = true) {
    peerJob?.cancel()
    peerJob = nil
    stopInbox()
    standaloneWaiting = nil
    peers = Peers()
    peerStatus = localized("Awaiting sample")
    if clearProbes {
      activeEndpoint = nil
      discardMissingProbes()
    }
  }

  private func updatePeers(_ state: TailStatus, endpoint: String? = nil) {
    guard !Task.isCancelled else { return }
    let oldPeers = peers, oldStatus = peerStatus
    if activeEndpoint != endpoint {
      savedFiles.removeAll()
      if transfer?.source.api?.tag != endpoint { dismissTransfer() }
      peers = Peers()
      discardMissingProbes()
      activeEndpoint = endpoint
    }
    peers.ingest(state, at: ProcessInfo.processInfo.systemUptime)
    if state.BackendState != "Running" {
      peerStatus = localized("Disconnected")
    } else if peers.items.isEmpty {
      peerStatus = localized("No peers")
    } else if let endpoint {
      peerStatus = endpoint
    } else {
      peerStatus = peers.total == nil ? localized("Sampling…") : localized("Peers counted separately")
    }
    if oldPeers.local?.ID != peers.local?.ID || oldPeers.localIP != peers.localIP || peers.backend != "Running" {
      standaloneWaiting = nil
      if case .tailscale = inboxSource { stopInbox() }
    }
    syncInbox()
    discardMissingProbes()
    if open, probingPeer == nil, let id = peerID { probeIfDue(id) }
    if peerStatus != oldStatus || !peers.sameDevices(as: oldPeers) { onChange(.peers) }
    else if mergePeers { onChange(.traffic) }
  }

  func syncPeerSampling() {
    let detect = tailnetAPI == nil && controller.isLocal && defaults.bool(forKey: "autoDetectTailscale")
    let executable = detect ? locateTailscale() : nil
    let changed = executable != tailscaleURL
    tailscaleURL = executable
    let sample = hasTailscale && (open || mergePeers)
    if changed, case .tailscale = transfer?.source { dismissTransfer() }
    if changed || !sample { stopPeers(clearProbes: changed) }
    guard sample, peerJob == nil else { return }
    peerJob = Task { [tailnetAPI] in
      while !Task.isCancelled {
        var seconds: UInt64 = open ? 3 : 10
        do {
          if let tailnetAPI {
            try await tailnetAPI.subscribe(session) { tag, state in self.updatePeers(state, endpoint: tag) }
            throw URLError(.networkConnectionLost)
          } else if let executable {
            let data = try await TailCommand().run(executable, ["status", "--json"])
            try Task.checkCancellation()
            let state = try JSONDecoder().decode(TailStatus.self, from: data)
            updatePeers(state)
            if state.BackendState != "Running" { seconds = 15 }
          }
        } catch {
          if Task.isCancelled { return }
          if let executable, !FileManager.default.isExecutableFile(atPath: executable.path) {
            peerJob = nil
            syncPeerSampling()
            onChange(.all)
            return
          }
          seconds = 20
          stopInbox()
          standaloneWaiting = nil
          peers = Peers()
          discardMissingProbes()
          peerStatus = (error as? Failure)?.message
            ?? localized(tailnetAPI == nil ? "Standalone client unavailable" : "sing-box API unavailable")
          onChange(.peers)
        }
        try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
      }
    }
  }
  private func startRoutePolling(deferFirst: Bool = false) {
    proxyJob?.cancel()
    proxyJob = Task {
      let interval: UInt64 = open ? 15_000_000_000 : 60_000_000_000
      if deferFirst { try? await Task.sleep(nanoseconds: interval) }
      while !Task.isCancelled {
        if open, tailnetAPI != nil, probingPeer == nil, let id = peerID { probeIfDue(id) }
        if open || defaults.string(forKey: "menuStyle") == "node" { await loadRouting() }
        else { await loadMode() }
        try? await Task.sleep(nanoseconds: interval)
      }
    }
  }
  func discardClosedConnections() { flows.removeClosed() }
  func receiveConnections(_ snapshot: Snapshot) {
    flows.ingest(snapshot.connections ?? [], at: ProcessInfo.processInfo.systemUptime,
      keepClosed: defaults.bool(forKey: "keepClosed"))
    detailsStatus = ""
    onChange(.connections)
  }
  private func restartDetails() {
    flowJob?.cancel()
    flowJob = nil
    if testing {
      actionJob?.cancel()
      operation = .idle
      actionStatus = ""
    }
    cancelProbe()
    flows = Flows()
    detailsStatus = localized("Waiting for data")
    guard key != nil else { return }
    startRoutePolling(deferFirst: !open && config != nil)
    guard open else { return }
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
    guard !Task.isCancelled else { return }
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
    // Keep the established log dialect on a transient /configs failure.
    let mihomo = config?.isMihomo ?? isMihomo ?? false
    if isMihomo != mihomo {
      isMihomo = mihomo
      syncLogs(restart: true)
    }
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
    guard open, peers.items[id]?.Online != false, let ip = peers.items[id]?.TailscaleIPs?.first, isIPAddress(ip) else {
      return
    }
    probeJob?.cancel()
    probingPeer = id
    onChange(.peers)
    probeJob = Task {
      let result: ProbeResult?
      if let tailnetAPI, let activeEndpoint {
        result = try? await tailnetAPI.ping(session, endpoint: activeEndpoint, ip: ip)
      } else if let tailscaleURL {
        let data = try? await TailCommand().run(tailscaleURL, ["ping", "--c", "3", "--timeout", "2s", ip])
        let pong = data.flatMap { String(decoding: $0, as: UTF8.self).split(separator: "\n").last { $0.contains("pong from") } }
        result = pong.flatMap { ProbeResult(line: String($0), at: Date()) }
      } else { result = nil }
      guard !Task.isCancelled else { return }
      probes[id] = (Date(), result)
      probingPeer = nil
      probeJob = nil
      onChange(.peers)
    }
  }
  private func syncLogs(restart: Bool = false) {
    let listen = trafficJob != nil && isMihomo != nil && (controller.isLocal || open)
    guard restart || listen != (logJob != nil) else { return }
    logJob?.cancel()
    logJob = nil
    logGeneration += 1
    guard listen, let isMihomo else { return }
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
          try await stream("logs", query: [.init(name: "level", value: isMihomo ? "warning" : "warn")], observer: observer)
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
    guard open, probingPeer != id, let minutes = Double(defaults.string(forKey: "probeCadence") ?? "5"),
      Date().timeIntervalSince(probes[id]?.time ?? .distantPast) >= minutes * 60 else { return }
    probe(id)
  }
  func selectPeer(_ id: String) {
    defaults.set(id, forKey: "preferredPeer")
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
      guard proxies[tag]?.isProxyLeaf == true, seen.insert(tag).inserted else { return nil }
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
    syncInbox(refresh: true)
    if key == nil {
      readKey()
      guard key != nil else { onChange(.all); return }
    }
    if tailnetAPI != nil && peers.backend == nil { stopPeers() }
    if total == nil { start(); return }
    syncPeerSampling()
    restartDetails()
    if let id = peerID { probe(id) }
    onChange(.all)
  }
}

// Only the visible Tailnet page needs a file list or standalone inbox count.
extension Monitor {
  private func stopInbox() {
    inboxJob?.cancel()
    readJob?.cancel()
    for job in deleteJobs.values { job.cancel() }
    deleteJobs.removeAll()
    inboxJob = nil
    readJob = nil
    inboxSource = nil
    inboxFiles = nil
    inboxError = nil
  }

  private func syncInbox(refresh: Bool = false) {
    let next = open ? taildrop : nil
    guard let next, tailnetPage == (next.api == nil ? .peers : .inbox) else {
      if inboxSource != nil { stopInbox() }
      return
    }
    if !refresh && inboxSource == next {
      markVisibleFilesRead()
      return
    }
    stopInbox()
    inboxSource = next
    switch next {
    case .tailscale(let cli):
      inboxJob = Task { [weak self] in
        while !Task.isCancelled {
          let waiting = try? await TailCommand.waitingCount(cli)
          guard !Task.isCancelled, self != nil else { return }
          if self?.standaloneWaiting != waiting {
            self?.standaloneWaiting = waiting
            self?.onChange(.peers)
          }
          try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
      }
    case .singBox(let api):
      inboxJob = Task { [weak self, session] in
        var delay: UInt64 = 1
        while !Task.isCancelled {
          do {
            try await api.inbox(session) { files in
              guard !Task.isCancelled else { return }
              delay = 1
              self?.updateInbox(files)
            }
            throw URLError(.networkConnectionLost)
          } catch {
            guard let self, !Task.isCancelled else { return }
            self.inboxFiles = nil
            self.inboxError = error.localizedDescription
            self.onChange(.inbox)
          }
          try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
          delay = min(30, delay * 2)
        }
      }
    }
  }

  private func updateInbox(_ files: [InboxFile]) {
    guard inboxFiles != files else { return }
    let old = inboxFiles
    inboxFiles = files
    if let old, old.elementsEqual(files, by: { $0.sameRow(as: $1) }) {
      onChange(.inboxProgress)
      return
    }
    inboxError = nil
    if !savedFiles.isEmpty {
      let present = Set(files)
      savedFiles = savedFiles.filter { present.contains($0.key) && (old != nil || FileManager.default.fileExists(atPath: $0.value.path)) }
    }
    markVisibleFilesRead()
    onChange(.inbox)
  }

  private func markVisibleFilesRead() {
    guard let api = inboxSource?.api, readJob == nil, (peers.inbox?.unread ?? 0) > 0,
      let ready = inboxFiles?.filter({ $0.received == nil }), !ready.isEmpty else { return }
    readJob = Task { [weak self, session] in
      defer {
        if let self, !Task.isCancelled {
          self.readJob = nil
          // Another file can finish while the acknowledgement is in flight.
          if self.inboxFiles?.filter({ $0.received == nil }) != ready { self.markVisibleFilesRead() }
        }
      }
      try? await api.markRead(session)
    }
  }

  func deleteFile(_ file: InboxFile, via api: TailnetAPI) {
    guard inboxSource?.api == api, file.received == nil, inboxFiles?.contains(file) == true,
      transfer?.running != true, deleteJobs[file.name] == nil else { return }
    inboxError = nil
    deleteJobs[file.name] = Task {
      guard !Task.isCancelled else { return }
      var failure: Error?
      do { try await api.delete(session, file: file) }
      catch { failure = error }
      guard !Task.isCancelled else { return }
      deleteJobs[file.name] = nil
      if let failure { inboxError = failure.localizedDescription }
      else if let files = inboxFiles, files.contains(file) {
        // The subscription may already have removed it or delivered a replacement.
        updateInbox(files.filter { $0 != file })
        return
      }
      onChange(.inbox)
    }
    onChange(.inbox)
  }
}

struct FileTransfer {
  enum Source: Equatable {
    case singBox(TailnetAPI), tailscale(URL)
    var api: TailnetAPI? {
      if case .singBox(let api) = self { return api }
      return nil
    }
  }
  enum Action {
    case send([URL], peer: String, name: String)
    case save([InboxFile], to: SaveTarget)
    case receiveAll(URL)
  }
  enum Phase: Equatable { case running, finished(Date), interrupted(String) }
  let source: Source, action: Action
  var fraction = 0.0, sent = 0, phase = Phase.running
  var savedURLs: [URL] = []
  var completed: Int { sent + savedURLs.count }
  var failures: [InboxFile: String] = [:]
  var currentFile: InboxFile? {
    guard case .save(let files, _) = action else { return nil }
    if !running { return files.first { failures[$0] != nil } }
    let index = completed + failures.count
    return files.indices.contains(index) ? files[index] : nil
  }
  var running: Bool { phase == .running }
  var error: String? {
    if case .interrupted(let reason) = phase { return reason }
    return nil
  }
  var progress: Double? { running && source.api != nil ? fraction : nil }
  var destination: String {
    switch action {
    case .send(_, _, let name): return name
    case .save(_, let target): return target.directory.lastPathComponent
    case .receiveAll(let folder): return folder.lastPathComponent
    }
  }
}

// This task outlives the transient popover. Only the inbox subscription follows its page.
extension Monitor {
  @discardableResult func startTransfer(_ action: FileTransfer.Action, via source: FileTransfer.Source,
    resumingAt first: Int = 0, confirmSend: () -> Bool = { true }) -> String? {
    guard transferJob == nil, source == taildrop else { return nil }
    var target: String?, batch: [OutgoingFile] = []
    if case .send(let files, let peer, _) = action {
      guard files.indices.contains(first) else { return nil }
      // Validate the whole remaining batch before the first file can leave this Mac.
      do { batch = try files.dropFirst(first).map(OutgoingFile.init) }
      catch { return error.localizedDescription }
      guard let device = sendTarget(peer) else { return localized("Offline") }
      guard confirmSend() else { return nil }
      guard transferJob == nil, source == taildrop, device == sendTarget(peer) else { return localized("Disconnected") }
      target = device
    }
    if case .save(let files, let destination) = action {
      guard !files.isEmpty, files.allSatisfy({ $0.received == nil }) else { return nil }
      if case .file = destination, files.count != 1 { return nil }
    }
    transfer = FileTransfer(source: source, action: action, sent: first)
    transferJob = Task {
      do {
        switch (source, action) {
        case (.singBox(let api), .send):
          guard let target else { throw Failure(localized("Offline")) }
          try await api.send(session, files: batch, peer: target) { completed, fraction in
            guard !Task.isCancelled, self.transferJob != nil else { return }
            let advanced = self.transfer?.sent != first + completed
            self.transfer?.sent = first + completed
            self.transfer?.fraction = fraction
            self.onChange(advanced ? .transfer : .transferProgress)
          }
        case (.singBox(let api), .save(let files, let destination)):
          for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            if index > 0 {
              transfer?.fraction = Double(index) / Double(files.count)
              onChange(.transfer)
            }
            do {
              let url = try await api.download(session, file: file, to: destination) { fraction in
                guard !Task.isCancelled else { return }
                self.transfer?.fraction = (Double(index) + fraction) / Double(files.count)
                self.onChange(.transferProgress)
              }
              try Task.checkCancellation()
              savedFiles[file] = url
              transfer?.savedURLs.append(url)
            } catch {
              try Task.checkCancellation()
              transfer?.failures[file] = error.localizedDescription
            }
          }
          if let file = files.first(where: { transfer?.failures[$0] != nil }),
            let reason = transfer?.failures[file] { throw Failure(reason) }
        case (.tailscale(let cli), .send):
          guard let target else { throw Failure(localized("Offline")) }
          for (index, file) in batch.enumerated() {
            try Task.checkCancellation()
            _ = try await TailCommand().run(cli, ["file", "cp", file.url.path, target], transfer: true)
            try Task.checkCancellation()
            transfer?.sent = first + index + 1
            onChange(.transfer)
          }
        case (.tailscale(let cli), .receiveAll(let folder)):
          guard folder.isFileURL, try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
          else { throw CocoaError(.fileNoSuchFile) }
          let output = try await TailCommand().run(cli, ["file", "get", "--verbose", "--conflict=rename", folder.path], transfer: true)
          try Task.checkCancellation()
          transfer?.savedURLs = TailCommand.receivedFiles(output, in: folder)
        default: throw Failure(localized("Disconnected"))
        }
        try Task.checkCancellation()
        transfer?.phase = .finished(Date())
      } catch {
        guard !Task.isCancelled else { return }
        transfer?.phase = .interrupted((error as? URLError)?.code == .networkConnectionLost
          ? localized("Connection lost before confirmation") : error.localizedDescription)
      }
      transferJob = nil
      if case .receiveAll = action { syncInbox(refresh: true) }
      onChange(.transfer)
    }
    onChange(.transfer)
    return nil
  }

  func dismissTransfer() {
    guard transfer != nil else { return }
    transferJob?.cancel()
    transferJob = nil
    transfer = nil
    onChange(.transfer)
  }
}
