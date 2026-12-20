import Foundation

// Only the two server streams used by Tailnet, from sing-box's daemon/started_service.proto.
struct TailnetAPI: Equatable {
  let address: ControllerAddress
  let tag: String
  var secret: String?
  var account: String { "tailnet." + address.origin }

  func subscribe(_ session: URLSession, receive: @MainActor (String, TailStatus) -> Void) async throws {
    try await stream(session, "SubscribeTailscaleStatus") { update in
      let endpoints = update.bytes[1, default: []]
      if tag.isEmpty && endpoints.count > 1 { throw Failure(localized("Specify a Tailscale endpoint tag")) }
      var selected: Message?
      for item in endpoints {
        let endpoint = try Message(item)
        if tag.isEmpty || endpoint.text(1) == tag { selected = endpoint; break }
      }
      guard let endpoint = selected,
        let activeTag = endpoint.text(1), let state = endpoint.text(2)
      else { throw Failure(localized("Tailscale endpoint not found")) }
      var peers = [String: PeerSample]()
      for group in endpoint.bytes[8, default: []] {
        for item in try Message(group).bytes[5, default: []] {
          try Task.checkCancellation()
          let peer = try Message(item)
          let info = peer.device
          guard let id = info.ID ?? info.TailscaleIPs?.first else { continue }
          let totals = Totals(download: Int64(clamping: peer.number(9)), upload: Int64(clamping: peer.number(10)))
          peers[id] = PeerSample(device: info, counters: totals)
        }
      }
      let local = try endpoint.bytes[7]?.last.map { try Message($0).device }
      await receive(activeTag, TailStatus(BackendState: state, Peer: peers, local: local))
      return false
    }
  }

  func ping(_ session: URLSession, endpoint: String, ip: String) async throws -> ProbeResult? {
    var payload = [UInt8]()
    for (key, string) in [(UInt8(10), endpoint), (UInt8(18), ip)] {
      payload.append(key)
      var n = string.utf8.count
      while n >= 128 { payload.append(UInt8(n & 127) | 128); n >>= 7 }
      payload.append(UInt8(n))
      payload += string.utf8
    }
    var last: ProbeResult?, count = 0
    try await stream(session, "StartTailscalePing", payload) { reply in
      let ms = Double(bitPattern: reply.number(1))
      guard reply.text(6) == nil, ms.isFinite, ms >= 0 else { return true }
      let direct = reply.number(2) != 0 || reply.text(3) != nil
      let route: String
      if direct { route = localized("Direct") }
      else if reply.text(7) != nil { route = localized("Peer relay") }
      else if let code = reply.text(5) { route = "DERP · " + code.uppercased() }
      else if reply.number(4) > 0 { route = "DERP · \(reply.number(4))" }
      else { return true }
      let latency = ms < 0.5 ? String(format: "%.0f µs", ms * 1000) : String(format: "%.0f ms", ms)
      last = ProbeResult(route: route, latency: latency, at: Date())
      count += 1
      return direct || count == 3
    }
    return last
  }

  private func stream(_ session: URLSession, _ method: String, _ payload: [UInt8] = [],
    consume: (Message) async throws -> Bool) async throws {
    guard let secret else { throw Failure(localized("Could not read Keychain.")) }
    var request = URLRequest(url: URL(string: address.origin + "/daemon.StartedService/" + method)!)
    request.httpMethod = "POST"
    request.timeoutInterval = payload.isEmpty ? 300 : 6
    request.setValue("application/grpc-web+proto", forHTTPHeaderField: "Content-Type")
    request.setValue("1", forHTTPHeaderField: "X-Grpc-Web")
    if !secret.isEmpty { request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization") }
    guard payload.count <= 65535 else { throw URLError(.dataLengthExceedsMaximum) }
    var length = UInt32(payload.count).bigEndian
    request.httpBody = Data([0]) + withUnsafeBytes(of: &length) { Data($0) } + payload
    let (bytes, response) = try await session.bytes(for: request, delegate: SocketObserver.shared)
    defer { bytes.task.cancel() }
    let http = response as? HTTPURLResponse
    let denied = Failure(localized("Check the sing-box API secret"))
    if http?.statusCode == 401 || http?.value(forHTTPHeaderField: "grpc-status") == "16" { throw denied }
    guard http?.statusCode == 200, ["application/grpc-web", "application/grpc-web+proto"].contains(http?.mimeType)
    else { throw Failure(localized("Check the sing-box API address")) }

    // The stream stays open. Bound each frame and stop reading immediately when the probe is done.
    var iterator = bytes.makeAsyncIterator()
    while let flag = try await iterator.next() {
      try Task.checkCancellation()
      guard flag == 0 || flag == 128 else { throw URLError(.cannotDecodeContentData) }
      var size = 0
      for _ in 0..<4 {
        guard let byte = try await iterator.next() else { throw URLError(.badServerResponse) }
        size = size << 8 | Int(byte)
      }
      guard size <= 4 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
      var frame = [UInt8]()
      frame.reserveCapacity(size)
      for _ in 0..<size {
        guard let byte = try await iterator.next() else { throw URLError(.badServerResponse) }
        frame.append(byte)
      }
      if flag == 128 {
        let status = String(decoding: frame, as: UTF8.self).lowercased().split(whereSeparator: \.isNewline)
        if status.contains("grpc-status: 16") { throw denied }
        guard status.contains("grpc-status: 0") else { throw URLError(.badServerResponse) }
        return
      }
      if try await consume(Message(frame[...])) { return }
    }
    throw URLError(.networkConnectionLost)
  }
}

// Decode only the wire types in the status and ping messages. Nested fields share the frame buffer.
private struct Message {
  var bytes = [Int: [ArraySlice<UInt8>]]()
  private var values = [Int: UInt64]()
  func number(_ key: Int) -> UInt64 { values[key] ?? 0 }
  func text(_ key: Int) -> String? {
    guard let value = bytes[key]?.last, !value.isEmpty else { return nil }
    return String(bytes: value, encoding: .utf8)
  }
  var device: PeerInfo {
    let ips = bytes[4, default: []].compactMap { String(bytes: $0, encoding: .utf8) }.filter(isIPAddress)
    let seen = number(16)
    return PeerInfo(HostName: text(1), DNSName: text(2), TailscaleIPs: ips, PrimaryRoutes: nil,
      Online: number(5) != 0, ID: text(12),
      LastSeen: seen > 0 && seen < 253402300800 ? Date(timeIntervalSince1970: Double(seen)).ISO8601Format() : nil,
      OS: text(3))
  }
  init(_ input: ArraySlice<UInt8>) throws {
    var data = input
    let invalid = URLError(.cannotDecodeContentData)
    func varint() throws -> UInt64 {
      var n: UInt64 = 0
      for shift in stride(from: 0, through: 63, by: 7) {
        guard let byte = data.popFirst(), shift < 63 || byte <= 1 else { throw invalid }
        n |= UInt64(byte & 127) << shift
        if byte < 128 { return n }
      }
      throw invalid
    }
    while !data.isEmpty {
      let field = try varint()
      guard field >= 8 && field <= UInt32.max else { throw invalid }
      let key = Int(field >> 3)
      switch field & 7 {
      case 0:
        let value = try varint()
        if key <= 16 { values[key] = value }
      case 1, 5:
        let count = field & 7 == 1 ? 8 : 4
        guard data.count >= count else { throw invalid }
        if key == 1 && count == 8 { values[key] = data.prefix(8).reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        data = data.dropFirst(count)
      case 2:
        let length = try varint()
        guard length <= data.count else { throw invalid }
        if key <= 12 && length > 0 {
          guard bytes[key, default: []].count < 65536 else { throw invalid }
          bytes[key, default: []].append(data.prefix(Int(length)))
        }
        data = data.dropFirst(Int(length))
      default: throw invalid
      }
    }
  }
}
