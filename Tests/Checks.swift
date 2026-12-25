import AppKit
import Foundation
import Network

// Short protobuf fields from daemon/started_service.proto.
private func field(_ n: UInt8, _ value: [UInt8]) -> [UInt8] {
  precondition(value.count < 128)
  return [n * 8 + 2, UInt8(value.count)] + value
}

private final class TestKeys: ControllerKeys {
  var values: [String: String] = [:]
  func read(_ account: String) throws -> String { values[account] ?? "" }
  func save(_ value: String, for account: String) throws { values[account] = value.isEmpty ? nil : value }
}

private final class ControllerFixture: URLProtocol {
  private static var mode = CommandLine.arguments.contains("--global") ? "Global" : CommandLine.arguments.contains("--direct") ? "Direct" : "Rule"
  private static var choice = "Auto"
  private static var failFirstDownload = true, disconnectInbox = true
  private static var markRequests = 0, deleteRequests = 0
  static var readAttempts: Int {
    lock.lock()
    defer { lock.unlock() }
    return markRequests
  }
  private static let lock = NSLock()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    Self.lock.lock()
    defer { Self.lock.unlock() }
    let url = request.url!
    var body = request.httpBody ?? Data()
    if body.isEmpty, let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var bytes = [UInt8](repeating: 0, count: 128)
      while true {
        let n = stream.read(&bytes, maxLength: bytes.count)
        if n <= 0 { break }
        body.append(contentsOf: bytes.prefix(n))
      }
    }
    if url.path.hasPrefix("/daemon.StartedService/") {
      precondition(request.httpMethod == "POST" && url.port == 9095)
      precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer tail-test")
      precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/grpc-web+proto")
      let headerError = url.lastPathComponent == "DownloadTaildropFile" && body.suffix(6) == Data("header".utf8)
      var headers = ["Content-Type": "application/grpc-web+proto"]
      if headerError { headers["grpc-status"] = "7"; headers["grpc-message"] = "Access%20Denied" }
      client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
        headerFields: headers)!, cacheStoragePolicy: .notAllowed)
      if headerError { client?.urlProtocolDidFinishLoading(self); return }
      func send(_ bytes: [UInt8]) {
        client?.urlProtocol(self, didLoad: Data([0, 0, 0]))
        client?.urlProtocol(self, didLoad: Data([UInt8(bytes.count >> 8), UInt8(bytes.count & 255)] + bytes))
      }
      if url.lastPathComponent == "SubscribeTailscaleStatus" {
        precondition(body == Data(repeating: 0, count: 5))
        let device = field(1, Array("router".utf8)) + field(4, Array("100.64.0.2".utf8))
        let peer = device + field(12, Array("node".utf8)) + [40, 1, 72, 123, 80, 11, 136, 1, 1]
        let offline = field(1, Array("phone".utf8)) + field(12, Array("mobile".utf8))
        let local = field(1, Array("box".utf8)) + field(4, Array("100.64.0.1".utf8))
        let state = field(2, Array("Running".utf8))
        let group = field(8, field(5, peer) + field(5, offline))
        let endpoint = field(1, Array("ts".utf8)) + state + field(7, local) + group
        send(field(1, field(1, Array("other".utf8)) + state) + field(1, endpoint + [88, 1, 96, 1, 112, 1]))
      } else if url.lastPathComponent.contains("Taildrop") {
        let tag = field(1, Array("ts".utf8))
        precondition(body.dropFirst(5).starts(with: tag))
        var rpcStatus = "Grpc-Status: 0\r\n"
        switch url.lastPathComponent {
        case "SubscribeTaildropInbox":
          if Self.disconnectInbox {
            Self.disconnectInbox = false
            send(tag + field(2, field(1, Array("before.txt".utf8))))
            client?.urlProtocolDidFinishLoading(self)
            return
          }
          let ready = ["文件.txt", "批次.csv", "报告.pdf", "remove.txt"].flatMap { filename -> [UInt8] in
            field(2, field(1, Array(filename.utf8)) + [16, 3] + field(3, Array("router".utf8)))
          }
          for progress: UInt8 in [1, 4] {
            let receiving = field(3, field(1, Array("partial".utf8)) + [16, 10, 24, progress])
            send(tag + ready + receiving)
          }
          return
        case "MarkTaildropInboxRead":
          Self.markRequests += 1
          if Self.markRequests == 1 { rpcStatus = "grpc-status: 14\r\n" }
          else { send([]) }
        case "DeleteTaildropFile":
          precondition(body.dropFirst(5) == Data(tag + field(2, Array("remove.txt".utf8))))
          Self.deleteRequests += 1
          precondition(Self.deleteRequests <= 2)
          if Self.deleteRequests == 1 { rpcStatus = "grpc-status: 14\r\n" }
          else { send([]) }
        case "DownloadTaildropFile":
          let requested = String(decoding: body.dropFirst(5 + tag.count + 2), as: UTF8.self)
          send([8, 3])
          send(field(2, [0, 128, 255]))
          if requested == "cancel" { return }
          if requested == "truncated" || (requested == "批次.csv" && Self.failFirstDownload) {
            if requested == "批次.csv" { Self.failFirstDownload = false }
            client?.urlProtocolDidFinishLoading(self)
            return
          }
          if requested == "trailer" { rpcStatus = "grpc-status: 13\r\nGrpc-Message: Disk%20Full\r\n" }
          else { precondition(["文件.txt", "批次.csv", "报告.pdf"].contains(requested)) }
        default: preconditionFailure()
        }
        let status = Array(rpcStatus.utf8)
        client?.urlProtocol(self, didLoad: Data([128, 0, 0, 0, UInt8(status.count)] + status))
        client?.urlProtocolDidFinishLoading(self)
      } else {
        precondition(url.lastPathComponent == "StartTailscalePing")
        let query = field(1, Array("ts".utf8)) + field(2, Array("100.64.0.2".utf8))
        precondition(body == Data([0, 0, 0, 0, UInt8(query.count)] + query))
        let latency: [UInt8] = [9, 0, 0, 0, 0, 0, 0, 16, 64] // double 4.0
        let relay = latency + field(5, Array("hkg".utf8))
        send(relay)
        if CommandLine.arguments.contains("--derp") { send(relay); send(relay) }
        else { send(latency + [16, 1]) }
      }
      return
    }
    let fields = (try? JSONDecoder().decode([String: String].self, from: body)) ?? [:]
    var status = 200
    let response: [String: Any]
    let mihomo = url.host == "127.0.0.1" && url.port == 9091
    switch (request.httpMethod, url.path) {
    case ("GET", "/configs") where mihomo:
      response = ["mode": Self.mode.lowercased(), "unified-delay": false, "find-process-mode": "strict", "mixed-port": 7890]
    case ("PATCH", "/configs") where mihomo && ["rule", "global", "direct"].contains(fields["mode"] ?? ""):
      Self.mode = fields["mode"]!
      response = [:]
    case ("GET", "/configs"): response = ["mode": Self.mode, "mode-list": CommandLine.arguments.contains("--global") ? ["Rule", "Global", "Direct"] : ["Rule", "Direct"]]
    case ("GET", "/proxies"):
      var proxies: [String: Any] = [
          "GLOBAL": ["type": "Fallback", "all": ["Proxy"], "now": "Proxy"],
          "Proxy": ["type": "Selector", "all": ["Auto", "jp"], "now": Self.choice],
          "Auto": ["type": "URLTest", "all": ["hk"], "now": "hk"],
          "IPv6": ["type": "URLTest", "all": ["jp"], "now": "jp"], "hk": ["type": "Trojan", "history": [["delay": 38]]],
          "jp": ["type": "Trojan", "history": [["delay": 62]]],
      ]
      if CommandLine.arguments.contains("--global") {
        proxies["GLOBAL"] = ["type": "Selector", "all": ["Proxy", "jp"], "now": "jp"]
      }
      if mihomo {
        proxies["GLOBAL"] = ["type": "Selector", "all": ["Hidden", "Proxy", "Auto"], "now": "Auto"]
        proxies["Hidden"] = ["type": "Selector", "all": ["jp"], "now": "jp", "hidden": true]
      }
      if CommandLine.arguments.contains("--single") { proxies.removeValue(forKey: "IPv6") }
      if CommandLine.arguments.contains("--other-group") {
        proxies.removeValue(forKey: "IPv6")
        proxies["Work"] = ["type": "Selector", "all": ["jp"], "now": "jp"]
      }
      response = ["proxies": proxies]
    case ("PATCH", "/configs") where !mihomo && ["Rule", "Direct"].contains(fields["mode"] ?? ""):
      Self.mode = fields["mode"]!
      response = [:]
    case ("PUT", "/proxies/Proxy") where fields["name"] == "jp":
      Self.choice = "jp"
      response = [:]
    case ("GET", "/proxies/jp/delay"), ("GET", "/proxies/hk/delay"): response = ["delay": 45]
    default:
      status = 400
      response = [:]
    }
    client?.urlProtocol(
      self,
      didReceive: HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: response))
    client?.urlProtocolDidFinishLoading(self)
  }
}

// URLProtocol cannot intercept URLSessionWebSocketTask. Use the actual socket on loopback.
@MainActor private func checkSend() async throws {
  let queue = DispatchQueue(label: "HopirisChecks.Taildrop")
  let options = NWProtocolWebSocket.Options()
  options.setClientRequestHandler(queue) { protocols, _ in
    precondition(protocols == ["grpc-websockets"])
    return .init(status: .accept, subprotocol: "grpc-websockets")
  }
  let parameters = NWParameters.tcp
  parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
  parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
  let listener = try NWListener(using: parameters)
  defer { listener.cancel() }

  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: dir) }
  let a = dir.appendingPathComponent("a"), b = dir.appendingPathComponent("b")
  try Data([0, 128, 255]).write(to: a)
  try Data([42]).write(to: b)
  let start = field(1, Array("ts".utf8)) + field(2, Array("peer".utf8))
    + field(3, field(1, [97]) + [16, 3]) + field(3, field(1, [98]) + [16, 1])
  func outbound(_ bytes: [UInt8]) -> Data { Data([0, 0, 0, 0, 0, UInt8(bytes.count)] + bytes) }
  let expected = [
    Data("Content-Type: application/grpc-web+proto\r\nAuthorization: Bearer fixture\r\n".utf8),
    outbound(field(1, start)), outbound(field(2, field(1, [0, 128, 255]))), outbound(field(3, [])),
    outbound(field(2, field(1, [42]))), outbound(field(3, [])), Data([1])
  ]
  listener.newConnectionHandler = { connection in
    @Sendable func read(_ i: Int) {
      connection.receiveMessage { data, _, _, error in
        precondition(error == nil && data == expected[i], "Wrong Taildrop frame \(i)")
        if i + 1 < expected.count { read(i + 1); return }
        func report(_ index: UInt8, _ bytes: UInt8, _ done: UInt8) -> Data {
          Data([0, 0, 0, 0, 8] + field(1, [8, index, 16, bytes, 24, done]))
        }
        // Fragment the header and coalesce the remaining updates with the trailers.
        var reply = report(0, 1, 0) + report(0, 2, 0) + report(0, 3, 1) + report(1, 1, 1)
        reply += Data([128, 0, 0, 0, 16]) + Data("grpc-status: 0\r\n".utf8)
        for part in [reply.prefix(3), reply.dropFirst(3)] {
          let binary = NWProtocolWebSocket.Metadata(opcode: .binary)
          connection.send(content: part, contentContext: .init(identifier: "progress", metadata: [binary]),
            isComplete: true, completion: .contentProcessed { precondition($0 == nil) })
        }
        connection.receiveMessage { _, _, _, _ in connection.cancel() }
      }
    }
    connection.start(queue: queue)
    read(0)
  }
  listener.start(queue: queue)
  for _ in 0..<150 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
  guard let port = listener.port, let address = ControllerAddress("http://127.0.0.1:\(port.rawValue)")
  else { throw Failure("Loopback listener did not start") }
  let api = TailnetAPI(address: address, tag: "ts", secret: "fixture")
  let config = URLSessionConfiguration.ephemeral
  config.timeoutIntervalForResource = 10
  let session = URLSession(configuration: config)
  defer { session.invalidateAndCancel() }
  var counts = [Int](), fractions = [Double]()
  try await api.send(session, files: [a, b].map(OutgoingFile.init), peer: "peer") {
    counts.append($0)
    fractions.append($1)
  }
  precondition(counts == [0, 1, 2] && fractions == [0.25, 0.75, 1])
  print("Verified WebSocket upload, throttling, both confirmations and fragmented gRPC frames")
}

@main struct Checks {
  static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
  }
  @MainActor static func waitForAction(_ monitor: Monitor) async throws {
    for _ in 0..<200 {
      if !monitor.busy && !monitor.testing { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    throw Failure("Fixture action timed out")
  }
  @MainActor static func main() async throws {
    if CommandLine.arguments.contains("--socket") { try await checkSend(); return }
    let domain = "HopirisChecks." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let keys = TestKeys()
    if CommandLine.arguments.contains("--layout") {
      _ = NSApplication.shared
      let session = URLSessionConfiguration.ephemeral
      session.protocolClasses = [ControllerFixture.self]
      let args = CommandLine.arguments
      let tailState = args.firstIndex(of: "--tail-state").map { args[$0 + 1] }
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let executable = directory.appendingPathComponent("tailscale")
      let calls = directory.appendingPathComponent("calls")
      let statusFile = directory.appendingPathComponent("status.json")
      let state = tailState ?? "Running"
      precondition(["missing", "Stopped", "NeedsLogin", "Running"].contains(state))
      if state != "missing" {
        let fixture = """
          #!/bin/sh
          echo "$1" >> "$(dirname "$0")/calls"
          if [ "$1" = ping ]; then
            echo 'pong from router (100.64.0.2) via \(args.contains("--derp") ? "DERP(hkg)" : "192.0.2.1:41641") in 4ms'
            exit 0
          fi
          if [ "$1" = debug ]; then
            [ "$2" = "--file=get" ] || exit 1
            cat "$(dirname "$0")/waiting.json"
            exit $?
          fi
          if [ "$1" = file ]; then
            echo "$*" >> "$(dirname "$0")/files"
            case "$2" in
              cp) [ "$4" = "100.64.0.2:" ] && [ ! -f "$(dirname "$0")/pause" -o "$3" = "$0" ] ;;
              get)
                [ "$3" = "--verbose" ] && [ "$4" = "--conflict=rename" ] || exit 1
                echo null > "$(dirname "$0")/waiting.json"
                if [ -f "$5/报告 as PDF.pdf" ]; then
                  echo 'warning: version mismatch' >&2
                  printf x > "$5/报告 as PDF (1).pdf"
                  echo "wrote 报告 as PDF.pdf as $5/报告 as PDF (1).pdf (1 bytes)"
                  if [ -f "$5/batch" ]; then
                    printf xx > "$5/notes.txt"
                    echo "wrote notes.txt as $5/notes.txt (2 bytes)"
                    echo 'moved 2/2 files'
                  else
                    echo 'moved 1/1 files'
                  fi
                else
                  echo 'moved 0/0 files'
                fi ;;
            esac
            exit $?
          fi
          cat "$(dirname "$0")/status.json"
          exit \(state == "Running" ? 0 : 1)
          """
        let status = #"""
          {"BackendState":"\#(state)","Self":{"HostName":"Studio Mac","OS":"macOS","TailscaleIPs":["100.64.0.1"],"DNSName":"studio.example.ts.net."},
           "Peer":{"remote":{"HostName":"router","OS":"linux","Online":true,"TaildropTarget":1,"TailscaleIPs":["100.64.0.2"],"DNSName":"router.example.ts.net.","PrimaryRoutes":["192.168.0.0/24"]},
                   "mobile":{"HostName":"iPhone","OS":"iOS","Online":true,"TaildropTarget":9,"TailscaleIPs":["100.64.0.3"],"DNSName":"iphone.example.ts.net."},
                   "phone":{"HostName":"sleeping-phone","Online":false,"TaildropTarget":1,"LastSeen":"2026-12-04T09:00:00Z"},
                   "laptop":{"HostName":"sleeping-laptop","Online":false,"LastSeen":"2026-12-03T09:00:00Z"}}}
          """#
        try status.write(to: statusFile, atomically: true, encoding: .utf8)
        try fixture.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
      }
      defaults.set(1, forKey: "port")
      if args.contains("--mihomo") { defaults.set(9091, forKey: "port") }
      keys.values["127.0.0.1"] = "local-test"
      let monitor = Monitor(defaults: defaults, keys: keys, configuration: session, locateTailscale: {
        FileManager.default.isExecutableFile(atPath: executable.path) ? executable : nil
      })
      monitor.syncPeerSampling()
      await monitor.loadRouting()
      var deletePrompts = 0, sendPrompts = 0
      let panel = Panel(monitor) { alert in
        if alert.buttons.first?.title == localized("Send") {
          precondition(alert.messageText.contains("router") && alert.informativeText.hasSuffix("tailscale\nstatus.json"))
          sendPrompts += 1
          return sendPrompts == 1 ? .alertSecondButtonReturn : .alertFirstButtonReturn
        }
        precondition(alert.informativeText.hasPrefix("remove.txt\n") && alert.buttons.first?.hasDestructiveAction == true)
        deletePrompts += 1
        return deletePrompts == 1 ? .alertSecondButtonReturn : .alertFirstButtonReturn
      }
      monitor.onChange = { panel.refresh($0) }
      _ = panel.view
      panel.refresh()
      precondition(
        panel.preferredContentSize.width == 404
          && (380...670).contains(panel.preferredContentSize.height))
      if let flag = CommandLine.arguments.firstIndex(of: "--expect-language") {
        let language = CommandLine.arguments[flag + 1]
        let expected = [
          "en": ("Settings", "Controller returned HTTP 401"),
          "zh-Hans": ("设置", "控制器返回 HTTP 401"),
          "zh-Hant": ("設定", "控制器傳回 HTTP 401"),
        ][language]!
        func hasSettings(_ view: NSView) -> Bool {
          (view as? NSButton)?.title == expected.0 || view.subviews.contains(where: hasSettings)
        }
        precondition(Bundle.main.preferredLocalizations.first == language)
        precondition(hasSettings(panel.view))
        precondition(localized("Controller returned HTTP %ld", 401) == expected.1)
        print("Verified", language, "panel and formatted errors")
      }
      func findButton(_ root: NSView, matching: (NSButton) -> Bool) -> NSButton? {
        guard !root.isHidden else { return nil }
        if let b = root as? NSButton, matching(b) { return b }
        for child in root.subviews { if let b = findButton(child, matching: matching) { return b } }
        return nil
      }
      if let tailState {
        func button(_ title: String) -> NSButton? { findButton(panel.view) { $0.title == title } }
        func labels(_ root: NSView) -> [String] {
          guard !root.isHidden else { return [] }
          return [(root as? NSTextField)?.stringValue].compactMap { $0 } + root.subviews.flatMap(labels)
        }
        var completed: Bool {
          if case .finished = monitor.transfer?.phase { return true }
          return false
        }
        func waitForTransfer() async throws {
          for _ in 0..<200 where monitor.transfer?.running == true { try await Task.sleep(nanoseconds: 10_000_000) }
          precondition(monitor.transfer?.running != true)
        }
        let installed = tailState != "missing"
        precondition(!FileManager.default.fileExists(atPath: calls.path))
        defaults.set(true, forKey: "mergePeers")
        monitor.setOpen(true)
        defer {
          defaults.set(false, forKey: "mergePeers")
          monitor.setOpen(false)
        }
        if installed {
          for _ in 0..<150 where monitor.peers.backend != state {
            try await Task.sleep(nanoseconds: 20_000_000)
          }
          precondition(monitor.peers.backend == state)
        }
        precondition(monitor.hasTailscale == installed && monitor.mergePeers == installed)
        precondition((button("Tailnet") != nil) == installed)
        let secondary = !args.contains("--single") && !args.contains("--global") && !args.contains("--direct")
        let window = NSWindow(contentRect: .init(origin: .zero, size: panel.preferredContentSize),
          styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = panel.view
        panel.view.layoutSubtreeIfNeeded()
        let global = args.contains("--global")
        let path = global ? "GLOBAL → jp" : "Proxy → Auto → hk"
        let hero = findButton(panel.view) {
          $0.toolTip == (args.contains("--direct") ? localized("Direct routing") : path)
        }!.superview!
        if global { precondition(monitor.testableNodes() == ["jp"], "Global must only test its selected leaf") }
        let cards = hero.superview as! NSStackView
        let count = (installed ? 1 : 0) + (secondary ? 1 : 0)
        let side = cards.arrangedSubviews.dropFirst().first as? NSStackView
        precondition((side?.arrangedSubviews.count ?? 0) == count)
        let width = hero.frame.width / (cards.bounds.width - (count == 0 ? 0 : cards.spacing))
        let share = count == 0 ? 1.0 : installed && !secondary ? 0.54 : 0.55
        precondition(abs(hero.frame.height - (count == 0 ? 86 : 100)) < 1)
        precondition(abs(width - share) < 0.01, "Wrong hero width: \(width)")
        if count == 0 && !args.contains("--direct") {
          precondition(labels(hero).contains(global ? "62 ms" : "38 ms") && labels(hero).contains(path))
        }
        if let side {
          precondition(abs(hero.frame.width + side.frame.width + cards.spacing - cards.bounds.width) < 1)
          precondition(abs(hero.frame.height - side.frame.height) < 1, "Unequal card heights: \(hero.frame) / \(side.frame)")
          if count == 2 { precondition(abs(side.arrangedSubviews[0].frame.height - side.arrangedSubviews[1].frame.height) < 1) }
        }
        if args.contains("--other-group") {
          precondition(labels(panel.view).contains("Work") && !labels(panel.view).contains("IPv6"))
        }
        if tailState == "Running" {
          precondition(labels(panel.view).contains(where: { $0.contains("router") }))
          if let peer = monitor.peerID { monitor.probe(peer) }
          for _ in 0..<100 where monitor.probingPeer != nil { try await Task.sleep(nanoseconds: 20_000_000) }
          let route = args.contains("--derp") ? "DERP · HKG" : localized("Direct")
          precondition(labels(side!).contains(route))
          let ipCopy = findButton(panel.view) { $0.toolTip == localized("Copy") + " 100.64.0.2" }
          precondition((ipCopy != nil) == !secondary)
          if let ipCopy {
            panel.view.layoutSubtreeIfNeeded()
            let center = ipCopy.convert(NSPoint(x: ipCopy.bounds.midX, y: ipCopy.bounds.midY), to: panel.view.superview)
            precondition(panel.view.hitTest(center) === ipCopy)
            precondition(labels(side!).contains("192.168.0.0/24"))
          }
        }
        if tailState == "Running" && secondary {
          button("Tailnet")!.performClick(nil)
          func peerButton(_ title: String) -> NSButton? {
            findButton(panel.view) { $0.accessibilityLabel() == title }
          }
          let size = panel.preferredContentSize
          guard let source = monitor.taildrop, case .tailscale = source else { preconditionFailure() }
          func checkAction(_ key: String) {
            panel.view.layoutSubtreeIfNeeded()
            let action = button(localized(key))!
            precondition(action.bounds.width >= action.intrinsicContentSize.width - 1)
          }
          checkAction("Receive Files…")
          checkAction("Send")
          precondition(peerButton(localized("Send to %@", "router")) != nil)
          precondition(peerButton(localized("Send to %@", "iPhone")) == nil && monitor.sendTarget("phone") == nil)
          precondition(labels(panel.view).contains(localized("%ld online", 2)))
          precondition(labels(panel.view).contains("router.example.ts.net") && labels(panel.view).contains("iphone.example.ts.net"))
          let route = args.contains("--derp") ? "DERP · HKG" : localized("Direct")
          precondition(button(route + " · 4 ms") != nil && button(localized("Probe")) != nil)
          precondition(button("SSH")?.toolTip == localized("Copy") + " ssh 100.64.0.2")
          precondition(button("100.64.0.2")?.toolTip == localized("Copy") + " 100.64.0.2")
          precondition(findButton(panel.view) { $0.toolTip == localized("Copy") + " studio.example.ts.net" } != nil)
          peerButton("iPhone")!.performClick(nil)
          precondition(monitor.peerID == "mobile" && labels(panel.view).contains("iphone.example.ts.net"))
          precondition(labels(panel.view).contains("router.example.ts.net") && panel.preferredContentSize == size)
          let onlineList = peerButton("router")!.superview!.superview as! NSStackView
          let offline = button(localized("Offline devices (%ld)", 2))!
          offline.performClick(nil)
          panel.view.layoutSubtreeIfNeeded()
          let offlineCard = peerButton("sleeping-phone")!.superview!
          let laptop = peerButton("sleeping-laptop")!.superview!
          let gap = max(laptop.frame.minY, offlineCard.frame.minY) - min(laptop.frame.maxY, offlineCard.frame.maxY)
          precondition(gap > 0 && abs(gap - onlineList.spacing) < 0.5, "Peer cards should have consistent spacing")
          offline.performClick(nil)
          precondition(offlineCard.superview == nil && peerButton("sleeping-phone") == nil, "Collapsed offline cards must be removed from the list")
          let symlink = directory.appendingPathComponent("linked.txt")
          try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: statusFile)
          let card = peerButton("router")!.superview as! PeerCard
          for invalid in [directory, symlink] {
            card.drop!([executable, invalid])
            precondition(sendPrompts == 0 && monitor.transfer == nil)
            let error = monitor.startTransfer(.send([executable, invalid], peer: "remote", name: "router"), via: source)
            precondition(error == localized("Choose regular files only") && monitor.transfer == nil)
            precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("files").path))
          }
          let pause = directory.appendingPathComponent("pause")
          try Data().write(to: pause)
          card.drop!([executable, statusFile])
          precondition(sendPrompts == 1 && monitor.transfer == nil)
          card.drop!([executable, statusFile])
          precondition(sendPrompts == 2 && monitor.transfer?.running == true)
          precondition(button(localized("Receive Files…"))?.isEnabled == false && monitor.transfer?.progress == nil)
          try await waitForTransfer()
          precondition(monitor.transfer?.error != nil && monitor.transfer?.completed == 1)
          try FileManager.default.removeItem(at: pause)
          button(localized("Retry"))!.performClick(nil)
          try await waitForTransfer()
          let sent = localized("Sent to %@", "router")
          precondition(completed && labels(panel.view).filter { $0 == sent }.count == 1)
          panel.view.layoutSubtreeIfNeeded()
          func checkLabel(_ view: NSView) {
            if let label = view as? NSTextField, label.stringValue == sent {
              precondition(label.bounds.width >= label.intrinsicContentSize.width - 1, "The destination must fit beside the completion time")
            }
            view.subviews.forEach(checkLabel)
          }
          checkLabel(panel.view)
          precondition(labels(peerButton("router")!.superview!).contains(sent))
          precondition(labels(panel.view).contains("· " + localized("%ld files", 2)) && monitor.transfer?.completed == 2)
          button(localized("Connections"))!.performClick(nil)
          precondition(labels(panel.view).contains(sent))
          button(localized("Settings"))!.performClick(nil)
          let back = findButton(panel.view) { $0.toolTip == localized("Back") }!
          let dismiss = findButton(panel.view) { $0.toolTip == localized("Dismiss") }!
          panel.view.layoutSubtreeIfNeeded()
          let header = back.convert(back.bounds, to: panel.view)
          let receipt = dismiss.convert(dismiss.bounds, to: panel.view)
          precondition(panel.view.isFlipped ? header.maxY < receipt.minY : header.minY > receipt.maxY)
          precondition(panel.goBack())
          print("Verified mixed directories and links rejected before sending, receipt below secondary header")
          let waiting = directory.appendingPathComponent("waiting.json")
          try #"[{"Name":"报告.pdf","Size":1},{"Name":"notes.txt","Size":2}]"#.write(to: waiting, atomically: true, encoding: .utf8)
          button("Tailnet")!.performClick(nil)
          for _ in 0..<100 where monitor.standaloneWaiting != 2 { try await Task.sleep(nanoseconds: 20_000_000) }
          let receive = localized("Receive Files…")
          precondition(button(receive + " · 2") != nil)
          monitor.startTransfer(.receiveAll(directory), via: source)
          try await waitForTransfer()
          let log = try String(contentsOf: directory.appendingPathComponent("files"), encoding: .utf8)
          precondition(log.split(separator: "\n").count == 4 && log.components(separatedBy: executable.path).count == 2)
          precondition(completed && labels(panel.view).contains(localized("Inbox is empty")))
          for _ in 0..<100 where monitor.standaloneWaiting != 0 { try await Task.sleep(nanoseconds: 20_000_000) }
          precondition(monitor.standaloneWaiting == 0 && button(receive) == nil && button(receive + " · 2") == nil)
          precondition(button(localized("Send")) != nil)
          try #"[{"Name":"报告 as PDF.pdf","Size":1}]"#.write(to: waiting, atomically: true, encoding: .utf8)
          for _ in 0..<600 where monitor.standaloneWaiting != 1 { try await Task.sleep(nanoseconds: 20_000_000) }
          precondition(button(receive + " · 1") != nil)
          print("Verified standalone pending count, empty inbox and rediscovery on arrival")
          precondition(!labels(panel.view).contains(sent))
          button(localized("Overview"))!.performClick(nil)
          precondition(monitor.transfer == nil && !labels(panel.view).contains(localized("Inbox is empty")))
          button("Tailnet")!.performClick(nil)
          precondition(button(localized("Finder")) == nil)
          let folder = directory.appendingPathComponent("收件 as received", isDirectory: true)
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
          let original = folder.appendingPathComponent("报告 as PDF.pdf")
          let copy = folder.appendingPathComponent("报告 as PDF (1).pdf")
          try Data().write(to: original)
          monitor.startTransfer(.receiveAll(folder), via: source)
          try await waitForTransfer()
          precondition(completed && monitor.transfer?.savedURLs == [copy])
          precondition(labels(panel.view).contains("· " + copy.lastPathComponent))
          for _ in 0..<100 where monitor.standaloneWaiting != 0 { try await Task.sleep(nanoseconds: 20_000_000) }
          precondition(monitor.standaloneWaiting == 0 && button(receive + " · 1") == nil)
          precondition(button(localized("Finder"))?.toolTip == copy.path)
          button(localized("Overview"))!.performClick(nil)
          precondition(button(localized("Finder"))?.toolTip == copy.path)
          try Data().write(to: folder.appendingPathComponent("batch"))
          try FileManager.default.removeItem(at: copy)
          button(localized("Finder"))!.performClick(nil)
          precondition(monitor.transfer == nil && button(localized("Finder")) == nil)
          monitor.startTransfer(.receiveAll(folder), via: source)
          try await waitForTransfer()
          let batch = [copy, folder.appendingPathComponent("notes.txt")]
          precondition(completed && monitor.transfer?.savedURLs == batch)
          precondition(button(localized("Finder"))?.toolTip == batch.map(\.path).joined(separator: "\n"))
          precondition(monitor.filesToReveal(batch) == batch && monitor.transfer == nil)
          precondition(button(localized("Finder")) == nil)
          print("Verified Finder selection for received files, including renamed copies and batches")
          try #"{"BackendState":"Running","Self":{"TailscaleIPs":["100.64.0.1"]},"Peer":{}}"#.write(to: statusFile, atomically: true, encoding: .utf8)
          for _ in 0..<100 where monitor.peerID != nil { try await Task.sleep(nanoseconds: 50_000_000) }
          precondition(monitor.peerID == nil && monitor.probes.isEmpty && labels(panel.view).contains(localized("No peers")), "Removing the last peer must clear its probe and update the card")
          precondition(onlineList.arrangedSubviews.isEmpty, "A hidden Tailnet must release surplus cards when peers disappear")
          // This off-page poll must preserve the result until the next inbox query.
          precondition(monitor.standaloneWaiting == 0)
          panel.showPeers()
          precondition(button(receive) == nil)
          button(localized("Overview"))!.performClick(nil)
        }
        if installed && tailState != "Running" {
          precondition(labels(panel.view).contains(localized("Disconnected")))
          precondition((try? String(contentsOf: calls, encoding: .utf8)) == "status\n")
        }
        if !installed { precondition(!FileManager.default.fileExists(atPath: calls.path)) }
        if secondary {
          func visibleSideCount() -> Int {
            (cards.arrangedSubviews.dropFirst().first as? NSStackView)?.arrangedSubviews.count ?? 0
          }
          if args.contains("--mihomo") {
            precondition(labels(panel.view).contains("Mihomo · " + localized("Rule")))
            precondition(button(localized("Global"))?.isEnabled == true)
          }
          for (key, expectedCount) in [("Direct", count - 1), ("Rule", count)] {
            let segment = button(localized(key))!
            precondition(segment.isEnabled)
            segment.performClick(nil)
            try await waitForAction(monitor)
            precondition(monitor.config?.mode?.lowercased() == key.lowercased() && visibleSideCount() == expectedCount)
          }
        }
        button(localized("Settings"))!.performClick(nil)
        let merge = localized("Include standalone Tailscale (estimate)")
        precondition((button(merge) != nil) == installed)
        precondition(labels(panel.view).contains(localized("Peer probe")) == installed)
        button(localized("Off"))!.performClick(nil)
        button(localized("Save"))!.performClick(nil)
        precondition(!monitor.hasTailscale && !monitor.mergePeers && button(merge) == nil)
        button("Tailscale")!.performClick(nil)
        button(localized("Save"))!.performClick(nil)
        precondition(monitor.hasTailscale == installed && (button(merge) != nil) == installed)
        precondition(panel.goBack())
        if installed {
          button("Tailnet")!.performClick(nil)
          try FileManager.default.removeItem(at: executable)
          monitor.refreshPanel()
          precondition(button("Tailnet") == nil && button(localized("All connections")) != nil)
        }
        if !installed && args.contains("--single") {
          button(localized("Settings"))!.performClick(nil)
          button("sing-box")!.performClick(nil)
          panel.view.layoutSubtreeIfNeeded()
          func editable(_ root: NSView) -> [NSTextField] {
            if let field = root as? NSTextField, field.isEditable, !field.isHiddenOrHasHiddenAncestor { return [field] }
            return root.subviews.flatMap(editable)
          }
          let inputs = editable(panel.view)
          let target = inputs.first { $0.accessibilityLabel() == "sing-box API" }!
          let password = inputs.compactMap { $0 as? NSSecureTextField }.last!
          let tag = inputs.first { $0.accessibilityLabel() == localized("Endpoint tag") }!
          func editAPI(_ text: String) {
            target.stringValue = text
            panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: target))
          }
          editAPI(monitor.controller.origin)
          button(localized("Save"))!.performClick(nil)
          precondition(monitor.tailnetAPI == nil)
          editAPI("127.0.0.1:9095")
          password.stringValue = "tail-test"
          editAPI("localhost:9191")
          precondition(password.stringValue.isEmpty)
          editAPI("127.0.0.1:9095")
          password.stringValue = "tail-test"
          button(localized("Save"))!.performClick(nil)
          for _ in 0..<100 where monitor.peerStatus == localized("Awaiting sample") {
            try await Task.sleep(nanoseconds: 20_000_000)
          }
          precondition(monitor.peerStatus == localized("Specify a Tailscale endpoint tag"), monitor.peerStatus)
          tag.stringValue = "ts"
          button(localized("Save"))!.performClick(nil)
          precondition(monitor.hasTailscale && !monitor.mergePeers && button(merge) == nil)
          precondition(monitor.key == "local-test" && keys.values["tailnet.http://127.0.0.1:9095"] == "tail-test")
          let restored = Monitor(defaults: defaults, keys: keys, configuration: session)
          precondition(restored.tailnetAPI == monitor.tailnetAPI)
          precondition(panel.goBack())
          button("Tailnet")!.performClick(nil)
          for _ in 0..<150 where monitor.probes["node"] == nil { try await Task.sleep(nanoseconds: 20_000_000) }
          precondition(monitor.peers.localIP == "100.64.0.1" && monitor.peerID == "node", monitor.peerStatus)
          precondition(monitor.peers.items["mobile"]?.Online == false)
          let result = monitor.probes["node"]?.result
          precondition(result?.latency == "4 ms" && result?.displayRoute == (args.contains("--derp") ? "DERP · HKG" : localized("Direct")))
          precondition(labels(panel.view).contains("router") && labels(panel.view).contains("box"))
          let api = monitor.taildrop!
          precondition(api.api?.tag == "ts" && monitor.peers.inbox?.unread == 1 && button(localized("Receive Files…")) == nil)
          let send = button(localized("Send"))!
          panel.view.layoutSubtreeIfNeeded()
          let center = send.convert(NSPoint(x: send.bounds.midX, y: send.bounds.midY), to: panel.view.superview)
          precondition(panel.view.hitTest(center) === send)
          button(localized("Offline devices (%ld)", 1))!.performClick(nil)
          precondition(findButton(panel.view) { $0.accessibilityLabel() == localized("Send to %@", "phone") } == nil)
          let inbox = findButton(panel.view) { $0.accessibilityLabel() == localized("Taildrop inbox") }!
          defaults.set(directory, forKey: "taildropSaveFolder")
          inbox.performClick(nil)
          // The first subscription ends without trailers and the first read acknowledgement fails.
          for _ in 0..<300 where ControllerFixture.readAttempts < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
          }
          precondition(ControllerFixture.readAttempts >= 2 && !labels(panel.view).contains("before.txt"))
          print("Verified inbox resubscription and read acknowledgement after a failure")
          precondition(labels(panel.view).contains("文件.txt") && labels(panel.view).contains(localized("Receiving") + " 40%"))
          precondition(button(localized("Save to Mac")) != nil && button(localized("Send")) == nil)
          precondition(button(localized("Save As")) != nil && button(localized("Save All")) != nil)
          // Cancel once, then fail the first confirmed request and retry.
          let remove = findButton(panel.view) { $0.accessibilityLabel() == localized("Delete") + " · remove.txt" }!
          remove.performClick(nil)
          precondition(deletePrompts == 1 && remove.isEnabled)
          remove.performClick(nil)
          precondition(!remove.isEnabled && button(localized("Save All"))?.isEnabled == false)
          precondition(button(localized("Save to Mac"))?.isEnabled == true)
          remove.performClick(nil)
          for _ in 0..<200 where !remove.isEnabled { try await Task.sleep(nanoseconds: 10_000_000) }
          precondition(remove.isEnabled && labels(panel.view).contains("remove.txt"))
          precondition(deletePrompts == 2)
          remove.performClick(nil)
          for _ in 0..<200 where labels(panel.view).contains("remove.txt") { try await Task.sleep(nanoseconds: 10_000_000) }
          precondition(!labels(panel.view).contains("remove.txt") && button(localized("Save All"))?.isEnabled == true)
          print("Verified delete confirmation, duplicate click protection, failure and retry")
          let dest = directory.appendingPathComponent("renamed.txt")
          let original = Data([42])
          try original.write(to: dest)
          let saved = localized("Saved to %@", directory.lastPathComponent)
          func save(_ name: String) {
            let file = InboxFile(name: name, size: 3, sender: "router", modified: 0, received: nil)
            monitor.startTransfer(.save([file], to: .file(dest)), via: api)
            precondition(monitor.transfer?.running == true)
          }
          for (name, message) in [("header", "Access Denied"), ("trailer", "Disk Full")] {
            save(name)
            try await waitForTransfer()
            precondition(monitor.transfer?.error == message && (try? Data(contentsOf: dest)) == original)
          }
          save("truncated")
          try await waitForTransfer()
          precondition(monitor.transfer?.error != nil && (try? Data(contentsOf: dest)) == original)
          precondition(button(localized("Retry")) != nil && !labels(panel.view).contains(saved))
          save("cancel")
          for _ in 0..<100 where monitor.transfer?.fraction == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
          precondition(monitor.transfer?.running == true)
          let cancel = findButton(panel.view) { $0.toolTip == localized("Cancel transfer") }!
          precondition(cancel.title == localized("Cancel"))
          cancel.performClick(nil)
          precondition(monitor.transfer == nil && (try? Data(contentsOf: dest)) == original)
          precondition(!labels(panel.view).contains(saved))
          save("文件.txt")
          try await waitForTransfer()
          panel.refresh()
          panel.view.layoutSubtreeIfNeeded()
          let saveAs = button(localized("Save As"))!
          precondition(completed && saveAs.isEnabled && saveAs.bounds.width >= saveAs.intrinsicContentSize.width - 1)
          let stored = localized("Saved")
          precondition(labels(panel.view).filter { $0 == stored }.count == 1 && !labels(panel.view).contains(saved))
          precondition(button(localized("Finder"))?.toolTip == dest.path)
          // A partial batch must skip the copy previously saved as renamed.txt, leave
          // in-progress arrivals alone, keep both colliding names and retry only failures.
          let existing = directory.appendingPathComponent("报告.pdf")
          let copy = directory.appendingPathComponent("报告 2.pdf")
          try original.write(to: existing)
          button(localized("Save All"))!.performClick(nil)
          try await waitForTransfer()
          precondition(monitor.transfer?.completed == 1 && monitor.transfer?.currentFile?.name == "批次.csv")
          precondition((try? Data(contentsOf: existing)) == original && (try? Data(contentsOf: copy)) == Data([0, 128, 255]))
          precondition(labels(panel.view).contains(localized("%ld unsaved", 1)))
          precondition(findButton(panel.view) { $0.toolTip == copy.path } != nil)
          button(localized("Retry"))!.performClick(nil)
          try await waitForTransfer()
          precondition(completed && monitor.transfer?.completed == 1)
          precondition(button(localized("Save to Mac")) == nil && button(localized("Save All")) == nil)
          precondition(labels(panel.view).filter { $0 == stored }.count == 3 && monitor.savedFiles.count == 3)
          precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("文件.txt").path))
          precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("报告 3.pdf").path))
          precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("partial").path))
          try FileManager.default.removeItem(at: dest)
          findButton(panel.view) { $0.toolTip == dest.path }!.performClick(nil)
          precondition(monitor.savedFiles.count == 2 && monitor.unsavedFiles.map(\.name) == ["文件.txt"])
          precondition(button(localized("Save to Mac"))?.isEnabled == true)
          print("Verified Save All, missing copies, collision handling, Finder paths, partial failure and isolated retry")
          button(localized("Connections"))!.performClick(nil)
          precondition(monitor.transfer == nil && !labels(panel.view).contains(saved))
          precondition(button(localized("Finder")) == nil)
          try original.write(to: dest)
          save("文件.txt")
          monitor.onChange = { [weak monitor] in if monitor?.open == true { panel.refresh($0) } }
          monitor.setOpen(false)
          panel.resetNavigation()
          try await waitForTransfer()
          precondition(completed && (try? Data(contentsOf: dest)) == Data([0, 128, 255]))
          precondition(monitor.peers.items.isEmpty && !monitor.mergePeers && monitor.probingPeer == nil)
          monitor.setOpen(true)
          panel.prepareToShow(availableHeight: 800)
          precondition(labels(panel.view).filter { $0 == saved }.count == 1)
          monitor.setOpen(false)
          panel.resetNavigation()
          monitor.setOpen(true)
          panel.prepareToShow(availableHeight: 800)
          precondition(labels(panel.view).filter { $0 == saved }.count == 1)
          findButton(panel.view) { $0.toolTip == localized("Dismiss") }!.performClick(nil)
          precondition(!labels(panel.view).contains(saved))
          for _ in 0..<100 where monitor.taildrop == nil { try await Task.sleep(nanoseconds: 10_000_000) }
          save("truncated")
          monitor.setOpen(false)
          panel.resetNavigation()
          try await waitForTransfer()
          precondition(monitor.transfer?.error != nil && monitor.taildrop == nil)
          monitor.setOpen(true)
          panel.prepareToShow(availableHeight: 800)
          precondition(button(localized("Retry"))?.isEnabled == false)
          for _ in 0..<100 where monitor.taildrop == nil { try await Task.sleep(nanoseconds: 10_000_000) }
          precondition(button(localized("Retry"))?.isEnabled == true)
          monitor.dismissTransfer()
          print("Verified retry stays disabled until the active endpoint returns")
          let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
          precondition(!names.contains { $0.hasPrefix(".hopiris-") })
          print("Verified Taildrop failure, cancellation, one result after navigation, reopening and dismissal")
          precondition(!FileManager.default.fileExists(atPath: calls.path))
          print("Verified built-in Tailnet, tag selection, isolated credentials and", result!.displayRoute)
        }
        print("Verified", tailState, monitor.config?.mode ?? "", "with", count, "side cards")
        return
      }
      func openProxy() {
        let row = findButton(panel.view) { $0.toolTip == "Proxy → Auto → hk" }
        precondition(row != nil)
        row?.performClick(nil)
        precondition(
          findButton(panel.view) { $0.toolTip == localized("Test nodes in this group") } != nil)
        precondition(findButton(panel.view) { $0.title == localized("Nodes") } != nil)
      }
      func allViews(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(allViews) }
      let window = NSWindow(contentRect: .init(origin: .zero, size: panel.preferredContentSize),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.contentView = panel.view
      let testHost = "matrix-client.matrix.org"
      let testPath = "/Applications/Emacs.app/Contents/MacOS/libexec/emacs/aarch64-apple-darwin/Emacs"
      let flow = Connection(id: "matrix", metadata: .init(host: testHost, destinationIP: nil, destinationPort: "443", network: "tcp", processPath: testPath),
        chains: ["🇭🇰 香港 05", "Auto", "Proxy"], download: 100, upload: 20, rule: "DomainSuffix(matrix.org)", start: nil)
      monitor.receiveConnections(Snapshot(connections: [flow]))
      let windowSize = panel.preferredContentSize
      for title in [localized("Connections"), "Tailnet", localized("Nodes"), localized("Overview")] {
        let tab = findButton(panel.view) { $0.title == title }
        precondition(tab != nil)
        tab?.performClick(nil)
        precondition(panel.preferredContentSize == windowSize, "Switching tabs resized the popover")
        if title == localized("Connections") {
          precondition(findButton(panel.view) { $0.toolTip == localized("Pause list") } != nil)
          panel.view.layoutSubtreeIfNeeded()
          let filter = findButton(panel.view) { $0.toolTip == localized("Filter by app") }!
          let cell = filter.cell!
          precondition(cell.imageRect(forBounds: filter.bounds).maxX <= cell.titleRect(forBounds: filter.bounds).minX)
          let table = allViews(panel.view).compactMap { $0 as? NSTableView }.first { $0.identifier?.rawValue == "connections" }!
          table.tableColumns[0].width = 100
          let connection = findButton(panel.view) { $0.toolTip?.contains(testHost) == true }!
          connection.performClick(nil)
          panel.view.layoutSubtreeIfNeeded()
          let detail = table.rowView(atRow: 1, makeIfNecessary: true)!
          detail.layoutSubtreeIfNeeded()
          let fields = allViews(detail).compactMap { $0 as? NSTextField }
          let address = fields.first { $0.stringValue == testHost + ":443" }!
          let client = fields.first { $0.stringValue == testPath }!
          let key = fields.first { $0.stringValue == localized("Destination") }!
          let card = address.superview!.superview!.superview!
          let valueRect = address.convert(address.bounds, to: detail)
          print("Expanded connection: row", detail.bounds, "card", card.bounds, "value", valueRect)
          precondition(abs(card.bounds.width - table.bounds.width) <= 2, "Connection detail must span its table row")
          precondition(key.frame.width >= ceil(key.intrinsicContentSize.width) - 1)
          precondition(valueRect.width > table.bounds.width / 2 && valueRect.maxX <= table.bounds.width)
          precondition(address.frame.height < 24 && detail.bounds.height < 250, "A one-line address must not inflate the expanded row")
          precondition(client.frame.width == address.frame.width && client.isSelectable)
          precondition(client.frame.height > address.frame.height, "Long process paths must wrap")
          for field in fields {
            let rect = field.convert(field.bounds, to: detail)
            precondition(rect.minY >= 0 && rect.maxY <= detail.bounds.height + 1)
          }
          connection.performClick(nil)
          panel.view.layoutSubtreeIfNeeded()
          precondition(table.numberOfRows == 1)

          // Keep ties deterministic, and search beyond the visible prefix while paused.
          defaults.set(false, forKey: "hoverFreeze")
          defaults.set(false, forKey: "keepClosed")
          let burst = (0...125).reversed().map { i in
            let id = String(format: "test-%03d", i)
            return Connection(id: id, metadata: .init(host: id, destinationIP: nil, destinationPort: "443", network: "tcp"),
              chains: flow.chains, download: 1, upload: 2, rule: nil, start: "2026-01-01T00:00:00Z")
          }
          monitor.receiveConnections(.init(connections: burst))
          panel.view.layoutSubtreeIfNeeded()
          precondition(table.numberOfRows == 120)
          let first = table.rowView(atRow: 0, makeIfNecessary: true)!
          precondition(findButton(first) { $0.toolTip?.contains("test-000") == true } != nil)
          let pause = findButton(panel.view) { $0.toolTip == localized("Pause list") }!
          pause.performClick(nil)
          let peak = monitor.flows.rows.capacity
          monitor.receiveConnections(.init(connections: [flow]))
          precondition(monitor.flows.rows.capacity < peak)
          let search = allViews(panel.view).compactMap { $0 as? NSSearchField }.first!
          search.stringValue = "test-125"
          panel.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: search))
          precondition(table.numberOfRows == 1 && monitor.flows.rows.count == 1)
          search.stringValue = ""
          panel.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: search))
          pause.performClick(nil)
          precondition(table.numberOfRows == 1)
          pause.performClick(nil)
          precondition(table.numberOfRows == 1, "Pausing must not resurrect closed connections")
          pause.performClick(nil)
          defaults.removeObject(forKey: "keepClosed")
          defaults.removeObject(forKey: "hoverFreeze")
        }
      }
      let scrollViews = allViews(panel.view).compactMap { $0 as? NSScrollView }
      precondition(!scrollViews.isEmpty && scrollViews.allSatisfy { !$0.hasVerticalScroller && !$0.hasHorizontalScroller })
      findButton(panel.view) { $0.title == localized("Settings") }?.performClick(nil)
      precondition(panel.preferredContentSize == windowSize)
      if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
        let title = localized("Hopiris %@ · Build %@", version, build)
        precondition(allViews(panel.view).contains { ($0 as? NSTextField)?.stringValue == title && !$0.isHiddenOrHasHiddenAncestor })
      }
      let scroll = scrollViews[0]
      panel.view.layoutSubtreeIfNeeded()
      let save = findButton(panel.view) { $0.title == localized("Save") }!
      precondition(save.keyEquivalent == "s")
      let fields = allViews(panel.view).compactMap { $0 as? NSTextField }
      let address = fields.first { $0.isEditable && $0.stringValue == monitor.controller.origin }!
      let secret = fields.compactMap { $0 as? NSSecureTextField }.first!
      func edit(_ value: String) {
        address.stringValue = value
        address.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: address))
      }
      edit("arch.local:9090")
      precondition(secret.stringValue.isEmpty && monitor.controller.isLocal)
      secret.stringValue = "arch-test"
      edit("iphone.local:9090")
      precondition(secret.stringValue.isEmpty)
      edit(monitor.controller.origin)
      precondition(secret.stringValue == "local-test")
      edit("http://bad:0")
      save.performClick(nil)
      precondition(monitor.controller.isLocal && monitor.key == "local-test")
      panel.view.layoutSubtreeIfNeeded()
      precondition(scroll.contentView.documentRect.height > scroll.contentView.bounds.height)
      let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -80, wheel2: 0, wheel3: 0)!
      scroll.scrollWheel(with: NSEvent(cgEvent: wheel)!)
      try await Task.sleep(nanoseconds: 150_000_000)
      precondition(scroll.contentView.bounds.minY > 0, "Hidden-scroller settings must still scroll")
      precondition(panel.goBack())
      let initialSize = panel.preferredContentSize
      openProxy()
      let search = allViews(panel.view).compactMap { $0 as? NSSearchField }.first!
      precondition(window.makeFirstResponder(search))
      search.stringValue = "a node that does not exist"
      panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
      precondition(scroll.contentView.bounds.minY == 0)
      precondition(panel.handleEscape() && search.stringValue.isEmpty)
      precondition(findButton(panel.view) { $0.toolTip == localized("Test nodes in this group") } != nil)
      precondition(panel.preferredContentSize == initialSize)
      precondition(panel.goBack() && !panel.goBack())
      openProxy()
      panel.view.layoutSubtreeIfNeeded()
      let child = findButton(panel.view) { $0.toolTip?.hasPrefix("jp ·") == true }
      precondition(child != nil)
      child?.performClick(nil)
      try await waitForAction(monitor)
      precondition(monitor.proxies["Proxy"]?.now == "jp" && !panel.goBack())
      precondition(findButton(panel.view) { $0.title == localized("Copy proxy env") } != nil)
      // Exercise the same size propagation used by the menu-bar popover.
      window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
      window.orderBack(nil)
      let popover = NSPopover()
      popover.animates = false
      popover.contentViewController = panel
      let anchor = window.contentView!
      popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
      defer { popover.close(); window.orderOut(nil) }
      let overviewSize = panel.preferredContentSize
      let samples = (0..<8).map { index in
        Connection(id: "client-\(index)", metadata: flow.metadata, chains: flow.chains,
          download: 120, upload: 20, rule: flow.rule, start: nil)
      }
      monitor.receiveConnections(Snapshot(connections: samples))
      panel.refresh(.traffic)
      panel.view.layoutSubtreeIfNeeded()
      let recentTable = allViews(scroll).compactMap { $0 as? NSTableView }.first { $0.identifier?.rawValue == "connections" }!
      precondition(panel.view.window?.makeFirstResponder(recentTable) == true)
      precondition(recentTable.focusRingType == .none, "Focusing the connection list must not outline the entire table")
      let allConnections = findButton(panel.view) { $0.title == localized("All connections") }!
      let buttonRect = allConnections.convert(allConnections.bounds, to: scroll.contentView)
      print("Overview", panel.preferredContentSize, "viewport", scroll.contentView.bounds, "All connections", buttonRect)
      precondition(popover.isShown && panel.view.bounds.size == overviewSize)
      precondition(scroll.contentView.bounds.contains(buttonRect), "All connections is clipped at the bottom of Overview")
      precondition(panel.preferredContentSize == overviewSize, "Live connection rows resized the window")
      panel.prepareToShow(availableHeight: 420)
      panel.view.layoutSubtreeIfNeeded()
      precondition(panel.view.bounds.height == 420 && scroll.contentSize.height < scroll.contentView.documentRect.height)
      let toBottom = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -900, wheel2: 0, wheel3: 0)!
      scroll.scrollWheel(with: NSEvent(cgEvent: toBottom)!)
      precondition(scroll.contentView.bounds.contains(buttonRect), "The last button must be reachable on short screens")
      panel.prepareToShow(availableHeight: 800)
      panel.view.layoutSubtreeIfNeeded()
      precondition(panel.view.bounds.size == overviewSize && scroll.contentView.bounds.contains(buttonRect))
      findButton(panel.view) { $0.toolTip == localized("Pause list") }!.performClick(nil)
      panel.resetNavigation()
      panel.refresh()
      precondition(findButton(panel.view) { $0.toolTip == localized("Pause list") } != nil, "A reopened overview must show live connections")
      let local = monitor.controller
      findButton(panel.view) { $0.title == localized("Settings") }!.performClick(nil)
      let inputs = allViews(panel.view).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
      let endpoint = inputs.first { $0.accessibilityLabel() == localized("Controller address") }!
      endpoint.stringValue = "[::ffff:127.0.0.1]:1"
      endpoint.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: endpoint))
      let password = inputs.compactMap { $0 as? NSSecureTextField }.first!
      precondition(password.stringValue.isEmpty)
      password.stringValue = "arch-test"
      findButton(panel.view) { $0.title == localized("Save") }!.performClick(nil)
      precondition(!monitor.controller.isLocal && monitor.key == "arch-test" && !monitor.hasTailscale)
      let restored = Monitor(defaults: defaults, keys: keys, configuration: session)
      precondition(restored.controller == monitor.controller && restored.key == monitor.key)
      try monitor.save(local, secret: "")
      precondition(monitor.controller.isLocal && monitor.key == "local-test")
      print("Verified single-address settings, persistence and isolated secrets")
      print(
        "Verified hidden scrollbars, wheel scrolling, four tabs, back navigation and node selection at",
        panel.preferredContentSize)
      return
    }
    let meta = try decode(Connection.Metadata.self, #"{"processPath":"/Applications/Example.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"}"#)
    precondition(meta.clientName(mergeBundle: true) == "Example" && meta.clientName(mergeBundle: false) == "Helper")
    precondition(meta.appBundlePath == "/Applications/Example.app")
    let tool = try decode(Connection.Metadata.self, #"{"process":"/opt/local/bin/curl"}"#)
    precondition(tool.clientName(mergeBundle: true) == "curl" && tool.appBundlePath == nil)
    func identity(_ host: String, process: String? = nil) -> (String, String, String) {
      let metadata = Connection.Metadata(host: host, destinationIP: nil, destinationPort: "443", network: "tcp", process: process)
      return Connection(id: "1", metadata: metadata, chains: [], download: 0, upload: 0, rule: nil, start: nil)
        .rowIdentity(mergeApps: true)
    }
    let cloudKit = "API.apple-cloudkit.com."
    precondition(identity(cloudKit) == ("CloudKit", cloudKit, "icloud"))
    precondition(identity(cloudKit, process: "curl") == ("curl", cloudKit, "terminal"))
    for other in ["notapple-cloudkit.com", "apple-cloudkit.com.example.org"] {
      precondition(identity(other) == (other, "TCP · 443", "globe"))
    }
    let session = URLSessionConfiguration.ephemeral
    session.protocolClasses = [ControllerFixture.self]
    let remote = ControllerAddress("https://ARCH.example.net/")!
    precondition(remote.origin == "https://arch.example.net:443" && !remote.isLocal)
    precondition(ControllerAddress("localhost:9090")!.isLocal && ControllerAddress("[::1]:9090")!.isLocal)
    precondition(ControllerAddress("[fd00::2]:9090")!.origin == "http://[fd00::2]:9090")
    precondition(!ControllerAddress("100.64.0.2:9090")!.isLocal)
    precondition(ControllerAddress("https://arch.example.net:9090") != remote)
    precondition(ControllerAddress("192.168.1.2:9090")!.origin == "http://192.168.1.2:9090")
    precondition(controllerError(URLError(.timedOut)) == localized("Timeout"))
    precondition(controllerError(URLError(.cannotFindHost)) == localized("Host name not found. Check DNS or try the device IP."))
    precondition(controllerError(URLError(.cannotConnectToHost)) == localized("Can’t reach the Clash API. Check its listening address and port."))
    precondition(controllerError(URLError(.appTransportSecurityRequiresSecureConnection)) == localized("macOS blocked HTTP for this address. Use HTTPS."))
    let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
    let ats = NSDictionary(contentsOf: plist)?["NSAppTransportSecurity"] as? [String: Any]
    let exceptions = ats?["NSExceptionDomains"] as? [String: [String: Any]]
    precondition(ats?["NSAllowsArbitraryLoads"] as? Bool != true)
    precondition(exceptions?["100.64.0.0/10"]?["NSExceptionAllowsInsecureHTTPLoads"] as? Bool == true)
    for invalid in ["", "0.0.0.0:9090", "http://", "file:///etc", "http://name:key@host", "https://host:",
                    "host:0", "host:65536", "host:9090/api", "host:9090?token=abc", "host:90#test", "bad host:90"] {
      precondition(ControllerAddress(invalid) == nil, invalid)
    }
    defaults.set(9092, forKey: "port")
    keys.values = ["127.0.0.1": "local-test"]
    let legacy = Monitor(defaults: defaults, keys: keys, configuration: session)
    precondition(legacy.controller.origin == "http://127.0.0.1:9092" && legacy.key == "local-test")
    defaults.removeObject(forKey: "controllerAddress")
    let id = UUID().uuidString
    let previous = [
      ["id": UUID().uuidString, "endpoint": legacy.controller.origin, "legacyAccount": "127.0.0.1", "proxy": "http://127.0.0.1:7890"],
      ["id": id, "endpoint": remote.origin],
    ]
    defaults.set(try JSONSerialization.data(withJSONObject: previous), forKey: "profiles")
    defaults.set(id, forKey: "activeProfile")
    keys.values[id] = "arch-test"
    let fixture = Monitor(defaults: defaults, keys: keys, configuration: session, locateTailscale: {
      preconditionFailure("Remote monitoring must not probe the Mac's Tailscale client")
    })
    fixture.syncPeerSampling()
    precondition(!fixture.hasTailscale && !fixture.mergePeers && fixture.terminalProxy == nil)
    let traffic = try fixture.request(["traffic"])
    let logs = try fixture.request(["logs"], ws: true, query: [.init(name: "level", value: "warn")])
    precondition(traffic.url?.absoluteString == "https://arch.example.net:443/traffic")
    precondition(logs.url?.absoluteString == "wss://arch.example.net:443/logs?level=warn")
    precondition(logs.value(forHTTPHeaderField: "Authorization") == "Bearer arch-test")
    precondition(fixture.controller == remote && defaults.integer(forKey: "httpProxyPort") == 7890)
    precondition(legacy.controller.account(in: defaults) == "127.0.0.1")
    defaults.removeObject(forKey: "profiles")
    defaults.removeObject(forKey: "activeProfile")
    let upgraded = Monitor(defaults: defaults, keys: keys, configuration: session)
    precondition(upgraded.controller == remote && upgraded.key == "arch-test")
    defaults.set("http://iphone.local:9090", forKey: "controllerAddress")
    let mobile = Monitor(defaults: defaults, keys: keys, configuration: session)
    let source = try decode(Connection.self, #"{"id":"ip","metadata":{"host":"example.net","sourceIP":"192.168.1.40"},"download":1,"upload":0}"#)
    precondition(source.rowIdentity(mergeApps: true, remote: true).title == "192.168.1.40")
    precondition(source.rowIdentity(mergeApps: true).title == "example.net")
    precondition(mobile.key == "" && mobile.controller != remote)
    let connections = try mobile.request(["connections"], ws: true)
    precondition(connections.url?.absoluteString == "ws://iphone.local:9090/connections")
    precondition(connections.value(forHTTPHeaderField: "Authorization") == nil)
    await fixture.loadRouting()
    precondition(fixture.config?.mode == "Rule" && fixture.primaryOutbounds == ["Proxy", "IPv6"])
    var updates = 0
    fixture.onChange = { _ in updates += 1 }
    await fixture.loadRouting()
    precondition(updates == 0, "An unchanged controller snapshot must not rebuild the node list")
    fixture.selectMode("Global")
    precondition(!fixture.busy)
    fixture.selectMode("Direct")
    try await waitForAction(fixture)
    precondition(fixture.config?.mode == "Direct" && fixture.actionStatus.isEmpty)
    precondition(fixture.testableNodes().isEmpty, "Direct must not test the hidden proxy outbounds")
    var confirmed = false
    fixture.selectNode(group: "Proxy", node: "jp") { confirmed = true }
    try await waitForAction(fixture)
    precondition(confirmed && fixture.proxies["Proxy"]?.now == "jp")
    fixture.testExits(group: "Proxy")
    precondition(!fixture.busy && fixture.testing)
    fixture.selectNode(group: "Proxy", node: "jp")
    precondition(fixture.busy && !fixture.testing)
    try await waitForAction(fixture)
    fixture.testExits(group: "Proxy")
    try await waitForAction(fixture)
    precondition(fixture.actionStatus == localized("Latencies updated"))
    defaults.set("http://127.0.0.1:9091", forKey: "controllerAddress")
    let mihomo = Monitor(defaults: defaults, keys: keys, configuration: session, locateTailscale: { nil })
    await mihomo.loadRouting()
    precondition(mihomo.coreName == "Mihomo" && mihomo.config?.modes == ["rule", "global", "direct"])
    precondition(!mihomo.outboundGroups.contains("Hidden"))
    for (mode, groups) in [("rule", ["Proxy", "IPv6"]), ("global", ["GLOBAL"]), ("direct", [])] {
      mihomo.selectMode(mode)
      try await waitForAction(mihomo)
      precondition(mihomo.config?.mode == mode && mihomo.actionStatus.isEmpty)
      precondition(mihomo.primaryOutbounds == groups)
    }
    let routed = try decode(Connection.self, #"{"id":"r","metadata":{"destinationPort":"443"},"download":0,"upload":0,"rule":"DomainSuffix","rulePayload":"example.net"}"#)
    precondition(routed.matchedRule == "DomainSuffix · example.net")
    precondition(CoreEvent(LogFrame(type: "warning", payload: "dial timeout"))?.severity == localized("Warning"))
    let address = URL(string: "http://127.0.0.1:9090/traffic")!
    let unauthorized = HTTPURLResponse(
      url: address, statusCode: 401, httpVersion: nil, headerFields: nil)!
    for (controller, expected) in [
      (mobile, "API secret required (HTTP 401)"), (fixture, "API secret rejected (HTTP 401)"),
    ] {
      do {
        try controller.checkControllerResponse(unauthorized)
        preconditionFailure("An unauthorized response must not be counted as traffic.")
      } catch let failure as Failure {
        precondition(failure.message == localized(expected))
      }
    }
    try mobile.checkControllerResponse(
      HTTPURLResponse(url: address, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    var avg = WindowRate()
    _ = avg.push(.init(down: 15, up: 0), end: 1, seconds: 1)
    _ = avg.push(.init(down: 0, up: 9), end: 2, seconds: 1)
    let mean = avg.push(.init(down: 6, up: 0), end: 4, seconds: 2)
    precondition(mean == Rate(down: 4, up: 3))
    precondition(
      Totals(download: 2, upload: 5).since(Totals(download: 99, upload: 100), seconds: 1) == Rate())
    let fixtures =
      #"{"connections":[{"id":"a","metadata":{"destinationIP":"192.168.1.20","destinationPort":"445"},"chains":["lan"],"upload":20,"download":100},{"id":"b","metadata":{"host":"example.net","destinationPort":"443"},"chains":["hk","select"],"upload":4,"download":11}]}"#
    let second = fixtures.replacingOccurrences(of: "\"download\":100", with: "\"download\":180")
    let out = try decode(
      Outbounds.self,
      #"{"proxies":{"hk":{"type":"Hysteria2"},"select":{"type":"Selector","all":["hk"],"now":"hk"},"lan":{"type":"Direct"}}}"#
    )
    let groups = try decode(
      Outbounds.self,
      #"{"proxies":{"GLOBAL":{"type":"Fallback","all":["main"],"now":"main"},"main":{"type":"Selector","all":["auto"],"now":"auto"},"auto":{"type":"URLTest","all":["jp"],"now":"jp"},"jp":{"type":"Trojan"},"loop":{"type":"Selector","all":["loop"],"now":"loop"}}}"#
    )
    precondition(selectedPath(from: "GLOBAL", in: groups.proxies) == ["main", "auto", "jp"])
    precondition(selectedPath(from: "loop", in: groups.proxies).isEmpty)
    precondition(selectedPath(from: "GLOBAL", in: out.proxies).isEmpty)
    precondition(ControllerConfig(mode: "rULE").displayMode == localized("Rule"))
    precondition(ControllerConfig(mode: "Work").displayMode == "Work")
    precondition(ControllerConfig(mode: "").displayMode == nil)
    let config = try decode(
      ControllerConfig.self, #"{"mode":"Rule","mode-list":["Rule","Direct"],"mixed-port":0}"#)
    precondition(config.modes == ["Rule", "Direct"] && !config.isMihomo)
    precondition(ControllerConfig(mode: "rule").modes == nil)
    let limited = try decode(ControllerConfig.self,
      #"{"mode":"rule","mode-list":[],"unified-delay":true,"find-process-mode":"off"}"#)
    precondition(limited.modes == [] && !limited.isMihomo)
    precondition(TerminalProxy.discover(override: 0, config: config, system: [:]) == nil)
    precondition(TerminalProxy.discover(override: 8011, config: config, system: [:])?.port == 8011)
    precondition(
      TerminalProxy.discover(
        override: 0, config: config,
        system: ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 1080])?.command
        == "export all_proxy=socks5h://127.0.0.1:1080")
    precondition(CoreEvent(LogFrame(type: "info", payload: "EOF")) == nil)
    let warning = CoreEvent(LogFrame(type: "warn", payload: "TLS handshake timeout"))
    precondition(warning?.level == "warn" && warning?.text == "TLS handshake timeout")
    precondition(CoreEvent(LogFrame(type: "error", payload: "EOF"))?.text == "EOF")
    let timedOut = CoreEvent(
      LogFrame(
        type: "error",
        payload:
          "[7 5s] connection: open connection to [2001:db8::1]:443 using outbound/direct[DIRECT]: dial: i/o timeout"
      ))
    precondition(
      timedOut?.destination == "[2001:db8::1]:443" && timedOut?.outbound == "DIRECT"
        && timedOut?.summary == localized("Timeout"))
    let relay = ProbeResult(line: "pong from peer via DERP(hkg) in 42ms", at: Date())
    let direct = ProbeResult(line: "pong from peer via [2001:db8::1]:41641 in 9ms", at: Date())
    precondition(
      relay?.displayRoute == "DERP · HKG" && direct?.displayRoute == localized("Direct")
        && direct?.latency == "9 ms")
    let dns = CoreEvent(
      LogFrame(
        type: "error",
        payload:
          "[7 5s] dns: exchange failed for example.net. IN A: mDNSResponder query timeout for example.net."
      ))
    precondition(dns?.destination == "example.net." && dns?.summary == localized("Timeout"))
    let measured = try decode(Outbound.self, #"{"type":"Trojan","history":[{"delay":131}]}"#)
    precondition(measured.delay == 131)
    precondition(isIPAddress("192.168.1.20") && isIPAddress("fe80::1%en0") && !isIPAddress("not-an-ip"))
    let quick = quickNodes(["Auto", "hk-01", "香港 02", "JP-Tokyo", "🇸🇬 Singapore", "🏳️‍🌈 台湾 01"], selected: "香港 02")
    precondition(quick == ["Auto", "香港 02", "JP-Tokyo", "🇸🇬 Singapore", "🏳️‍🌈 台湾 01"])
    precondition(quickNodes(["🏳️‍🌈 台湾 01", "🇹🇼 台湾 02"], selected: "🇹🇼 台湾 02") == ["🇹🇼 台湾 02"])
    var flows = Flows()
    for (index, data) in [fixtures, second].enumerated() {
      flows.ingest(
        try decode(Snapshot.self, data).connections!, at: Double(index))
    }
    precondition(flows.rows["a"]?.rate.down == 80 && flows.rows["a"]?.isProxy(in: out.proxies) == false)
    precondition(flows.rows["b"]?.isProxy(in: out.proxies) == true)
    flows.ingest([], at: 2)
    precondition(flows.rows["a"]?.rate == Rate())
    precondition(flows.rows["b"]?.isProxy(in: [:]) == false && flows.rows["b"]?.isProxy(in: out.proxies) == true)
    flows.ingest([], at: 46)
    precondition(flows.rows.isEmpty)
    let inputs = try decode(Snapshot.self, fixtures).connections!
    flows.ingest(inputs, at: 47)
    flows.ingest([inputs[0]], at: 48)
    flows.removeClosed()
    precondition(flows.rows.count == 1 && flows.isActive("a"))
    flows.ingest([], at: 49, keepClosed: false)
    precondition(flows.rows.isEmpty)
    flows.ingest(inputs, at: 50, keepClosed: false)
    precondition(flows.rows["a"]?.rate == Rate())
    flows.ingest([try decode(Snapshot.self, second).connections![0]], at: 51, keepClosed: false)
    precondition(flows.rows.count == 1 && flows.rows["a"]?.rate.down == 80)
    var peers = Peers()
    let sample =
      #"{"BackendState":"Running","Peer":{"peer1":{"HostName":"router","RxBytes":100,"TxBytes":30}}}"#
    peers.ingest(try decode(TailStatus.self, sample), at: 0)
    precondition(peers.total == nil)
    let beforeTraffic = peers
    peers.ingest(
      try decode(TailStatus.self, sample.replacingOccurrences(of: "100", with: "1000")), at: 3)
    precondition(peers.total == Rate(down: 300, up: 0) && peers.sameDevices(as: beforeTraffic))
    peers.ingest(try decode(TailStatus.self, #"{"BackendState":"Stopped"}"#), at: 6)
    precondition(peers.total == nil)
    let identities = """
      {"BackendState":"Running","Self":{"ID":"local","HostName":"Mac","TailscaleIPs":["100.64.0.1"]},
      "Peer":{"selfAlias":{"ID":"local"},"selfIP":{"TailscaleIPs":["100.64.0.1"]},
      "otherMac":{"ID":"oldMac","HostName":"Mac","Online":false},
      "phone1":{"ID":"one","HostName":"iPhone 16","DNSName":"iphone-16-1.example.","Online":true},
      "phone2":{"ID":"two","HostName":"iPhone 16","DNSName":"iphone-16.example.","Online":false,
      "LastSeen":"2026-12-09T18:44:12.317Z"}}}
      """
    peers.ingest(try decode(TailStatus.self, identities), at: 10)
    precondition(peers.local?.ID == "local" && peers.localIP == "100.64.0.1")
    precondition(Set(peers.items.keys) == ["otherMac", "phone1", "phone2"])
    precondition(peers.items["phone1"]?.dnsLabel == "iphone-16-1" && peers.items["phone2"]?.lastSeenDate != nil)
    let ws = try decode(TrafficMessage.self, #"{"up":56000,"down":580000}"#)
    precondition(speed(0, compact: true) == "0K" && speed(0) == "0 B/s")
    for value in [0.25, 288, 802, 999.9] { precondition(speed(value, compact: true) == "<1K") }
    precondition(speed(1000, compact: true) == "1K")
    precondition(speed(0.25) == "<1 B/s" && speed(802) == "802 B/s")
    precondition(speed(99_949_000, compact: true) == "99.9M" && speed(99_950_000, compact: true) == "100M")
    precondition(speed(999_499, compact: true) == "999K" && speed(999_500, compact: true) == "1.0M")
    precondition(speed(ws.up, compact: true) == "56K" && speed(ws.down, compact: true) == "580K")
    print("Passed traffic, connection, routing, peer accounting, smoothing and retention checks.")
  }
}
