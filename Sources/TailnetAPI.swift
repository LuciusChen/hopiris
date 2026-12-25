import Foundation

struct InboxCounts: Equatable {
  let waiting, receiving, unread: Int
}

struct InboxFile: Hashable {
  let name: String, size: Int64, sender: String?, modified: UInt64
  let received: Int64?

  func sameRow(as other: InboxFile) -> Bool {
    if received == nil || other.received == nil { return self == other }
    return name == other.name && size == other.size && sender == other.sender
  }
}

// Only an explicit Save As panel can authorize replacing an existing file.
enum SaveTarget {
  case folder(URL), file(URL)

  var directory: URL {
    switch self {
    case .folder(let url): return url
    case .file(let url): return url.deletingLastPathComponent()
    }
  }

  func commit(_ temp: URL, name: String) throws -> URL {
    switch self {
    case .file(let url):
      guard rename(temp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      return url
    case .folder(let folder):
      // Publish atomically. A separate existence check would race other writers.
      let original = folder.appendingPathComponent(name, isDirectory: false)
      let stem = original.deletingPathExtension().lastPathComponent
      let suffix = String(name.dropFirst(stem.count))
      var result = original, copy = 1
      while renamex_np(temp.path, result.path, UInt32(RENAME_EXCL)) != 0 {
        if errno == ENOTSUP || errno == EOPNOTSUPP {
          // Some volumes lack exclusive rename. Never replace an existing destination.
          if copyfile(temp.path, result.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL)) == 0 {
            return result
          }
        }
        guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try Task.checkCancellation()
        copy += 1
        result = folder.appendingPathComponent("\(stem) \(copy)\(suffix)", isDirectory: false)
      }
      return result
    }
  }
}

struct OutgoingFile {
  let url: URL, size: Int
  init(_ url: URL) throws {
    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard url.isFileURL, info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize else {
      throw Failure(localized("Choose regular files only"))
    }
    self.url = url
    self.size = size
  }
}

// The subset of sing-box's daemon/started_service.proto used by Tailnet.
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
      let counts = endpoint.number(11) == 0 ? nil : InboxCounts(
        waiting: Int(UInt32(clamping: endpoint.number(12))), receiving: Int(UInt32(clamping: endpoint.number(13))),
        unread: Int(UInt32(clamping: endpoint.number(14))))
      await receive(activeTag, TailStatus(BackendState: state, Peer: peers, local: local, inbox: counts))
      return false
    }
  }

  func ping(_ session: URLSession, endpoint: String, ip: String) async throws -> ProbeResult? {
    let payload = field(1, endpoint) + field(2, ip)
    var last: ProbeResult?, count = 0
    try await stream(session, "StartTailscalePing", payload, timeout: 6) { reply in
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

  private func stream(_ session: URLSession, _ method: String, _ payload: Data = Data(), timeout: TimeInterval = 300,
    consume: (Message) async throws -> Bool) async throws {
    guard let secret else { throw Failure(localized("Could not read Keychain.")) }
    var request = URLRequest(url: URL(string: address.origin + "/daemon.StartedService/" + method)!)
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    request.setValue("application/grpc-web+proto", forHTTPHeaderField: "Content-Type")
    request.setValue("1", forHTTPHeaderField: "X-Grpc-Web")
    if !secret.isEmpty { request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization") }
    guard payload.count <= 65535 else { throw URLError(.dataLengthExceedsMaximum) }
    request.httpBody = frame(payload)
    let body = ResponseBody()
    let task = session.dataTask(with: request)
    task.delegate = body
    task.resume()
    defer { task.cancel() }
    var frames = Frames()
    for try await chunk in body.chunks.stream {
      try Task.checkCancellation()
      frames.data.append(chunk)
      while let (flag, payload) = try frames.next() {
        try Task.checkCancellation()
        if flag == 128 {
          guard try finalStatus(payload) else { throw URLError(.badServerResponse) }
          return
        }
        if try await consume(Message(payload)) { return }
      }
      task.resume()
    }
    try Task.checkCancellation()
    guard (task.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "grpc-status") == "0",
      frames.data.isEmpty else { throw URLError(.networkConnectionLost) }
  }
}

// Use URLSession's data callbacks instead of awaiting each byte of a file. Pause the
// producer while the consumer writes to disk so a slow volume can't queue the whole file.
private final class ResponseBody: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  let chunks = AsyncThrowingStream<Data, Error>.makeStream()
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    do {
      let http = response as? HTTPURLResponse
      if http?.statusCode == 401 { throw Failure(localized("Check the sing-box API secret")) }
      if let status = http?.value(forHTTPHeaderField: "grpc-status") {
        try checkStatus(status, message: http?.value(forHTTPHeaderField: "grpc-message"))
      }
      guard http?.statusCode == 200, ["application/grpc-web", "application/grpc-web+proto"].contains(http?.mimeType)
      else { throw Failure(localized("Check the sing-box API address")) }
      completionHandler(.allow)
    } catch {
      chunks.continuation.finish(throwing: error)
      completionHandler(.cancel)
    }
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    dataTask.suspend()
    chunks.continuation.yield(data)
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    chunks.continuation.finish(throwing: error)
  }
}

// HTTP and WebSocket messages may split either the five-byte prefix or the payload.
private struct Frames {
  var data = Data()
  mutating func next() throws -> (UInt8, Data)? {
    guard data.count >= 5, let flag = data.first else { return nil }
    guard flag == 0 || flag == 128 else { throw URLError(.cannotDecodeContentData) }
    let size = data.dropFirst().prefix(4).reduce(0) { $0 << 8 | Int($1) }
    guard size <= 4 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
    guard data.count >= 5 + size else { return nil }
    let payload = data.dropFirst(5).prefix(size)
    data.removeFirst(5 + size)
    return (flag, payload)
  }
}

private func varint(_ value: Int) -> Data {
  var n = value, data = Data()
  while n >= 128 { data.append(UInt8(n & 127) | 128); n >>= 7 }
  data.append(UInt8(n))
  return data
}
private func field(_ key: UInt8, _ bytes: Data) -> Data {
  Data([key * 8 + 2]) + varint(bytes.count) + bytes
}
private func field(_ key: UInt8, _ text: String) -> Data { field(key, Data(text.utf8)) }
private func frame(_ bytes: Data) -> Data {
  var length = UInt32(bytes.count).bigEndian
  return Data([0]) + withUnsafeBytes(of: &length) { Data($0) } + bytes
}
private func checkStatus(_ status: String, message: String?) throws {
  switch status {
  case "0": return
  case "16": throw Failure(localized("Check the sing-box API secret"))
  default:
    if let message, !message.isEmpty { throw Failure(message.removingPercentEncoding ?? message) }
    throw Failure("gRPC " + status)
  }
}

private func finalStatus(_ bytes: Data) throws -> Bool {
  let lines = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline)
  func value(_ key: String) -> String? {
    lines.first { $0.lowercased().hasPrefix(key) }?.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
  }
  guard let status = value("grpc-status:") else { return false }
  try checkStatus(status, message: value("grpc-message:"))
  return true
}

// Nested fields share the frame buffer.
private struct Message {
  var bytes = [Int: [Data]]()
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
      OS: text(3), canReceiveFiles: number(17) != 0)
  }
  init(_ input: Data) throws {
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
        if key <= 17 { values[key] = value }
      case 1, 5:
        let count = field & 7 == 1 ? 8 : 4
        guard data.count >= count else { throw invalid }
        if key == 1 && count == 8 { values[key] = data.prefix(8).reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        data = data.dropFirst(count)
      case 2:
        let length = try varint()
        guard length <= data.count else { throw invalid }
        if key <= 12 {
          guard bytes[key, default: []].count < 65536 else { throw invalid }
          bytes[key, default: []].append(data.prefix(Int(length)))
        }
        data = data.dropFirst(Int(length))
      default: throw invalid
      }
    }
  }
}

extension TailnetAPI {
  func inbox(_ session: URLSession, receive: @MainActor ([InboxFile]) -> Void) async throws {
    try await stream(session, "SubscribeTaildropInbox", field(1, tag)) { reply in
      guard reply.text(1) == tag else { throw Failure(localized("Tailscale endpoint not found")) }
      var files = [InboxFile]()
      for key in [3, 2] {
        for bytes in reply.bytes[key, default: []] {
          let item = try Message(bytes)
          guard let name = item.text(1), name != ".", name != "..", !name.contains("/"),
            name.rangeOfCharacter(from: .controlCharacters) == nil else { throw URLError(.badServerResponse) }
          let receiving = key == 3
          files.append(InboxFile(name: name, size: Int64(bitPattern: item.number(2)),
            sender: item.text(receiving ? 5 : 3), modified: receiving ? 0 : item.number(4),
            received: receiving ? Int64(clamping: item.number(3)) : nil))
        }
      }
      await receive(files)
      return false
    }
  }

  func markRead(_ session: URLSession) async throws {
    try await stream(session, "MarkTaildropInboxRead", field(1, tag), timeout: 10) { _ in false }
  }

  func delete(_ session: URLSession, file: InboxFile) async throws {
    try await stream(session, "DeleteTaildropFile", field(1, tag) + field(2, file.name), timeout: 10) { _ in false }
  }

  func download(_ session: URLSession, file: InboxFile, to target: SaveTarget,
    progress: @MainActor (Double) -> Void) async throws -> URL {
    // Keep a partial download private and on the same volume as the chosen destination.
    let temp = target.directory.appendingPathComponent(".hopiris-" + UUID().uuidString)
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    var header = false, written: Int64 = 0, last = 0.0
    try await stream(session, "DownloadTaildropFile", field(1, tag) + field(2, file.name)) { reply in
      if !header {
        guard reply.number(1) == file.size, reply.bytes[2] == nil else { throw URLError(.badServerResponse) }
        header = true
      } else {
        guard let bytes = reply.bytes[2]?.last, bytes.count <= file.size - written else { throw URLError(.badServerResponse) }
        try output.write(contentsOf: bytes)
        written += Int64(bytes.count)
        let now = ProcessInfo.processInfo.systemUptime
        if now - last > 0.15 && file.size > 0 {
          last = now
          await progress(Double(written) / Double(file.size))
        }
      }
      return false
    }
    guard header && written == file.size else { throw URLError(.networkConnectionLost) }
    try output.close()
    try Task.checkCancellation()
    return try target.commit(temp, name: file.name)
  }

  // SendTaildropFiles is bidirectional. Read the endpoint's progress while writing,
  // and count a file only when the endpoint confirms it, not when our socket drains.
  func send(_ session: URLSession, files: [OutgoingFile], peer: String,
    progress: @escaping @MainActor (Int, Double) -> Void) async throws {
    guard let secret, secret.rangeOfCharacter(from: .controlCharacters) == nil else {
      throw Failure(localized("Check the sing-box API secret"))
    }
    guard !files.isEmpty, !peer.isEmpty else { throw URLError(.badURL) }
    var start = field(1, tag) + field(2, peer)
    let sizes = files.map(\.size)
    for file in files {
      start += field(3, field(1, file.url.lastPathComponent) + Data([16]) + varint(file.size))
    }
    guard start.count < 4 * 1024 * 1024 - 16 else { throw URLError(.dataLengthExceedsMaximum) }
    let url = URL(string: "ws" + address.origin.dropFirst(4) + "/daemon.StartedService/SendTaildropFiles")!
    let socket = session.webSocketTask(with: url, protocols: ["grpc-websockets"])
    socket.delegate = SocketObserver.shared
    socket.resume()
    defer { socket.cancel() }
    try await withTaskCancellationHandler {
      var metadata = "Content-Type: application/grpc-web+proto\r\n"
      if !secret.isEmpty { metadata += "Authorization: Bearer " + secret + "\r\n" }
      try await socket.send(.data(Data(metadata.utf8)))
      try await socket.send(.data(Data([0]) + frame(field(1, start))))
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          for item in files {
            try Task.checkCancellation()
            // A path may have become a symlink while the confirmation was on screen.
            let fd = open(item.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            while let chunk = try file.read(upToCount: 16 * 1024 - 64), !chunk.isEmpty {
              try Task.checkCancellation()
              try await socket.send(.data(Data([0]) + frame(field(2, field(1, chunk)))))
            }
            try await socket.send(.data(Data([0]) + frame(field(3, Data()))))
          }
          try await socket.send(.data(Data([1])))
        }
        group.addTask { try await readProgress(socket, sizes: sizes, progress: progress) }
        do { while try await group.next() != nil {} }
        catch { socket.cancel(); throw error }
      }
    } onCancel: { socket.cancel() }
  }

  private func readProgress(_ socket: URLSessionWebSocketTask, sizes: [Int],
    progress: @MainActor (Int, Double) -> Void) async throws {
    var frames = Frames(), completed = 0, sent = 0.0, last = 0.0
    let total = sizes.reduce(0.0) { $0 + Double($1) }
    while true {
      guard case .data(let data) = try await socket.receive() else { throw URLError(.badServerResponse) }
      frames.data.append(data)
      while let (flag, payload) = try frames.next() {
        if flag == 128 {
          if try finalStatus(payload) {
            guard completed == sizes.count else { throw URLError(.networkConnectionLost) }
            return
          }
          continue
        }
        guard let bytes = try Message(payload).bytes[1]?.last else { continue } // byte acknowledgement
        let update = try Message(bytes)
        guard completed < sizes.count, update.number(1) == completed, update.number(2) <= sizes[completed]
        else { throw URLError(.badServerResponse) }
        let current = sent + Double(update.number(2))
        let now = ProcessInfo.processInfo.systemUptime
        if update.number(3) != 0 {
          guard update.number(2) == sizes[completed] else { throw URLError(.badServerResponse) }
          completed += 1
          sent = current
        } else if now - last < 0.15 { continue }
        last = now
        await progress(completed, total > 0 ? current / total : Double(completed) / Double(sizes.count))
      }
    }
  }
}
