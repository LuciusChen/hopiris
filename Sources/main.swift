import AppKit

private struct MenuBarGraphic: Equatable {
  struct Reading: Equatable {
    let number: String, unit: String, idle: Bool
    init(_ bytes: Double) {
      idle = bytes < 1000
      let compact = speed(bytes, compact: true)
      number = String(compact.dropLast())
      unit = String(compact.suffix(1))
    }
  }

  private static let mark = Bundle.main.image(forResource: "MenuIcon")
  let up: Reading?, down: Reading?, estimated: Bool, iconOnly: Bool, direct: Bool
  var node: String?, dimIdle = true
  var progressWidth: Int?

  func image() -> NSImage {
    let nodeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    let width: CGFloat = iconOnly ? 18 : node.map {
      min(118, 23 + ceil(($0 as NSString).size(withAttributes: [.font: nodeFont]).width))
    } ?? (estimated ? 69 : 62)
    let image = NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
      let markRect = NSRect(x: 1, y: 3, width: 16, height: 16)
      Self.mark?.draw(in: markRect, from: .zero, operation: .sourceOver, fraction: up == nil ? 0.45 : 1)
      if direct && up != nil {
        NSColor.black.setFill()
        NSBezierPath(ovalIn: .init(x: 15, y: 2, width: 2.5, height: 2.5)).fill()
      }
      if let progressWidth {
        NSColor.black.withAlphaComponent(0.25).setFill()
        NSRect(x: 1, y: 0, width: 16, height: 1.5).fill()
        NSColor.black.setFill()
        NSRect(x: 1, y: 0, width: CGFloat(progressWidth), height: 1.5).fill()
      }
      guard !iconOnly else { return true }
      if let node {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        (node as NSString).draw(in: .init(x: 20, y: 4, width: width - 21, height: 15),
          withAttributes: [.font: nodeFont,
            .foregroundColor: NSColor.black, .paragraphStyle: paragraph])
        return true
      }

      let digits = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
      let units = NSFont.systemFont(ofSize: 9, weight: .medium)
      func text(_ value: String, _ font: NSFont, _ alpha: CGFloat) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: NSColor.black.withAlphaComponent(alpha)])
      }
      if estimated { text("≈", units, 0.85).draw(at: .init(x: 18, y: 5)) }
      let arrowX: CGFloat = estimated ? 27 : 20
      let widest = [up, down].map { text($0?.number ?? "—", digits, 1).size().width }.max() ?? 0
      let unitX = min(width - 9, arrowX + 9 + ceil(widest) + 1)
      for (reading, upload, baseline) in [(up, true, CGFloat(12)), (down, false, CGFloat(2))] {
        let alpha: CGFloat = reading == nil || (reading?.idle == true && dimIdle) ? 0.72 : 1
        let number = text(reading?.number ?? "—", digits, alpha)
        number.draw(at: .init(x: (unitX - 1 - number.size().width).rounded(), y: (baseline + digits.descender).rounded()))
        if let reading { text(reading.unit, units, alpha).draw(at: .init(x: unitX, y: (baseline + units.descender).rounded())) }

        let center = baseline + 4
        let direction: CGFloat = upload ? 1 : -1
        let arrow = NSBezierPath()
        arrow.move(to: .init(x: arrowX + 3, y: center + 3 * direction))
        arrow.line(to: .init(x: arrowX + 6, y: center - direction))
        arrow.line(to: .init(x: arrowX, y: center - direction))
        arrow.close()
        arrow.appendRect(.init(x: arrowX + 2, y: upload ? center - 3 : center + 1, width: 2, height: 2))
        NSColor.black.withAlphaComponent(alpha).setFill()
        arrow.fill()
      }
      return true
    }
    image.isTemplate = true
    return image
  }
}

private enum AppBuild {
  static let url = Bundle.main.bundleURL.standardizedFileURL
  static let identifier = Bundle.main.bundleIdentifier
  static let number = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init) ?? 0
  static let installationURLs = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
    .map { $0.appendingPathComponent(url.lastPathComponent).standardizedFileURL }

  static func number(at url: URL) -> Int? {
    let plist = url.appendingPathComponent("Contents/Info.plist")
    guard let identifier, let info = NSDictionary(contentsOf: plist),
      info["CFBundleIdentifier"] as? String == identifier,
      let value = info["CFBundleVersion"] as? String else { return nil }
    return Int(value)
  }
}

// The status item only opens the destination list. A peer card accepts the drop.
private final class StatusDropTarget: NSView {
  weak var owner: MenuApp?
  override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
  override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    if sender.draggingSourceOperationMask.contains(.copy),
      sender.draggingPasteboard.availableType(from: [.fileURL]) != nil {
      owner?.showDropTargets()
    }
    return []
  }
  override func draggingExited(_ sender: NSDraggingInfo?) {
    // Crossing into the popover must keep it open until the drop finishes.
    if owner?.panel.view.window?.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) != true {
      owner?.springLoading = false
    }
  }
  override func draggingEnded(_ sender: NSDraggingInfo) { owner?.springLoading = false }
}

@MainActor final class MenuApp: NSObject, NSApplicationDelegate, NSPopoverDelegate {
  let monitor = Monitor(), popover = NSPopover()
  lazy var panel = Panel(monitor)
  var item: NSStatusItem!
  private var graphic: MenuBarGraphic?
  private var openingUpdate = false
  fileprivate var springLoading = false
  private var outsideClickMonitor: Any?, escapeMonitor: Any?
  func applicationDidFinishLaunching(_ notification: Notification) {
    _ = AppBuild.number // Capture the running build before Finder replaces the bundle.
    let menu = NSMenu()
    menu.addItem(withTitle: "Hopiris", action: nil, keyEquivalent: "").submenu = NSMenu(title: "Hopiris")
    let edit = NSMenu(title: localized("Edit"))
    for (name, key, action) in [("Cut", "x", #selector(NSText.cut(_:))),
      ("Copy", "c", #selector(NSText.copy(_:))), ("Paste", "v", #selector(NSText.paste(_:))),
      ("Select All", "a", #selector(NSText.selectAll(_:)))] {
      edit.addItem(withTitle: localized(name), action: action, keyEquivalent: key)
    }
    menu.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
    NSApp.mainMenu = menu
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    guard let b = item.button else { return }
    b.title = ""
    b.target = self
    b.action = #selector(toggle)
    b.imagePosition = .imageOnly
    b.imageScaling = .scaleNone
    let drop = StatusDropTarget(frame: b.bounds)
    drop.autoresizingMask = [.width, .height]
    drop.owner = self
    drop.registerForDraggedTypes([.fileURL])
    b.addSubview(drop)
    popover.behavior = .transient
    popover.delegate = self
    popover.contentViewController = panel
    monitor.onChange = { [weak self] change in self?.update(change) }
    update()
    monitor.start()
    #if DEBUG
      if CommandLine.arguments.contains("--show-panel") {
        DispatchQueue.main.async { [weak self] in self?.toggle() }
      }
    #endif
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !popover.isShown { toggle() }
    return true
  }
  func update(_ change: Monitor.Change = .all) {
    if monitor.open {
      panel.refresh(change)
      if change == .all { popover.appearance = panel.view.appearance }
    }
    guard change != .connections && change != .progress else { return }
    let includePeers = monitor.mergePeers && monitor.peers.backend == "Running"
    let rate: Rate?
    if includePeers, let local = monitor.total, let peer = monitor.peers.total {
      rate = local + peer
    } else {
      rate = includePeers ? nil : monitor.total
    }
    let style = monitor.defaults.string(forKey: "menuStyle") ?? "dual"
    var node: String?
    if style == "node" {
      if monitor.total != nil, monitor.config?.mode?.lowercased() == "direct" { node = localized("Direct") }
      else if let tag = monitor.primaryOutbounds.first, monitor.total != nil {
        let leaf = selectedPath(from: tag, in: monitor.proxies).last ?? tag
        node = [leaf, monitor.proxies[leaf]?.latency].compactMap { $0 }.joined(separator: "  ")
      } else { node = "—" }
    }
    let next = MenuBarGraphic(
      up: rate.map { .init($0.up) }, down: rate.map { .init($0.down) },
      estimated: includePeers,
      iconOnly: style == "icon" || style == "dual" && monitor.defaults.bool(forKey: "hideIdle") && (rate.map { max($0.up, $0.down) < 1000 } ?? true),
      direct: monitor.config?.mode?.lowercased() == "direct", node: node,
      dimIdle: monitor.defaults.bool(forKey: "dimIdle"),
      progressWidth: monitor.transfer?.progress.map { max(1, Int((16 * $0).rounded())) })
    if next != graphic {
      item.button?.image = next.image()
      graphic = next
    }
    let scope =
      includePeers
      ? localized("Estimated %@ and Tailscale traffic", monitor.coreName) : localized("%@ traffic", monitor.coreName)
    let readings =
      rate.map {
        localized("%1$@, upload %2$@, download %3$@", scope, speed($0.up), speed($0.down))
      } ?? scope
    let status =
      (monitor.controller.isLocal ? "" : monitor.controller.origin + " · ") + readings + " · " + monitor.apiStatus
      + (includePeers ? " · Tailscale " + monitor.peerStatus : "")
      + (monitor.transfer?.progress.map { " · Taildrop \(Int($0 * 100))%" } ?? "")
    guard item.button?.toolTip != status else { return }
    item.button?.toolTip = status
    item.button?.setAccessibilityLabel(status)
  }
  @objc func toggle() {
    if popover.isShown {
      closeOnClick()
      return
    }
    guard !openingUpdate else { return }
    if let updated = ([AppBuild.url] + AppBuild.installationURLs).first(where: {
      (AppBuild.number(at: $0) ?? 0) > AppBuild.number
    }) {
      openingUpdate = true
      let config = NSWorkspace.OpenConfiguration()
      config.createsNewApplicationInstance = true
      config.arguments = ["--handoff-from", String(getpid())]
      NSWorkspace.shared.openApplication(at: updated, configuration: config) { [weak self] _, error in
        Task { @MainActor in
          self?.openingUpdate = false
          if let error { NSAlert(error: error).runModal() }
        }
      }
      return
    }
    presentPanel()
  }
  fileprivate func showDropTargets() {
    guard monitor.hasTailscale, !openingUpdate, !panel.showingDialog, monitor.transfer?.running != true else { return }
    springLoading = true
    if popover.isShown { panel.showPeers() }
    else { presentPanel() }
  }
  private func presentPanel() {
    guard let b = item.button else { return }
    _ = panel.view
    monitor.setOpen(true)
    if springLoading { panel.showPeers() }
    let screen = b.window?.screen ?? NSScreen.main
    if let screen { panel.prepareToShow(availableHeight: screen.visibleFrame.height - 20) }
    popover.animates = !springLoading
    if !springLoading { NSApp.activate(ignoringOtherApps: true) }
    popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
    if !springLoading, let window = panel.view.window, window.canBecomeKey { window.makeKey() }
  }
  private func closeOnClick() {
    // A new mouse-down already has the left button pressed again.
    springLoading = false
    popover.performClose(nil)
  }
  func popoverShouldClose(_ popover: NSPopover) -> Bool {
    // A missed draggingEnded must never pin the panel after mouse-up.
    if NSEvent.pressedMouseButtons & 1 == 0 { springLoading = false }
    return !springLoading && !panel.showingDialog
  }
  func popoverWillShow(_ notification: Notification) {
    escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      if let self, event.keyCode == 53, !self.panel.showingDialog, self.popover.isShown, self.panel.handleEscape() { return nil }
      return event
    }
    // An accessory app can show its panel while another application is still active.
    outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    ) { [weak self] _ in
      self?.closeOnClick()
    }
  }
  func applicationDidResignActive(_ notification: Notification) {
    if popover.isShown { popover.performClose(nil) }
  }
  func popoverDidClose(_ notification: Notification) {
    springLoading = false
    if let outsideClickMonitor {
      NSEvent.removeMonitor(outsideClickMonitor)
      self.outsideClickMonitor = nil
    }
    if let escapeMonitor {
      NSEvent.removeMonitor(escapeMonitor)
      self.escapeMonitor = nil
    }
    monitor.setOpen(false)
    panel.resetNavigation()
  }
}

@main struct Entry {
  @MainActor private static func takeOver(_ fd: Int32) -> Bool {
    guard let id = AppBuild.identifier else { return false }
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
      .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
    guard running.count == 1, let old = running.first, let source = old.bundleURL else { return false }
    let args = CommandLine.arguments
    let requested = args.count == 3 && args[1] == "--handoff-from" && args[2] == String(old.processIdentifier)
    let installedUpgrade = AppBuild.installationURLs.contains(AppBuild.url)
      && source.standardizedFileURL != AppBuild.url
      && AppBuild.number(at: source).map { $0 < AppBuild.number } == true
    guard requested || installedUpgrade else { return false }
    guard old.terminate() || old.isTerminated else { return false }
    // Only an upgrade waits. Ordinary duplicate launches still return immediately.
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    repeat {
      if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
      if errno != EWOULDBLOCK { return false }
      usleep(40_000)
    } while ProcessInfo.processInfo.systemUptime < deadline
    return false
  }

  @MainActor static func main() {
    // macOS gives each login session a user-specific temporary directory. Keep the
    // lock file in place so concurrent launches always contend for the same inode.
    let lockURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "org.singboxmenu.monitor.lock")
    let fd = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { return }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 || (errno == EWOULDBLOCK && takeOver(fd)) else { return }

    let application = NSApplication.shared
    let delegate = MenuApp()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { application.run() }
  }
}
