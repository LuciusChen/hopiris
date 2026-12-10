import AppKit
import QuartzCore
import ServiceManagement

private enum Ink {
  static func pair(_ light: UInt32, _ dark: UInt32) -> NSColor {
    NSColor(name: nil) { appearance in
      let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
  }
  static let paper = pair(0xf9fafc, 0x454850), tint = pair(0xdee2e9, 0x23252e)
  static let muted = NSColor.secondaryLabelColor, hair = NSColor.separatorColor
  static let green = pair(0x087951, 0x70debb), purple = pair(0x746296, 0xb5a9d5)
  static let warning = pair(0xa4590b, 0xf9c665)
  static let tile = pair(0xffffff, 0x393c44).withAlphaComponent(0.72)
  static var accent: NSColor {
    switch UserDefaults.standard.string(forKey: "panelAccent") {
    case "emerald": return pair(0x087c5e, 0x62d7ab)
    case "peach": return pair(0xaf5329, 0xffac84)
    case "indigo": return pair(0x6055b7, 0xb2a4ff)
    default: return .controlAccentColor
    }
  }
}
@MainActor func label(
  _ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, numeric: Bool = false
) -> NSTextField {
  let f = NSTextField(labelWithString: text)
  f.font =
    numeric
    ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
    : .systemFont(ofSize: size, weight: weight)
  f.lineBreakMode = .byTruncatingTail
  f.maximumNumberOfLines = 1
  f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return f
}
@MainActor private func line(_ views: [NSView] = [], gap: CGFloat = 6) -> NSStackView {
  let s = NSStackView(views: views)
  s.orientation = .horizontal
  s.alignment = .centerY
  s.spacing = gap
  s.detachesHiddenViews = true
  return s
}
@MainActor private func column(_ spacing: CGFloat = 2) -> NSStackView {
  let s = NSStackView()
  s.orientation = .vertical
  s.alignment = .leading
  s.spacing = spacing
  return s
}
@MainActor private func fill(_ view: NSView, in parent: NSStackView) {
  parent.addArrangedSubview(view)
  view.widthAnchor.constraint(equalTo: parent.widthAnchor).isActive = true
}
@MainActor private func space() -> NSView {
  let view = NSView()
  view.setContentHuggingPriority(.init(1), for: .horizontal)
  return view
}
@MainActor private func pin(_ child: NSView, to parent: NSView, x: CGFloat = 0, y: CGFloat = 0) {
  child.translatesAutoresizingMaskIntoConstraints = false
  parent.addSubview(child)
  NSLayoutConstraint.activate([
    child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: x),
    child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -x),
    child.topAnchor.constraint(equalTo: parent.topAnchor, constant: y),
    child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -y),
  ])
}
@MainActor private func clear(_ s: NSStackView) {
  for v in s.arrangedSubviews {
    s.removeArrangedSubview(v)
    v.removeFromSuperview()
  }
}
@MainActor private func symbol(_ name: String, _ size: CGFloat, color: NSColor = Ink.muted) -> NSImageView {
  let image = NSImageView()
  image.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
  image.symbolConfiguration = .init(pointSize: size, weight: .regular)
  image.contentTintColor = color
  image.widthAnchor.constraint(equalToConstant: size + 2).isActive = true
  return image
}
private final class PanelScrollView: NSScrollView {
  override func scrollWheel(with event: NSEvent) {
    // With both AppKit scrollers removed, route wheel and trackpad deltas to the clip view.
    let clip = contentView
    let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : verticalLineScroll)
    guard delta != 0, clip.documentRect.height > clip.bounds.height else {
      super.scrollWheel(with: event)
      return
    }
    var target = clip.bounds
    target.origin.y += clip.isFlipped ? -delta : delta
    clip.scroll(to: clip.constrainBoundsRect(target).origin)
    reflectScrolledClipView(clip)
  }
}

private class Surface: NSView {
  let paint: NSColor, radius: CGFloat
  init(_ paint: NSColor, _ radius: CGFloat = 0) {
    self.paint = paint
    self.radius = radius
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    paint.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
  }
}
private class FlatButton: NSButton {
  var run: (() -> Void)?
  var chosen = false { didSet { if chosen != oldValue { needsDisplay = true } } }
  var tracking: NSTrackingArea?, hovering = false
  init(_ text: String = "", symbol: String? = nil, help: String? = nil, action: (() -> Void)? = nil)
  {
    super.init(frame: .zero)
    run = action
    title = text
    isBordered = false
    bezelStyle = .regularSquare
    setButtonType(.momentaryChange)
    focusRingType = .default
    (cell as? NSButtonCell)?.highlightsBy = []
    font = .systemFont(ofSize: 11.5, weight: .medium)
    contentTintColor = .labelColor
    if let symbol {
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      symbolConfiguration = .init(pointSize: 11, weight: .regular)
      imagePosition = text.isEmpty ? .imageOnly : .imageLeading
    }
    toolTip = help
    setAccessibilityLabel(text.isEmpty ? help : text)
    target = self
    self.action = #selector(activate)
    heightAnchor.constraint(greaterThanOrEqualToConstant: 23).isActive = true
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc private func activate() { run?() }
  override var intrinsicContentSize: NSSize {
    let size = super.intrinsicContentSize
    return NSSize(width: max(23, size.width + 8), height: max(23, size.height))
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let t = NSTrackingArea(
      rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self,
      userInfo: nil)
    addTrackingArea(t)
    tracking = t
  }
  override func mouseEntered(with event: NSEvent) {
    hovering = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovering = false
    needsDisplay = true
  }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override func draw(_ dirtyRect: NSRect) {
    if chosen || (isEnabled && (hovering || isHighlighted)) {
      (chosen ? Ink.paper : NSColor.labelColor.withAlphaComponent(0.07)).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
    super.draw(dirtyRect)
  }
}
private final class SegmentTrack: Surface {
  private let buttons = line([], gap: 1)
  private var previous: [String] = []
  init(equal: Bool = false) {
    super.init(Ink.tint.withAlphaComponent(0.72), 10)
    if equal { buttons.distribution = .fillEqually }
    pin(buttons, to: self, x: 2, y: 1)
  }
  required init?(coder: NSCoder) { fatalError() }
  func update(
    _ items: [(String, String)], selected: String?, enabled: Bool = true,
    unavailable: Set<String> = [], showTags: Bool = false, pick: @escaping (String) -> Void
  ) {
    let keys = items.map { $0.0 }
    if keys != previous {
      previous = keys
      clear(buttons)
      for (_, text) in items {
        let b = FlatButton(text)
        buttons.addArrangedSubview(b)
      }
    }
    for (view, item) in zip(buttons.arrangedSubviews, items) {
      let b = view as! FlatButton
      if b.title != item.1 {
        b.title = item.1
        b.setAccessibilityLabel(item.1)
      }
      b.run = { pick(item.0) }
      b.chosen = item.0 == selected
      b.setAccessibilityValue(b.chosen ? localized("Selected") : nil)
      b.isEnabled = enabled && !unavailable.contains(item.0)
      b.toolTip =
        unavailable.contains(item.0)
        ? localized("This mode is unavailable in the active profile") : (showTags ? item.0 : nil)
    }
  }
}
private final class Sparkline: NSView {
  var samples: [(TimeInterval, Rate)] = [] { didSet { needsDisplay = true } }
  override func draw(_ dirtyRect: NSRect) {
    guard samples.count > 1, let end = samples.last?.0 else { return }
    let peak = max(1, samples.reduce(0) { max($0, $1.1.up, $1.1.down) })
    for (key, color) in [(\Rate.down, Ink.green), (\Rate.up, Ink.purple)] {
      let p = NSBezierPath()
      for (i, pair) in samples.enumerated() {
        let point = NSPoint(
          x: max(0, 1 - (end - pair.0) / 60) * bounds.width,
          y: 2 + pair.1[keyPath: key] / peak * max(1, bounds.height - 4))
        if i == 0 { p.move(to: point) } else { p.line(to: point) }
      }
      p.lineWidth = key == \Rate.up ? 1 : 1.5
      p.lineJoinStyle = .round
      if key == \Rate.up { p.setLineDash([2, 2], count: 2, phase: 0) }
      color.setStroke()
      p.stroke()
    }
  }
}

@MainActor private final class DataRow {
  let button = FlatButton(), glyph = NSImageView(), name = label("", weight: .medium),
    hint = label("", size: 10.5)
  let value = label("", size: 12), metric = label("", size: 11, numeric: true)
  init(compact: Bool = false) {
    hint.textColor = Ink.muted
    metric.textColor = Ink.muted
    glyph.symbolConfiguration = .init(pointSize: compact ? 10 : 13, weight: .regular)
    glyph.widthAnchor.constraint(equalToConstant: compact ? 13 : 20).isActive = true
    name.font =
      compact
      ? .monospacedSystemFont(ofSize: 11.5, weight: .regular)
      : .systemFont(ofSize: 13, weight: .semibold)
    let stack = line([glyph, name, hint, space(), value, metric], gap: compact ? 4 : 6)
    if !compact { stack.addArrangedSubview(symbol("chevron.right", 8)) }
    for f in [value, metric] {
      f.setContentCompressionResistancePriority(.init(760), for: .horizontal)
    }
    if compact { value.widthAnchor.constraint(lessThanOrEqualToConstant: 155).isActive = true }
    pin(stack, to: button, x: 6)
    button.heightAnchor.constraint(equalToConstant: compact ? 25 : 33).isActive = true
  }
  func show(
    _ title: String, hint: String = "", value: String = "", metric: String = "", symbol: String,
    help: String? = nil, action: @escaping () -> Void
  ) {
    for (f, text) in [(name, title), (self.hint, hint), (self.value, value), (self.metric, metric)]
    {
      if f.stringValue != text { f.stringValue = text }
      f.isHidden = text.isEmpty
    }
    glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    glyph.contentTintColor = Ink.green
    let description = [title, hint, value, metric].filter { !$0.isEmpty }.joined(separator: " · ")
    button.setAccessibilityLabel(description)
    button.toolTip = help ?? description
    button.run = action
  }
}

extension Connection {
  func rowIdentity(mergeApps: Bool) -> (title: String, subtitle: String, symbol: String) {
    let destination = host
    if let client = metadata.clientName(mergeBundle: mergeApps) {
      return (client, destination, metadata.appBundlePath == nil ? "terminal" : "app")
    }
    let dnsName = destination.lowercased()
    let domain = dnsName.last == "." ? dnsName.dropLast() : dnsName[...]
    if domain == "apple-cloudkit.com" || domain.hasSuffix(".apple-cloudkit.com") {
      return ("CloudKit", destination, "icloud")
    }
    let transport = [metadata.network?.uppercased(), metadata.destinationPort]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    return (destination, transport, "globe")
  }
}

@MainActor private final class ConnectionRow {
  let button = FlatButton()
  private let icon = NSImageView(), title = label("", size: 12, weight: .semibold)
  private let subtitle = label("", size: 10.5), exit = label("", size: 11, weight: .medium)
  private let rate = label("", size: 10, numeric: true)
  private static let icons: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 160
    return cache
  }()
  init() {
    let identity = column(0), outgoing = column(1)
    identity.addArrangedSubview(title)
    identity.addArrangedSubview(subtitle)
    outgoing.alignment = .trailing
    outgoing.addArrangedSubview(exit)
    outgoing.addArrangedSubview(rate)
    subtitle.textColor = Ink.muted
    rate.textColor = Ink.muted
    icon.imageScaling = .scaleProportionallyUpOrDown
    let stack = line([icon, identity, space(), outgoing], gap: 6)
    pin(stack, to: button, x: 4)
    NSLayoutConstraint.activate([
      icon.widthAnchor.constraint(equalToConstant: 21), icon.heightAnchor.constraint(equalToConstant: 21),
      outgoing.widthAnchor.constraint(lessThanOrEqualTo: button.widthAnchor, multiplier: 0.34),
      button.heightAnchor.constraint(equalToConstant: 34)
    ])
  }
  func show(_ title: String, subtitle: String, outbound: String, speed: String = "",
    bundle: String? = nil, fallback: String, warn: Bool = false, help: String,
    action: @escaping () -> Void) {
    self.title.stringValue = title
    self.subtitle.stringValue = subtitle
    self.subtitle.isHidden = subtitle.isEmpty
    exit.stringValue = outbound
    exit.textColor = warn ? Ink.warning : .secondaryLabelColor
    rate.stringValue = speed
    rate.isHidden = speed.isEmpty
    let key = (bundle ?? fallback) as NSString
    if let cached = Self.icons.object(forKey: key) { icon.image = cached }
    else {
      let local = bundle.flatMap { path -> NSImage? in
        guard !path.hasPrefix("/Volumes/"), !path.hasPrefix("/net/"), FileManager.default.fileExists(atPath: path) else { return nil }
        return NSWorkspace.shared.icon(forFile: path)
      }
      let image = local ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil)
      icon.image = image
      if let image { Self.icons.setObject(image, forKey: key) }
    }
    icon.contentTintColor = icon.image?.isTemplate == true ? (warn ? Ink.warning : Ink.muted) : nil
    button.setAccessibilityLabel([title, subtitle, outbound, speed].filter { !$0.isEmpty }.joined(separator: " · "))
    button.toolTip = help
    button.run = action
  }
}

private final class LatencyBar: NSView {
  var color = Ink.accent { didSet { if color != oldValue { needsDisplay = true } } }
  var delay: Int? { didSet { if delay != oldValue { needsDisplay = true } } }
  override func draw(_ dirtyRect: NSRect) {
    Ink.hair.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
    guard let delay, delay > 0 else { return }
    var bar = bounds
    bar.size.width *= max(0.08, min(1, 80 / CGFloat(delay + 80)))
    color.setFill()
    NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
  }
}

private final class RouteTile: FlatButton {
  let caption: NSTextField, name: NSTextField, detail = label("", size: 10, weight: .medium, numeric: true)
  let bar = LatencyBar(), chevron = symbol("chevron.right", 8)
  var tone: NSColor? { didSet { needsDisplay = true } }
  init(hero: Bool) {
    caption = label("", size: 10, weight: .semibold)
    name = label("", size: hero ? 17 : 12, weight: .semibold)
    super.init()
    let stack = column(hero ? 6 : 2)
    let head = line([caption, space(), hero ? chevron : detail], gap: 2)
    fill(head, in: stack)
    fill(name, in: stack)
    if hero {
      bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
      fill(bar, in: stack)
      fill(detail, in: stack)
    }
    pin(stack, to: self, x: hero ? 12 : 9, y: hero ? 10 : 5)
    caption.textColor = Ink.muted
    detail.textColor = Ink.muted
  }
  required init?(coder: NSCoder) { fatalError() }
  func display(_ caption: String, _ name: String, _ detail: String, help: String, action: @escaping () -> Void) {
    self.caption.stringValue = caption
    self.name.stringValue = name
    self.detail.stringValue = detail
    toolTip = help
    setAccessibilityLabel([caption, name, detail].joined(separator: " · "))
    run = action
  }
  override func draw(_ dirtyRect: NSRect) {
    let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.6, dy: 0.6), xRadius: 13, yRadius: 13)
    Ink.tile.setFill()
    path.fill()
    if let tone {
      NSGradient(starting: tone.withAlphaComponent(0.26), ending: tone.withAlphaComponent(0.07))?.draw(in: path, angle: -30)
    }
    (tone?.withAlphaComponent(0.42) ?? Ink.hair).setStroke()
    path.lineWidth = 0.7
    path.stroke()
    super.draw(dirtyRect)
  }
}

@MainActor private func boxed(_ child: NSView, inset: CGFloat = 7) -> NSView {
  let box = Surface(Ink.tile, 12)
  pin(child, to: box, x: inset, y: inset)
  return box
}

@MainActor final class Panel: NSViewController, NSSearchFieldDelegate {
  private enum Page: Equatable {
    case home
    case group(String)
    case peers, settings, groups, connections
    case nodeInfo(String, String)
  }
  private let monitor: Monitor
  private let width: CGFloat = 404
  private var trail: [Page] = [.home]
  private var currentPage: Page { trail.last! }
  private let tabs = SegmentTrack(equal: true), quick = SegmentTrack(equal: true)
  private let hero = RouteTile(hero: true), secondary = RouteTile(hero: false), tail = RouteTile(hero: false)
  private let stateLabel = label("", size: 10, weight: .medium)
  private let strip = Surface(Ink.tile, 11), choiceList = column(3)
  private let search = NSSearchField(), pause = FlatButton("", symbol: "pause", help: localized("Pause list"))
  private let appFilter = FlatButton("", symbol: "line.3.horizontal.decrease.circle", help: localized("Filter by app"))
  private var showOffline = false
  private var frozen: [Entry]?, expanded: Entry?, appName: String?, query = ""
  private var footer: NSView!, top: NSView!
  private let defaults = UserDefaults.standard
  private let secondaryHeader = line(), secondaryTitle = label("", size: 14, weight: .semibold)
  private let secondaryTest = FlatButton(
    localized("Test"), symbol: "bolt", help: localized("Test nodes in this group"))
  private let backButton = FlatButton("", symbol: "chevron.left", help: localized("Back"))
  private var displayedFilter = ""
  private let outer = column(9), modes = SegmentTrack(), filters = SegmentTrack()
  private let connection = label("●", size: 9), down = label("—", size: 12, numeric: true),
    up = label("—", size: 12, numeric: true)
  private let spark = Sparkline(), test = FlatButton(localized("Test"), symbol: "bolt")
  private let scroll = PanelScrollView(), document = Surface(.clear), body = column(8)
  private let recentStack = column(0)
  private var recentRows: [ConnectionRow] = []
  private var visibleRows = 0
  private let recentHint = label("", size: 11), status = label("", size: 11),
    modesFallback = label("—", size: 12)
  private var scrollHeight: NSLayoutConstraint!
  private var filter = "all"
  private var feedback: String?, feedbackWork: DispatchWorkItem?
  private var portField: NSTextField?, secretField: NSSecureTextField?, proxyField: NSTextField?
  private let apiState = label("", size: 11)
  init(_ monitor: Monitor) {
    self.monitor = monitor
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func loadView() {
    let base = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: 470))
    base.material = .popover
    base.blendingMode = .behindWindow
    base.state = .active
    view = base
    pin(Surface(Ink.pair(0xf2f5fa, 0x181b23).withAlphaComponent(0.74)), to: base)
    pin(outer, to: base, x: 14, y: 12)
    applyAppearance()
    let mark = Surface(Ink.tile, 8)
    let logo = NSImageView()
    logo.image = Bundle.main.image(forResource: "MenuIcon")?.copy() as? NSImage
    logo.image?.isTemplate = true
    logo.imageScaling = .scaleProportionallyUpOrDown
    logo.contentTintColor = .labelColor
    pin(logo, to: mark, x: 5, y: 5)
    mark.widthAnchor.constraint(equalToConstant: 30).isActive = true
    mark.heightAnchor.constraint(equalToConstant: 30).isActive = true
    let brand = column(0)
    brand.addArrangedSubview(label("Hopiris", size: 16, weight: .bold))
    brand.addArrangedSubview(line([connection, stateLabel], gap: 4))
    stateLabel.textColor = Ink.muted
    top = line([mark, brand, space(), modesFallback, modes])
    fill(top, in: outer)
    fill(tabs, in: outer)
    for item in [backButton, secondaryTitle, space(), secondaryTest] {
      secondaryHeader.addArrangedSubview(item)
    }
    backButton.run = { [weak self] in _ = self?.goBack() }
    secondaryTest.run = { [weak self] in
      guard let self, case .group(let tag) = self.currentPage else { return }
      self.monitor.testExits(group: tag)
    }
    fill(secondaryHeader, in: outer)
    let stripViews = line([down, up, space(), spark, test], gap: 7)
    pin(stripViews, to: strip, x: 8)
    strip.heightAnchor.constraint(equalToConstant: 36).isActive = true
    spark.widthAnchor.constraint(equalToConstant: 74).isActive = true
    spark.heightAnchor.constraint(equalToConstant: 21).isActive = true
    strip.toolTip = localized("sing-box traffic · 3 s average")
    spark.setAccessibilityLabel(localized("60-second throughput"))
    test.toolTip = localized("Measure outbound URL latency")
    test.run = { [weak self] in self?.monitor.testExits() }
    search.delegate = self
    search.sendsSearchStringImmediately = true
    search.font = .systemFont(ofSize: 12)
    search.focusRingType = .none
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.documentView = document
    document.addSubview(body)
    body.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      body.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 1),
      body.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -1),
      body.topAnchor.constraint(equalTo: document.topAnchor),
    ])
    scrollHeight = scroll.heightAnchor.constraint(equalToConstant: 230)
    scrollHeight.isActive = true
    fill(scroll, in: outer)
    fill(rule(), in: outer)
    let copy = FlatButton(localized("Copy proxy env"), symbol: "terminal") { [weak self] in
      self?.copyProxy()
    }
    let reload = FlatButton(
      localized("Refresh"), symbol: "arrow.clockwise",
      help: localized("Refresh panel data and peer probe")
    ) { [weak self] in self?.monitor.refreshPanel() }
    let settings = FlatButton(localized("Settings"), symbol: "slider.horizontal.3") { [weak self] in
      self?.navigate(.settings)
    }
    let quit = FlatButton(
      "", symbol: "power", help: localized("Quit Hopiris; SFM stays connected")
    ) { NSApp.terminate(nil) }
    footer = line([copy, reload, space(), settings, quit], gap: 2)
    fill(footer, in: outer)

    status.textColor = Ink.muted
    fill(status, in: outer)
    buildPage()
    refresh()
  }
  private func rule() -> NSView {
    let v = Surface(Ink.hair)
    v.heightAnchor.constraint(equalToConstant: 1).isActive = true
    return v
  }
  private func heading(_ text: String) -> NSTextField {
    let f = label(text, size: 12, weight: .semibold)
    f.textColor = Ink.muted
    return f
  }
  private func formatRate(_ bytes: Double?, arrow: String, tint: NSColor, field: NSTextField) {
    let rate = bytes.map { speed($0) } ?? "—"
    guard field.stringValue != arrow + " " + rate else { return }
    let string = NSMutableAttributedString(
      string: arrow + " ", attributes: [.foregroundColor: tint])
    string.append(
      NSAttributedString(string: rate, attributes: [.foregroundColor: NSColor.labelColor]))
    string.addAttribute(
      .font, value: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
      range: NSRange(location: 0, length: string.length))
    field.attributedStringValue = string
  }
  private func navigate(_ page: Page, tab: Bool = false) {
    guard page != currentPage else { return }
    if tab || page == .home { trail = [.home] }
    if page != .home { trail.append(page) }
    switchPage(forward: page != .home)
  }
  @discardableResult func goBack() -> Bool {
    guard trail.count > 1 else { return false }
    trail.removeLast()
    switchPage(forward: false)
    return true
  }
  func resetNavigation() {
    guard currentPage != .home else { return }
    trail = [.home]
    buildPage()
  }
  private func switchPage(forward: Bool) {
    if view.window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      scroll.wantsLayer = true
      let move = CATransition()
      move.type = .push
      move.subtype = forward ? .fromRight : .fromLeft
      move.duration = 0.16
      move.timingFunction = CAMediaTimingFunction(name: .easeOut)
      scroll.layer?.add(move, forKey: "navigation")
    }
    buildPage()
    refresh()
    scrollToTop()
    view.window?.makeFirstResponder(nil)
  }
  private func scrollToTop() {
    scroll.contentView.scroll(to: .zero)
    scroll.reflectScrolledClipView(scroll.contentView)
  }
  private func buildPage() {
    clear(body)
    displayedFilter = ""
    frozen = nil
    expanded = nil
    query = ""
    search.stringValue = ""
    let activeTab: String
    switch currentPage {
    case .connections: activeTab = "connections"
    case .group, .groups: activeTab = "nodes"
    case .peers: activeTab = "peers"
    default: activeTab = "home"
    }
    tabs.update([("home", localized("Overview")), ("connections", localized("Connections")),
      ("nodes", localized("Nodes")), ("peers", "Tailnet")], selected: activeTab) { [weak self] in self?.changeTab($0) }
    let settings = currentPage == .settings
    let details: Bool
    if case .nodeInfo = currentPage { details = true } else { details = false }
    let isGroup: Bool
    if case .group = currentPage { isGroup = true } else { isGroup = false }
    top.isHidden = settings || details
    tabs.isHidden = settings || details
    secondaryHeader.isHidden = !(settings || details || isGroup)
    secondaryTest.isHidden = !isGroup
    footer.isHidden = settings
    switch currentPage {
    case .home:
      let side = column(6)
      fill(secondary, in: side)
      fill(tail, in: side)
      let cards = line([hero, side], gap: 7)
      cards.distribution = .fill
      hero.widthAnchor.constraint(equalTo: cards.widthAnchor, multiplier: 0.55).isActive = true
      side.trailingAnchor.constraint(equalTo: cards.trailingAnchor).isActive = true
      hero.heightAnchor.constraint(equalTo: side.heightAnchor).isActive = true
      fill(cards, in: body)
      fill(quick, in: body)
      fill(strip, in: body)
      buildConnections()
    case .connections: buildConnections()
    case .group(let name):
      secondaryTitle.stringValue = name
      addSearch("Search nodes")
      fill(choiceList, in: body)
    case .groups, .peers: fill(choiceList, in: body)
    case .nodeInfo(let group, let tag):
      secondaryTitle.stringValue = tag
      fill(boxed(fieldsView([(localized("Outbound path"), group + " → " + tag),
        (localized("Latency"), monitor.proxies[tag]?.latency ?? "—")])), in: body)
    case .settings:
      secondaryTitle.stringValue = localized("Settings")
      buildSettings()
    }
  }
  private func addSearch(_ key: String) {
    search.placeholderString = localized(key)
    search.setAccessibilityLabel(localized(key))
    fill(search, in: body)
  }
  func handleEscape() -> Bool {
    if let editor = view.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
    if search.window != nil, search.currentEditor() != nil, !search.stringValue.isEmpty {
      search.stringValue = ""
      updateSearch()
      return true
    }
    return goBack()
  }
  func controlTextDidChange(_ obj: Notification) {
    guard obj.object as? NSSearchField === search else { return }
    updateSearch()
  }
  private func updateSearch() {
    query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    displayedFilter = ""
    expanded = nil
    refresh()
    scrollToTop()
  }
  private func fieldsView(_ fields: [(String, String)]) -> NSStackView {
    let stack = column(4)
    for (k, v) in fields where !v.isEmpty {
      let f = label(v, size: 11)
      f.isSelectable = true
      f.maximumNumberOfLines = 0
      f.lineBreakMode = .byCharWrapping
      fill(line([heading(k), f, space()]), in: stack)
    }
    return stack
  }
  private func buildConnections() {
    clear(recentStack)
    recentRows = []
    if currentPage == .connections { addSearch("Search host, app or outbound") }
    let card = column(4)
    let header = line([heading(localized(currentPage == .home ? "Recent connections" : "Connections")), space()], gap: 3)
    if currentPage == .home { header.addArrangedSubview(filters) }
    header.addArrangedSubview(pause)
    pause.run = { [weak self] in
      guard let self else { return }
      self.frozen = self.frozen == nil ? self.entries() : nil
      self.displayedFilter = ""
      self.refresh()
    }
    fill(header, in: card)
    if currentPage == .connections { fill(line([filters, space(), appFilter]), in: card) }
    appFilter.run = { [weak self] in self?.chooseApp() }
    fill(recentStack, in: card)
    recentHint.textColor = Ink.muted
    fill(recentHint, in: card)
    if currentPage == .home {
      let all = FlatButton(localized("All connections"), symbol: "chevron.right") { [weak self] in self?.navigate(.connections) }
      all.imagePosition = .imageTrailing
      fill(all, in: card)
    }
    fill(boxed(card), in: body)
  }
  private func applyAppearance() {
    switch defaults.string(forKey: "panelAppearance") {
    case "light": view.appearance = NSAppearance(named: .aqua)
    case "dark": view.appearance = NSAppearance(named: .darkAqua)
    default: view.appearance = nil
    }
  }
  private func changeTab(_ key: String) {
    let target: Page
    switch key {
    case "connections": target = .connections
    case "nodes": target = .groups
    case "peers": target = .peers
    default: target = .home
    }
    navigate(target, tab: true)
  }
  func refresh(_ change: Monitor.Change = .all) {
    guard isViewLoaded else { return }
    if change == .connections && currentPage != .home && currentPage != .connections { return }
    if change == .all || change == .traffic {
      if currentPage == .home {
        formatRate(monitor.total?.down, arrow: "↓", tint: Ink.green, field: down)
        formatRate(monitor.total?.up, arrow: "↑", tint: Ink.purple, field: up)
        spark.samples = monitor.history
      }
      connection.textColor = monitor.total == nil ? Ink.warning : Ink.green
      connection.toolTip = monitor.apiStatus
      if currentPage == .settings { apiState.stringValue = monitor.apiStatus }
    }
    let routes = change == .all || change == .routes
    let peers = change == .all || change == .peers
    let connections = change == .all || change == .connections || (change == .routes && filter == "proxy")
    if routes { updateModes() }
    let previousRows = visibleRows
    switch currentPage {
    case .home:
      if routes { refreshOutbounds() }
      if peers { refreshPeerTile() }
      if connections { refreshRecent() }
    case .connections where connections: refreshRecent()
    case .group where routes, .groups where routes: refreshChoices()
    case .peers where peers: refreshChoices()
    default: break
    }
    stateLabel.stringValue = monitor.config?.displayMode ?? monitor.apiStatus
    let message =
      feedback
      ?? (!monitor.actionStatus.isEmpty
        ? monitor.actionStatus : (monitor.total == nil ? monitor.apiStatus : ""))
    status.stringValue = message
    status.toolTip = message
    let visibilityChanged = status.isHidden != message.isEmpty
    status.isHidden = message.isEmpty
    if visibilityChanged || previousRows != visibleRows || [.all, .routes, .peers].contains(change) { resize() }
  }
  private func updateModes() {
    let config = monitor.config
    let available = config?.modes ?? []
    let canonical = ["rule", "global", "direct"]
    let names =
      available.isEmpty
      ? []
      : canonical.map { key in available.first { $0.lowercased() == key } ?? key }
        + available.filter { !canonical.contains($0.lowercased()) }
    let unavailable = Set(names.filter { !available.contains($0) })
    modes.update(
      names.map { ($0, ControllerConfig(mode: $0).displayMode ?? $0) },
      selected: names.first { $0.lowercased() == config?.mode?.lowercased() },
      enabled: !monitor.busy, unavailable: unavailable
    ) { [weak self] key in self?.monitor.selectMode(key) }
    modes.isHidden = names.isEmpty
    modesFallback.isHidden = !names.isEmpty
    modesFallback.stringValue = config?.displayMode ?? "—"
    test.isEnabled = !monitor.busy && !monitor.testing && !monitor.testableNodes().isEmpty
    if case .group(let tag) = currentPage {
      secondaryTest.isEnabled = !monitor.busy && !monitor.testing && !monitor.testableNodes(in: tag).isEmpty
    }
  }
  private func resize() {
    let w = width - 28
    let cap = min(442, max(160, (view.window?.screen?.visibleFrame.height ?? 820) - 230))
    document.setFrameSize(.init(width: w, height: max(1, document.frame.height)))
    let h = ceil(body.fittingSize.height) + 2
    scrollHeight.constant = min(h, cap)
    document.setFrameSize(.init(width: w, height: h))
    let clip = scroll.contentView
    clip.scroll(to: clip.constrainBoundsRect(clip.bounds).origin)
    scroll.reflectScrolledClipView(clip)
    let natural = ceil(outer.fittingSize.height) + 24
    let size = NSSize(width: width, height: natural)
    if preferredContentSize != size { preferredContentSize = size }
  }
  private func groupRow(_ row: DataRow, _ tag: String) {
    let path = selectedPath(from: tag, in: monitor.proxies)
    let leaf = path.last ?? tag
    let p = monitor.proxies[leaf]
    let type = monitor.proxies[tag]?.type.lowercased()
    let method: String
    if type == "urltest" {
      method = localized("Automatic")
    } else if path.count > 1 {
      method = path.first ?? ""
    } else {
      method = type == "selector" ? localized("Manual") : ""
    }
    row.show(
      tag, hint: method, value: leaf == tag && p?.all != nil ? "—" : leaf,
      metric: p?.latency ?? "—",
      symbol: tag.lowercased().contains("ipv6")
        ? "point.3.connected.trianglepath.dotted" : "arrow.triangle.branch",
      help: ([tag] + path).joined(separator: " → ")
    ) { [weak self] in self?.navigate(.group(tag)) }
  }
  private func refreshOutbounds() {
    let mode = monitor.config?.mode?.lowercased()
    let groups = monitor.primaryOutbounds
    let primary = mode == "global" && monitor.proxies["GLOBAL"]?.type.lowercased() == "selector" ? "GLOBAL" : groups.first
    let path = primary.map { [$0] + selectedPath(from: $0, in: monitor.proxies) } ?? []
    let leaf = path.last, latency = leaf.flatMap { monitor.proxies[$0]?.delay }
    let auto = path.contains { monitor.proxies[$0]?.type.lowercased() == "urltest" }
    let direct = mode == "direct"
    let caption = direct ? "DIRECT" : mode == "global" ? "GLOBAL" : auto ? "AUTO" : primary != nil ? "MANUAL" : "Clash API"
    hero.tone = direct ? nil : primary == nil ? Ink.warning : mode == "global" ? Ink.purple : Ink.accent
    hero.bar.color = hero.tone ?? Ink.accent
    hero.bar.delay = direct ? nil : latency
    hero.display(caption, direct ? localized("Direct") : leaf ?? localized("Controller unavailable"),
      direct ? localized("Direct routing") : latency.map { "\($0) ms  ·  " + (primary ?? "") } ?? primary ?? monitor.apiStatus,
      help: path.isEmpty ? monitor.apiStatus : path.joined(separator: " → ")) { [weak self] in
        self?.navigate(primary.map(Page.group) ?? .settings)
      }
    hero.isEnabled = !direct
    hero.chevron.isHidden = direct
    let v6 = groups.dropFirst().first
    let v6Path = v6.map { [$0] + selectedPath(from: $0, in: monitor.proxies) } ?? []
    let delay = v6Path.last.flatMap { monitor.proxies[$0]?.latency }
    let v6Name = v6Path.last.map { $0.hasPrefix("IPv6 · ") ? String($0.dropFirst(7)) : $0 }
    secondary.display(v6 ?? "IPv6", v6Name ?? localized("Unavailable"),
      delay ?? "", help: v6Path.joined(separator: " → ")) { [weak self] in
        self?.navigate(v6.map(Page.group) ?? .groups)
      }
    let options = primary.flatMap { monitor.proxies[$0] }
    quick.isHidden = direct || options?.type.lowercased() != "selector"
    let items = quickNodes(options?.all ?? [], selected: options?.now)
    quick.update(items, selected: options?.now, enabled: !monitor.busy, showTags: true) { [weak self] node in
      if let primary { self?.monitor.selectNode(group: primary, node: node) }
    }
  }
  private func refreshPeerTile() {
    let id = monitor.peerID, peer = id.flatMap { monitor.peers.items[$0] }
    let probe = peer?.Online == false ? nil : id.flatMap { monitor.probeResults[$0] }
    let failed = id.map { monitor.failedProbes.contains($0) } ?? false
    let peerName = peer?.HostName ?? monitor.peerStatus
    tail.display("Tailscale", peerName, peer?.Online == false ? localized("Offline") : failed ? localized("Probe failed") : probe?.displayRoute ?? "—",
      help: [peerName, probe?.displayRoute, probe?.latency, probe?.time.formatted()].compactMap { $0 }.joined(separator: " · ")) {
        [weak self] in self?.navigate(.peers)
      }
    if let probe, !failed { tail.name.stringValue = peerName + "  ·  " + probe.latency }
    tail.tone = probe?.isDERP == true && !failed ? Ink.warning : nil
  }
  private enum Entry {
    case flow(FlowRow)
    case log(CoreEvent)
    var fields: [(String, String)] {
      switch self {
      case .flow(let flow):
        let c = flow.connection, chain = c.chains ?? []
        return [(localized("Destination"), c.target), (localized("Client"), c.metadata.processSource ?? "—"),
          (localized("Matched rule"), c.rule ?? "—"), (localized("Outbound path"), chain.reversed().joined(separator: " → ")),
          (localized("Transport"), c.metadata.network?.uppercased() ?? "—"), (localized("Time"), flow.started.formatted())]
      case .log(let e):
        return [(localized("Time"), e.time.formatted()), (localized("Destination"), e.destination ?? ""),
          (localized("Outbound path"), e.outbound ?? ""), (localized("Core log"), e.text)]
      }
    }
    var date: Date {
      switch self {
      case .flow(let r): return r.started
      case .log(let e): return e.time
      }
    }
    var id: String {
      switch self {
      case .flow(let r): return r.id
      case .log(let e): return e.id
      }
    }
  }
  private func entries(includeFlows: Bool = true) -> [Entry] {
    var result = monitor.events.map(Entry.log)
    if includeFlows { result.append(contentsOf: monitor.flows.rows.values.lazy.map(Entry.flow)) }
    result.sort { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    return result
  }
  private var mergeApps: Bool { defaults.object(forKey: "mergeApps") as? Bool ?? true }
  private func chooseApp() {
    let mergeApps = self.mergeApps
    let clients = Set((frozen ?? entries()).compactMap { entry -> String? in
      guard case .flow(let r) = entry else { return nil }
      return r.connection.metadata.clientName(mergeBundle: mergeApps)
    }).sorted()
    let menu = NSMenu()
    for name in [nil] + clients.map(Optional.some) {
      let item = NSMenuItem(title: name ?? localized("All apps"), action: #selector(setApp(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = name
      item.state = name == appName ? .on : .off
      menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: appFilter.bounds.minY), in: appFilter)
  }
  @objc private func setApp(_ sender: NSMenuItem) {
    appName = sender.representedObject as? String
    displayedFilter = ""
    expanded = nil
    refresh()
    scrollToTop()
  }
  private func refreshRecent() {
    let trackingLog = monitor.logState.isEmpty
    let count = frozen?.filter { if case .log = $0 { return true }; return false }.count ?? monitor.events.count
    let badge = localized("Errors") + " " + (trackingLog || count > 0 ? String(count) : "—")
    filters.update([("all", localized("All")), ("proxy", localized("Proxy")), ("errors", badge)], selected: filter) {
      [weak self] f in
      self?.filter = f
      self?.expanded = nil
      self?.refresh()
      self?.scrollToTop()
    }
    pause.chosen = frozen != nil
    pause.image = NSImage(systemSymbolName: frozen == nil ? "pause" : "play.fill", accessibilityDescription: nil)
    pause.toolTip = localized(frozen == nil ? "Pause list" : "Resume list")
    pause.setAccessibilityLabel(pause.toolTip)
    appFilter.title = appName ?? localized("All apps")
    let hovering = recentStack.window.map {
      recentStack.visibleRect.contains(recentStack.convert($0.mouseLocationOutsideOfEventStream, from: nil))
    } ?? false
    let freezeHover = defaults.object(forKey: "hoverFreeze") as? Bool ?? true
    if displayedFilter == filter, hovering, freezeHover { return }
    displayedFilter = filter
    let cap = currentPage == .home ? 6 : 120
    let onlyActive = frozen == nil && defaults.object(forKey: "keepClosed") as? Bool == false
    let mergeApps = self.mergeApps
    func matches(_ entry: Entry) -> Bool {
      switch entry {
      case .log(let e):
        return filter != "proxy" && (currentPage == .home || appName == nil)
          && (query.isEmpty || e.text.localizedCaseInsensitiveContains(query))
      case .flow(let r):
        if onlyActive && !monitor.flows.isActive(r.id) { return false }
        if filter == "errors" || (filter == "proxy" && !r.isProxy(in: monitor.proxies)) { return false }
        if query.isEmpty && (currentPage == .home || appName == nil) { return true }
        let c = r.connection, client = c.metadata.clientName(mergeBundle: mergeApps)
        if currentPage == .connections, let appName, client != appName { return false }
        return query.isEmpty || ([c.target, client ?? "", c.rule ?? ""] + (c.chains ?? [])).contains { $0.localizedCaseInsensitiveContains(query) }
      }
    }
    let candidates = frozen ?? entries(includeFlows: filter != "errors")
    var result = Array(candidates.lazy.filter(matches).prefix(cap))
    if let expanded, !result.contains(where: { $0.id == expanded.id }) {
      result.insert(expanded, at: 0)
    }
    visibleRows = result.count
    while recentRows.count < result.count {
      let row = ConnectionRow()
      fill(row.button, in: recentStack)
      recentRows.append(row)
    }
    for (i, row) in recentRows.enumerated() { row.button.isHidden = i >= result.count }
    let detailView = recentStack.arrangedSubviews.first { $0.identifier?.rawValue.hasPrefix("connection:") == true }
    let detailID = expanded.map { "connection:" + $0.id }
    if let detailView, detailView.identifier?.rawValue != detailID { detailView.removeFromSuperview() }
    for (i, entry) in result.enumerated() {
      let row = recentRows[i]
      let select: () -> Void = { [weak self] in
        guard let self else { return }
        self.expanded = self.expanded?.id == entry.id ? nil : entry
        self.displayedFilter = ""
        self.refresh()
      }
      switch entry {
      case .flow(let flow):
        let c = flow.connection
        let chain = c.chains ?? []
        let identity = c.rowIdentity(mergeApps: mergeApps)
        row.show(identity.title, subtitle: identity.subtitle, outbound: chain.first ?? "—",
          speed: currentPage == .connections ? speed(flow.rate.down + flow.rate.up) : "",
          bundle: c.metadata.appBundlePath, fallback: identity.symbol,
          help: [c.metadata.processSource, c.target, chain.first].compactMap { $0 }.joined(separator: " · "), action: select)
        row.button.alphaValue = frozen == nil && !monitor.flows.isActive(flow.id) ? 0.65 : 1
      case .log(let e):
        row.show(e.destination ?? e.summary, subtitle: localized("Core log"), outbound: e.destination == nil ? e.severity : e.summary,
          fallback: "exclamationmark.triangle.fill", warn: true, help: e.text, action: select)
        row.button.alphaValue = 1
      }
      row.button.chosen = expanded?.id == entry.id
      if row.button.chosen, let detailID {
        let detail = detailView.flatMap { $0.identifier?.rawValue == detailID ? $0 : nil } ?? boxed(fieldsView(entry.fields))
        if recentStack.arrangedSubviews.indices.contains(i + 1), recentStack.arrangedSubviews[i + 1] === detail { continue }
        detail.removeFromSuperview()
        detail.identifier = .init(detailID)
        recentStack.insertArrangedSubview(detail, at: i + 1)
        detail.widthAnchor.constraint(equalTo: recentStack.widthAnchor).isActive = true
      }
    }
    recentHint.stringValue = filter == "errors"
      ? (trackingLog ? localized("No warnings or errors received") : monitor.logState)
      : (monitor.detailsStatus.isEmpty ? localized("No connections") : monitor.detailsStatus)
    recentHint.isHidden = !result.isEmpty
  }
  private func refreshChoices() {
    clear(choiceList)
    switch currentPage {
    case .group(let group):
      guard let p = monitor.proxies[group] else {
        choiceList.addArrangedSubview(label(localized("Waiting for data")))
        return
      }
      guard let options = p.all, !options.isEmpty else {
        choiceList.addArrangedSubview(label(p.type))
        return
      }
      let writable = p.type.lowercased() == "selector"
      let matches = options.filter { tag in
        query.isEmpty || ([tag, regionCode(tag) ?? ""] + selectedPath(from: tag, in: monitor.proxies)).contains { $0.localizedCaseInsensitiveContains(query) }
      }
      if matches.isEmpty { choiceList.addArrangedSubview(label(localized("No matching nodes"))) }
      for tag in matches {
        let child = monitor.proxies[tag]
        let r = DataRow(compact: true)
        r.show(
          tag, hint: regionCode(tag) ?? "", value: child?.now ?? child?.type ?? "",
          metric: monitor.proxies[selectedPath(from: tag, in: monitor.proxies).last ?? tag]?.latency ?? "—",
          symbol: p.now == tag ? "checkmark.circle.fill" : "circle"
        ) { [weak self] in
          guard let self else { return }
          guard writable else { self.navigate(.nodeInfo(group, tag)); return }
          if self.monitor.proxies[group]?.now == tag {
            self.goBack()
            return
          }
          self.monitor.selectNode(group: group, node: tag) { [weak self] in
            guard let self, self.currentPage == .group(group) else { return }
            self.goBack()
          }
        }
        r.button.isEnabled = !monitor.busy
        fill(boxed(r.button, inset: 3), in: choiceList)
      }
    case .groups:
      let groups = monitor.outboundGroups
      if groups.isEmpty { choiceList.addArrangedSubview(label(localized("Waiting for data"))) }
      for tag in groups {
        let r = DataRow()
        groupRow(r, tag)
        fill(boxed(r.button, inset: 3), in: choiceList)
      }
    case .peers:
      let localPeer = monitor.peers.local
      if let state = monitor.peers.backend {
        let info = column(3)
        fill(line([heading(localized("This Mac")), space(),
          label(state == "Running" ? localized("Client running") : state, size: 11)]), in: info)
        let host = localPeer?.HostName ?? localPeer?.dnsLabel
        if let host { info.addArrangedSubview(label(host, size: 13, weight: .semibold)) }
        if let ip = monitor.peers.localIP {
          fill(line([label(ip, size: 11, numeric: true), space(), copyButton(ip)]), in: info)
        }
        fill(boxed(info), in: choiceList)
      }
      let sorted = monitor.sortedPeers, selected = monitor.peerID
      if sorted.isEmpty { choiceList.addArrangedSubview(label(monitor.peerStatus)) }
      let offline = sorted.filter { monitor.peers.items[$0]?.Online == false }
      let active = sorted.filter { monitor.peers.items[$0]?.Online != false }
      let names = Dictionary(grouping: monitor.peers.items.values, by: { $0.HostName?.lowercased() ?? "" })
      for id in active + offline {
        guard let peer = monitor.peers.items[id] else { continue }
        if id == offline.first {
          let toggle = FlatButton(localized("Offline devices (%ld)", offline.count),
            symbol: showOffline ? "chevron.down" : "chevron.right") { [weak self] in
              self?.showOffline.toggle()
              self?.refresh()
            }
          fill(toggle, in: choiceList)
          if !showOffline { break }
        }
        let group = column(4)
        let sameName = names[peer.HostName?.lowercased() ?? ""]?.count ?? 0
        let peerTitle = sameName > 1 || peer.HostName == localPeer?.HostName
          ? peer.dnsLabel ?? peer.HostName : peer.HostName ?? peer.dnsLabel
        let note = [localized("Show peer in overview"), peer.ID.map { "ID · " + $0 }].compactMap { $0 }.joined(separator: "\n")
        let title = FlatButton(peerTitle ?? peer.TailscaleIPs?.first ?? localized("Unknown peer"), symbol: selected == id ? "checkmark.circle.fill" : "circle",
          help: note) { [weak self] in self?.monitor.selectPeer(id) }
        let probe = FlatButton(localized("Test"), symbol: "wave.3.right") { [weak self] in self?.monitor.probe(id) }
        probe.isEnabled = peer.Online != false && monitor.probingPeer == nil
        fill(line([title, space(), label(peer.Online.map { localized($0 ? "Online" : "Offline") } ?? "—", size: 10), probe]), in: group)
        if let ip = peer.TailscaleIPs?.first { fill(line([label(ip, size: 11, numeric: true), space(), copyButton(ip)]), in: group) }
        if let dns = peer.DNSName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !dns.isEmpty {
          fill(line([label(dns, size: 11), space(), copyButton(dns)]), in: group)
        }
        if peer.Online == false, let seen = peer.lastSeenDate {
          group.addArrangedSubview(label(localized("Last seen %@", seen.formatted(date: .abbreviated, time: .shortened)), size: 10))
        }
        if let routes = peer.PrimaryRoutes, !routes.isEmpty { fill(label(routes.joined(separator: ", "), size: 11), in: group) }
        let result = monitor.probeResults[id]
        let caption = monitor.probingPeer == id ? localized("Probing…") : monitor.failedProbes.contains(id) ? localized("Probe failed")
          : result.map { [$0.displayRoute, $0.latency, $0.time.formatted(date: .omitted, time: .standard)].joined(separator: "  ·  ") } ?? localized("Awaiting probe")
        if peer.Online != false { group.addArrangedSubview(heading(caption)) }
        fill(boxed(group), in: choiceList)
      }
    default: break
    }
  }
  private func copyButton(_ value: String) -> NSButton {
    FlatButton("", symbol: "doc.on.doc", help: localized("Copy") + " " + value) { [weak self] in
      let pb = NSPasteboard.general
      pb.clearContents()
      if pb.setString(value, forType: .string) { self?.tell(localized("Copied")) }
    }
  }
  private func buildSettings() {
    let appearance = column(7)
    func choices(_ title: String, _ key: String, _ items: [(String, String)]) {
      let track = SegmentTrack(equal: true)
      appearance.addArrangedSubview(heading(localized(title)))
      fill(track, in: appearance)
      updatePreferenceTrack(track, items: items, key: key)
    }
    choices("Appearance", "panelAppearance", [("system", "System"), ("light", "Light"), ("dark", "Dark")])
    choices("Accent", "panelAccent", [("system", "System"), ("emerald", "Emerald"), ("peach", "Peach"), ("indigo", "Indigo")])
    choices("Menu bar", "menuStyle", [("dual", "Upload / download"), ("node", "Node and latency"), ("icon", "Icon")])
    choices("Peer probe", "probeCadence", [("5", "5 min"), ("15", "15 min"), ("manual", "Manual")])
    fill(boxed(appearance), in: body)
    let options = column(4)
    for (key, title) in [("dimIdle", "Dim idle speeds"), ("hoverFreeze", "Freeze list on hover"),
      ("keepClosed", "Keep closed connections for 45 s"), ("mergeApps", "Group processes by app"),
      ("hideIdle", "Only show the icon when idle"), ("mergePeers", "Include standalone Tailscale (estimate)")] {
      let box = NSButton(checkboxWithTitle: localized(title), target: self, action: #selector(togglePreference(_:)))
      box.identifier = .init(key)
      let initial = key != "hideIdle" && key != "mergePeers"
      box.state = (defaults.object(forKey: key) as? Bool ?? initial) ? .on : .off
      options.addArrangedSubview(box)
    }
    let login = NSButton(checkboxWithTitle: localized("Launch at login"), target: self, action: #selector(toggleLogin(_:)))
    let loginState = SMAppService.mainApp.status
    login.state = loginState == .enabled ? .on : loginState == .requiresApproval ? .mixed : .off
    options.addArrangedSubview(login)
    fill(boxed(options), in: body)
    let api = column(6)
    api.addArrangedSubview(heading("Clash API"))
    api.addArrangedSubview(apiState)
    let port = NSTextField(string: String(monitor.port))
    let secret = NSSecureTextField(string: monitor.key)
    let http = UserDefaults.standard.integer(forKey: "httpProxyPort")
    let proxy = NSTextField(string: http == 0 ? "" : String(http))
    proxy.placeholderString = localized("Automatic")
    portField = port
    secretField = secret
    proxyField = proxy
    for (title, field) in [
      (localized("Local Clash API port"), port), (localized("API secret (Keychain)"), secret),
      (localized("Local HTTP proxy port"), proxy),
    ] {
      let f = label(title)
      f.widthAnchor.constraint(equalToConstant: 165).isActive = true
      field.setAccessibilityLabel(title)
      fill(line([f, field]), in: api)
    }
    api.addArrangedSubview(
      FlatButton(localized("Save"), symbol: "checkmark") { [weak self] in self?.saveSettings() })
    fill(boxed(api), in: body)
  }
  private func updatePreferenceTrack(_ track: SegmentTrack, items: [(String, String)], key: String) {
    track.update(items.map { ($0.0, localized($0.1)) }, selected: defaults.string(forKey: key) ?? items[0].0) {
      [weak self, weak track] choice in
      guard let self, let track else { return }
      self.defaults.set(choice, forKey: key)
      self.applyAppearance()
      self.updatePreferenceTrack(track, items: items, key: key)
      self.monitor.onChange(.all)
    }
  }
  @objc private func togglePreference(_ box: NSButton) {
    guard let key = box.identifier?.rawValue else { return }
    if key == "mergePeers" { monitor.setMerged(box.state == .on); return }
    defaults.set(box.state == .on, forKey: key)
    monitor.onChange(.all)
  }
  @objc private func toggleLogin(_ box: NSButton) {
    do {
      if box.state == .on { try SMAppService.mainApp.register() }
      else { try SMAppService.mainApp.unregister() }
    } catch { tell(error.localizedDescription) }
    let state = SMAppService.mainApp.status
    box.state = state == .enabled ? .on : state == .requiresApproval ? .mixed : .off
    if state == .requiresApproval { tell(localized("Allow Hopiris in Login Items")) }
  }
  private func saveSettings() {
    guard let portField, let secretField, let proxyField else { return }
    let input = proxyField.stringValue.trimmingCharacters(in: .whitespaces)
    guard let port = Int(portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(port),
      input.isEmpty || (Int(input).map { (1...65535).contains($0) } ?? false)
    else {
      tell(localized("Enter a port from 1 to 65535."))
      return
    }
    let secret = secretField.stringValue
    let changed = port != monitor.port || secret != monitor.key
    if secret != monitor.key && !AccessKey.save(secret) {
      tell(localized("Could not save to Keychain."))
      return
    }
    monitor.port = port
    monitor.key = secret
    let defaults = UserDefaults.standard
    defaults.set(port, forKey: "port")
    defaults.set(Int(input) ?? 0, forKey: "httpProxyPort")
    if changed { monitor.start() }
    tell(localized("Saved"))
  }
  private func tell(_ text: String) {
    feedbackWork?.cancel()
    feedback = text
    refresh()
    let work = DispatchWorkItem { [weak self] in
      self?.feedback = nil
      self?.refresh()
    }
    feedbackWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
  }
  private func copyProxy() {
    guard let proxy = monitor.terminalProxy else {
      navigate(.settings)
      tell(localized("Enter the HTTP or mixed inbound port to copy the command."))
      proxyField?.selectText(nil)
      return
    }
    let pb = NSPasteboard.general
    pb.clearContents()
    if pb.setString(proxy.command, forType: .string) { tell(localized("Proxy command copied")) }
  }
}
