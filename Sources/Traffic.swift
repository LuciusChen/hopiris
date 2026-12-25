import Darwin
import Foundation

struct ProbeResult {
  let time: Date
  let route: String
  let latency: String
  init(route: String, latency: String, at time: Date) {
    self.route = route
    self.latency = latency
    self.time = time
  }
  var isDERP: Bool { route.uppercased().hasPrefix("DERP") }
  var displayRoute: String {
    if isDERP { return route }
    // A directly reached peer is reported as a numeric endpoint.
    if let url = URLComponents(string: "udp://" + route), let host = url.host,
      isIPAddress(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
    {
      return localized("Direct")
    }
    return route
  }
  init?(line: String, at time: Date) {
    guard let via = line.range(of: " via "),
      let duration = line.range(of: " in ", options: .backwards),
      via.upperBound <= duration.lowerBound
    else { return nil }
    self.time = time
    let segment = String(line[via.upperBound..<duration.lowerBound])
    if segment.hasPrefix("DERP("), segment.hasSuffix(")") {
      route = "DERP · " + segment.dropFirst(5).dropLast().uppercased()
    } else {
      route = segment
    }
    let raw = line[duration.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    let number = raw.prefix { $0.isNumber || $0 == "." || $0 == "<" }
    let unit = raw.dropFirst(number.count).trimmingCharacters(in: .whitespaces)
    latency =
      !number.isEmpty && ["ms", "µs", "μs", "us", "ns", "s"].contains(unit)
      ? String(number) + " " + unit : raw
  }
}

struct Rate: Equatable {
  var down = 0.0
  var up = 0.0
  static func + (l: Self, r: Self) -> Self { .init(down: l.down + r.down, up: l.up + r.up) }
  func scaled(_ scale: Double) -> Self { .init(down: down * scale, up: up * scale) }
}

func speed(_ bytes: Double, compact: Bool = false) -> String {
  if compact && bytes < 1000 { return bytes > 0 ? "<1K" : "0K" }
  if !compact && bytes > 0 && bytes < 1 { return "<1 B/s" }
  let units = compact ? ["B", "K", "M", "G", "T"] : ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
  var n = max(0, bytes)
  var i = 0
  while (compact ? n.rounded() : n) >= 1000 && i < units.count - 1 {
    n /= 1000
    i += 1
  }
  let digits = (i < 2 || n >= (compact ? 99.95 : 100)) ? 0 : (compact || n >= 10 ? 1 : 2)
  return String(format: "%.*f", digits, n) + (compact ? "" : " ") + units[i]
}

struct WindowRate {
  private var intervals: [(start: Double, end: Double, rate: Rate)] = []
  mutating func push(_ rate: Rate, end: Double, seconds: Double) -> Rate {
    intervals.removeAll { $0.end <= end - 3 }
    intervals.append((end - seconds, end, rate))
    var weighted = Rate()
    var duration = 0.0
    for s in intervals {
      let dt = max(0, s.end - max(end - 3, s.start))
      weighted = weighted + s.rate.scaled(dt)
      duration += dt
    }
    return duration > 0 ? weighted.scaled(1 / duration) : Rate()
  }
}

struct Totals: Decodable {
  let download: Int64
  let upload: Int64
  func since(_ old: Self, seconds: Double) -> Rate {
    guard seconds > 0, download >= old.download, upload >= old.upload else { return Rate() }
    return Rate(
      down: Double(download - old.download) / seconds, up: Double(upload - old.upload) / seconds)
  }
}

struct TrafficMessage: Decodable { let down, up: Double }
struct Snapshot: Decodable { let connections: [Connection]? }
struct Connection: Decodable {
  let id: String, metadata: Metadata, chains: [String]?, download: Int64, upload: Int64
  let rule, start: String?
  var rulePayload: String? = nil
  var matchedRule: String? {
    guard let payload = rulePayload, !payload.isEmpty, payload != rule else { return rule }
    guard let rule, !rule.isEmpty else { return payload }
    return rule + " · " + payload
  }
  struct Metadata: Decodable {
    let host, destinationIP, destinationPort, network: String?
    var processPath: String? = nil, process: String? = nil, sourceIP: String? = nil
    var processSource: String? {
      [processPath, process].compactMap { $0 }.first { !$0.isEmpty && $0 != "-" }
    }
    var appBundlePath: String? {
      guard let path = processSource, path.hasPrefix("/"), let range = path.range(of: ".app/") else { return nil }
      return String(path[..<range.lowerBound]) + ".app"
    }
    func clientName(mergeBundle: Bool) -> String? {
      if mergeBundle, let path = appBundlePath { return URL(fileURLWithPath: path, isDirectory: false).deletingPathExtension().lastPathComponent }
      guard let source = processSource else { return nil }
      if source.hasPrefix("/") { return URL(fileURLWithPath: source, isDirectory: false).lastPathComponent }
      return source
    }
  }
  var totals: Totals { Totals(download: download, upload: upload) }
  var host: String {
      [metadata.host, metadata.destinationIP].compactMap { $0 }.first { !$0.isEmpty }
      ?? localized("Unknown destination")
  }
  var target: String {
    let address = host.contains(":") ? "[" + host + "]" : host
    return address + (metadata.destinationPort.map { ":" + $0 } ?? "")
  }
}
struct Outbounds: Decodable { let proxies: [String: Outbound] }
struct Outbound: Decodable, Equatable {
  struct Sample: Decodable, Equatable { let delay: Int }
  let type: String, now: String?, all: [String]?, history: [Sample]?
  var hidden: Bool? = nil
  var isAutomatic: Bool { ["urltest", "fallback", "loadbalance"].contains(type.lowercased()) }
  var delay: Int? { (history?.last?.delay).flatMap { $0 > 0 ? $0 : nil } }
  var latency: String? { delay.map { "\($0) ms" } }
  var isProxyLeaf: Bool {
    let nonProxy = ["", "direct", "block", "reject", "dns", "compatible", "pass", "selector", "rejectdrop", "tailscale"]
    return all == nil && !isAutomatic && !nonProxy.contains(type.lowercased())
  }
}
struct LogFrame: Decodable {
  let type, payload: String
}
struct CoreEvent {
  let id = UUID().uuidString
  let time: Date, level: String, text: String
  init?(_ frame: LogFrame, at date: Date = Date()) {
    let severity = frame.type.lowercased()
    guard ["warn", "warning", "error", "fatal", "panic"].contains(severity) else { return nil }
    let stripped = frame.payload.replacingOccurrences(
      of: #"\x1B\[[0-9;]*m"#, with: "", options: .regularExpression
    )
    .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !stripped.isEmpty else { return nil }
    time = date
    level = severity
    text = String(stripped.prefix(4096))
  }
  // Extract only fields named in the log message itself. Connection snapshot
  // IDs and core log context IDs belong to different namespaces.
  var destination: String? {
    for marker in ["connection to ", "exchange failed for ", "query timeout for "] {
      guard let opening = text.range(of: marker) else { continue }
      let field = text[opening.upperBound...].prefix { !$0.isWhitespace }
      if !field.isEmpty { return String(field) }
    }
    return nil
  }
  var outbound: String? {
    guard let range = text.range(of: "using outbound/"),
      let start = text[range.upperBound...].firstIndex(of: "["),
      let end = text[start...].firstIndex(of: "]")
    else { return nil }
    return String(text[text.index(after: start)..<end])
  }
  var summary: String {
    let cause = text.components(separatedBy: ": ").last ?? text
    switch cause.lowercased() {
    case let s where s.contains("timeout") || s.contains("timed out"): return localized("Timeout")
    case let s where s.contains("connection reset"): return localized("Reset")
    case let s where s.contains("connection refused"): return localized("Refused")
    default: return cause.isEmpty ? severity : cause
    }
  }
  var severity: String { localized(["warn", "warning"].contains(level) ? "Warning" : "Error") }
}

struct ControllerConfig: Decodable, Equatable {
  let mode: String?
  static let standardModes = ["rule", "global", "direct"]
  var declaredModes: [String]? = nil
  var unifiedDelay: Bool? = nil, findProcessMode: String? = nil
  var port: Int? = nil, mixedPort: Int? = nil, socksPort: Int? = nil
  enum CodingKeys: String, CodingKey {
    case mode
    case declaredModes = "mode-list"
    case unifiedDelay = "unified-delay"
    case findProcessMode = "find-process-mode"
    case port
    case mixedPort = "mixed-port"
    case socksPort = "socks-port"
  }
  // Both cores can return meta=true from /version. Prefer explicit capabilities.
  var isMihomo: Bool { declaredModes == nil && unifiedDelay != nil && findProcessMode != nil }
  var modes: [String]? {
    guard isMihomo, let mode, Self.standardModes.contains(mode.lowercased()) else { return declaredModes }
    return Self.standardModes
  }
  var displayMode: String? {
    guard let name = mode?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
      return nil
    }
    switch name.lowercased() {
    case "rule": return localized("Rule")
    case "global": return localized("Global")
    case "direct": return localized("Direct")
    default: return name
    }
  }
}

// sing-box exposes the default outbound as GLOBAL.now. A selector (including
// URLTest) can select another group, so follow the choices to the terminal tag.
func selectedPath(from group: String, in proxies: [String: Outbound]) -> [String] {
  var path: [String] = []
  var seen: Set<String> = [group]
  var next = proxies[group]?.now
  while let tag = next, !tag.isEmpty, seen.insert(tag).inserted, let node = proxies[tag] {
    path.append(tag)
    if node.all == nil { return path }
    next = node.now
  }
  return []
}

func flagCode(_ character: Character) -> String? {
  let scalars = character.unicodeScalars
  guard scalars.count == 2, scalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) else { return nil }
  return String(scalars.map { Character(UnicodeScalar($0.value - 0x1F1E6 + 65)!) })
}

func regionCode(_ tag: String) -> String? {
  if let code = tag.lazy.compactMap(flagCode).first { return code }
  let tokens = tag.uppercased().split { !$0.isLetter }
  let aliases = [("HK", ["Hong Kong", "香港"]), ("TW", ["Taiwan", "台湾", "台灣", "臺灣"]),
    ("JP", ["Japan", "日本"]), ("SG", ["Singapore", "新加坡"]), ("US", ["United States", "美国", "美國"])]
  return aliases.first { code, names in
    tokens.contains(Substring(code)) || names.contains { tag.localizedCaseInsensitiveContains($0) }
  }?.0
}

// Each region gets one shortcut. Keep its selected node as the representative.
func quickNodes(_ options: [String], selected: String?) -> [String] {
  let selectedRegion = selected.flatMap(regionCode)
  var groups = Set<String>(), result: [String] = []
  for tag in options {
    let group = regionCode(tag) ?? tag
    guard groups.insert(group).inserted else { continue }
    result.append(group == selectedRegion ? selected ?? tag : tag)
    if result.count == 5 { break }
  }
  return result
}

func isIPAddress(_ value: String) -> Bool {
  let address = String(value.prefix { $0 != "%" })
  var v4 = in_addr(), v6 = in6_addr()
  return inet_pton(AF_INET, address, &v4) == 1 || inet_pton(AF_INET6, address, &v6) == 1
}

private func timestamp(_ text: String) -> Date? {
  try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")))
}

struct FlowRow {
  func isProxy(in proxies: [String: Outbound]) -> Bool {
    connection.chains?.first.flatMap { proxies[$0]?.isProxyLeaf } ?? false
  }
  var id: String { connection.id }
  var rate: Rate
  let seen: Double
  let started: Date, connection: Connection
}
struct Flows {
  private var active: [String: WindowRate] = [:]
  private(set) var rows: [String: FlowRow] = [:]
  func isActive(_ id: String) -> Bool { active[id] != nil }

  mutating func ingest(_ inputs: [Connection], at now: Double, keepClosed: Bool = true) {
    var next: [String: WindowRate] = [:]
    next.reserveCapacity(inputs.count)
    for c in inputs {
      let old = rows[c.id]
      var rate = Rate()
      if var window = active.removeValue(forKey: c.id), let old, now > old.seen, now - old.seen < 10 {
        let dt = now - old.seen
        rate = window.push(c.totals.since(old.connection.totals, seconds: dt), end: now, seconds: dt)
        next[c.id] = window
      } else {
        next[c.id] = WindowRate()
      }
      let started = old?.started ?? c.start.flatMap(timestamp) ?? Date()
      rows[c.id] = FlowRow(rate: rate, seen: now, started: started, connection: c)
    }
    // Only IDs left in the previous sample have just closed.
    for id in active.keys { rows[id]?.rate = Rate() }
    active = next
    removeClosed(through: keepClosed ? now - 45 : .infinity)
  }
  mutating func removeClosed(through cutoff: Double = .infinity) {
    guard rows.count > active.count else { return }
    let expired = rows.compactMap { id, row in row.seen <= cutoff && !isActive(id) ? id : nil }
    for id in expired { rows.removeValue(forKey: id) }
    // Removing keys keeps the peak allocation, even with just one long-lived flow.
    if rows.count < rows.capacity / 4 { rows = rows.compactMapValues { $0 } }
  }
}

struct TailStatus: Decodable {
  let BackendState: String, Peer: [String: PeerSample]?
  var TailscaleIPs: [String]? = nil
  var local: PeerInfo? = nil
  var inbox: InboxCounts? = nil
  enum CodingKeys: String, CodingKey {
    case BackendState, Peer, TailscaleIPs
    case local = "Self"
  }
}
struct PeerSample: Decodable {
  let device: PeerInfo, counters: Totals
  init(device: PeerInfo, counters: Totals) {
    self.device = device
    self.counters = counters
  }
  private enum ByteKeys: String, CodingKey { case RxBytes, TxBytes }
  init(from decoder: Decoder) throws {
    device = try PeerInfo(from: decoder)
    let values = try decoder.container(keyedBy: ByteKeys.self)
    counters = try Totals(download: values.decodeIfPresent(Int64.self, forKey: .RxBytes) ?? 0,
      upload: values.decodeIfPresent(Int64.self, forKey: .TxBytes) ?? 0)
  }
}
struct PeerInfo: Decodable, Equatable {
  let HostName: String?, DNSName: String?, TailscaleIPs: [String]?, PrimaryRoutes: [String]?
  var Online: Bool? = nil, ID: String? = nil, PublicKey: String? = nil, LastSeen: String? = nil
  var OS: String? = nil, TaildropTarget: Int? = nil
  var canReceiveFiles: Bool? = nil
  var tailDNS: String? { DNSName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
  var deviceSymbol: String {
    switch OS?.lowercased() {
    case "ios", "android": return "smartphone"
    case "macos", "darwin": return "laptopcomputer"
    case "windows": return "desktopcomputer"
    case "linux", "freebsd": return "server.rack"
    default: return "network"
    }
  }
  var dnsLabel: String? { DNSName?.split(separator: ".").first.map(String.init) }
  var lastSeenDate: Date? {
    guard let LastSeen, !LastSeen.hasPrefix("0001-") else { return nil }
    return timestamp(LastSeen)
  }
}
struct Peers {
  private var previous: [String: Totals] = [:], time: Double?
  private(set) var items: [String: PeerInfo] = [:]
  private(set) var total: Rate?
  private(set) var localIP: String?, local: PeerInfo?, backend: String?
  private(set) var inbox: InboxCounts?
  func sameDevices(as other: Peers) -> Bool {
    backend == other.backend && local == other.local && localIP == other.localIP && items == other.items && inbox == other.inbox
  }
  mutating func ingest(_ status: TailStatus, at now: Double) {
    guard status.BackendState == "Running" else {
      self = Self()
      backend = status.BackendState
      local = status.local
      return
    }
    local = status.local
    inbox = status.inbox
    backend = status.BackendState
    let ips = Set((status.TailscaleIPs ?? []) + (local?.TailscaleIPs ?? []))
    localIP = status.TailscaleIPs?.first ?? local?.TailscaleIPs?.first
    let samples = (status.Peer ?? [:]).filter { key, sample in
      let peer = sample.device
      if let ownID = local?.ID, !ownID.isEmpty, peer.ID == ownID { return false }
      if let ownKey = local?.PublicKey, ownKey == key || ownKey == peer.PublicKey { return false }
      return ips.isDisjoint(with: peer.TailscaleIPs ?? [])
    }
    let elapsed = time.map { now - $0 } ?? 0
    items = samples.mapValues(\.device)
    let current = samples.mapValues(\.counters)
    total = elapsed > 0 && elapsed < 15 ? current.reduce(Rate()) { sum, entry in
      guard let old = previous[entry.key] else { return sum }
      return sum + entry.value.since(old, seconds: elapsed)
    } : nil
    previous = current
    time = now
  }
}
