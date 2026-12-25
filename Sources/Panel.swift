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
  static let tileText = pair(0x606875, 0xb9bec9)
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
  var paint: NSColor { didSet { if paint != oldValue { needsDisplay = true } } }
  let radius: CGFloat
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
  private let thumb = NSView()
  private weak var selectedButton: FlatButton?
  private var shouldSlide = false
  private var previous: [String] = []
  init(equal: Bool = false) {
    super.init(Ink.tint.withAlphaComponent(0.72), 10)
    wantsLayer = true
    thumb.wantsLayer = true
    thumb.layer?.cornerRadius = 8
    thumb.setAccessibilityElement(false)
    addSubview(thumb)
    if equal { buttons.distribution = .fillEqually }
    pin(buttons, to: self, x: 2, y: 1)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    buttons.layoutSubtreeIfNeeded()
    guard let selectedButton, !selectedButton.bounds.isEmpty else { thumb.isHidden = true; return }
    let frame = selectedButton.convert(selectedButton.bounds, to: self).insetBy(dx: 1, dy: 1)
    let animate = shouldSlide && !thumb.isHidden && !thumb.frame.isEmpty && window != nil
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    shouldSlide = false
    thumb.isHidden = false
    effectiveAppearance.performAsCurrentDrawingAppearance {
      thumb.layer?.backgroundColor = Ink.accent.withAlphaComponent(0.34).cgColor
    }
    guard thumb.frame != frame, let layer = thumb.layer else { return }
    let from = layer.presentation()?.frame ?? thumb.frame
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    thumb.frame = frame
    if animate {
      let position = CABasicAnimation(keyPath: "position.x")
      position.fromValue = layer.position.x + from.midX - frame.midX
      position.toValue = layer.position.x
      let width = CABasicAnimation(keyPath: "bounds.size.width")
      width.fromValue = from.width
      width.toValue = frame.width
      let change = CAAnimationGroup()
      change.animations = [position, width]
      change.duration = 0.22
      change.timingFunction = CAMediaTimingFunction(name: .easeOut)
      layer.add(change, forKey: "selection")
    } else { layer.removeAnimation(forKey: "selection") }
    CATransaction.commit()
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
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
        if showTags {
          b.lineBreakMode = .byTruncatingTail
          b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        buttons.addArrangedSubview(b)
      }
    }
    var next: FlatButton?
    for (view, item) in zip(buttons.arrangedSubviews, items) {
      let b = view as! FlatButton
      if b.title != item.1 {
        b.title = item.1
        b.setAccessibilityLabel(item.1)
      }
      b.run = { pick(item.0) }
      if item.0 == selected { next = b }
      b.setAccessibilityValue(item.0 == selected ? localized("Selected") : nil)
      b.isEnabled = enabled && !unavailable.contains(item.0)
      b.toolTip =
        unavailable.contains(item.0)
        ? localized("This mode is unavailable in the active profile") : (showTags ? item.0 : nil)
    }
    if selectedButton !== next {
      shouldSlide = selectedButton != nil
      selectedButton = next
      needsLayout = true
    }
  }
}
private final class Sparkline: NSView {
  private let upload = (line: CAShapeLayer(), area: CAShapeLayer())
  private let download = (line: CAShapeLayer(), area: CAShapeLayer())
  private let fade = CAGradientLayer()
  private var previous: (time: Double, peak: Double)?
  var samples: [(TimeInterval, Rate)] = [] {
    didSet { if samples.last?.0 != oldValue.last?.0 { needsDisplay = true } }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    fade.colors = [0.0, 0.6, 1.0, 1.0].map { NSColor.black.withAlphaComponent($0).cgColor }
    fade.locations = [0, 0.18, 0.74, 1]
    fade.startPoint = .zero
    fade.endPoint = CGPoint(x: 1, y: 0)
    layer?.mask = fade
    for (line, area) in [upload, download] {
      line.lineWidth = 1.1
      line.lineCap = .round
      line.lineJoin = .round
      line.fillColor = nil
      area.opacity = 0.15
      layer?.addSublayer(area)
      layer?.addSublayer(line)
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    fade.frame = bounds
    guard let end = samples.last?.0, let prior = samples.dropLast().last else {
      previous = nil
      for shape in [upload.line, upload.area, download.line, download.area] {
        shape.removeAnimation(forKey: "flow")
        shape.path = nil
      }
      return
    }
    // Use one scale for both directions. Don't magnify idle traffic to full height.
    let peak = samples.reduce(1000.0) { max($0, $1.1.up, $1.1.down) }
    let animate = previous?.time == prior.0 && window?.isVisible == true
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      && samples.contains { $0.1 != prior.1 }
    for (trace, color, direction) in [(upload, Ink.purple, 1.0), (download, Ink.green, -1.0)] {
      trace.line.strokeColor = color.cgColor
      trace.area.fillColor = color.cgColor
      let next = paths(end, peak: peak, direction: direction)
      let from = animate ? previous.map { paths($0.time, peak: $0.peak, direction: direction) } : nil
      for (shape, path, start) in [(trace.line, next.line, from?.line), (trace.area, next.area, from?.area)] {
        shape.frame = bounds
        shape.contentsScale = layer?.contentsScale ?? 2
        shape.path = path
        if let start {
          let slide = CABasicAnimation(keyPath: "path")
          slide.fromValue = start
          slide.toValue = path
          slide.duration = min(1, end - prior.0)
          slide.timingFunction = CAMediaTimingFunction(name: .linear)
          shape.add(slide, forKey: "flow")
        } else if previous?.time != end { shape.removeAnimation(forKey: "flow") }
      }
    }
    previous = (end, peak)
  }

  private func paths(_ end: Double, peak: Double, direction: CGFloat) -> (line: CGPath, area: CGPath) {
    let line = CGMutablePath()
    let baseline = bounds.midY + 1.25 * direction
    var last = CGPoint.zero
    for (i, (t, rate)) in samples.enumerated() {
      let value = direction > 0 ? rate.up : rate.down
      // Start the incoming sample at the previous tip so both paths have the same point count.
      let point = t > end ? last : CGPoint(
        x: (1 - (end - t) / 60) * (bounds.width - 3),
        y: baseline + direction * max(0, value) / peak * (bounds.midY - 2.75))
      if i == 0 { line.move(to: point) }
      else {
        let middle = CGPoint(x: (last.x + point.x) / 2, y: (last.y + point.y) / 2)
        line.addQuadCurve(to: middle, control: last)
      }
      last = point
    }
    line.addLine(to: last)
    let area = CGMutablePath()
    area.addPath(line)
    area.addLine(to: CGPoint(x: last.x, y: baseline))
    area.addLine(to: CGPoint(x: line.boundingBox.minX, y: baseline))
    area.closeSubpath()
    return (line, area)
  }
}

@MainActor private final class DataRow {
  let button = FlatButton(), glyph = NSImageView(), name = label(""),
    hint = label("", size: 10.5)
  let value = label(""), metric = label("", size: 11, numeric: true)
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
    for (f, text) in [(name, title), (self.hint, hint), (self.value, value), (self.metric, metric)] {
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

// Copy controls stay separate from the card's selection target, including for keyboard users.
@MainActor private final class AddressActions {
  let ip = FlatButton("IP", symbol: "doc.on.doc"), dns = FlatButton("DNS"), ssh = FlatButton("SSH", symbol: "terminal")
  lazy var view = line([ip, dns, ssh], gap: 4)
  let copy: (String) -> Void
  init(copy: @escaping (String) -> Void) {
    self.copy = copy
    ip.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
    ip.imagePosition = .imageTrailing
    ip.lineBreakMode = .byTruncatingMiddle
    ip.symbolConfiguration = .init(pointSize: 9, weight: .regular)
    ip.contentTintColor = Ink.tileText
    ip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for b in [dns, ssh] {
      b.font = .systemFont(ofSize: 10, weight: .semibold)
      b.contentTintColor = Ink.tileText
    }
  }
  func update(ip address: String?, dns name: String?, showSSH: Bool = false) {
    ip.title = address ?? ""
    let command = showSSH ? address.flatMap { isIPAddress($0) ? "ssh " + $0 : nil } : nil
    for (button, value) in [(ip, address), (dns, name), (ssh, command)] {
      button.isHidden = value?.isEmpty != false
      button.toolTip = value.map { localized("Copy") + " " + $0 }
      button.setAccessibilityLabel(button.toolTip)
      button.run = value.map { value in { [copy] in copy(value) } }
    }
  }
}

private class InteractiveTile: NSView {
  let button = FlatButton()
  var tone: NSColor? { didSet { if tone != oldValue { needsDisplay = true } } }
  var dim = false { didSet { if dim != oldValue { needsDisplay = true } } }

  init() {
    super.init(frame: .zero)
    pin(button, to: self)
  }
  required init?(coder: NSCoder) { fatalError() }

  // The copy control and the card action are independent mouse and keyboard targets.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    return hit as? NSButton ?? button
  }
  override func draw(_ dirtyRect: NSRect) {
    let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.6, dy: 0.6), xRadius: 13, yRadius: 13)
    (dim ? Ink.tile.withAlphaComponent(0.34) : Ink.tile).setFill()
    path.fill()
    if let tone {
      NSGradient(starting: tone.withAlphaComponent(0.24), ending: tone.withAlphaComponent(0.06))?.draw(in: path, angle: -30)
    }
    (tone?.withAlphaComponent(0.4) ?? Ink.hair).setStroke()
    if dim { path.setLineDash([3, 2], count: 2, phase: 0) }
    path.lineWidth = 0.75
    path.stroke()
  }
}

private final class FileButton: FlatButton {
  let primary: Bool
  init(_ key: String, symbol: String? = nil, primary: Bool = false, action: (() -> Void)? = nil) {
    self.primary = primary
    super.init(localized(key), symbol: symbol, action: action)
    font = .systemFont(ofSize: 11.5, weight: .semibold)
    imageHugsTitle = true
    if primary { contentTintColor = .white }
    setContentCompressionResistancePriority(.required, for: .horizontal)
    setContentHuggingPriority(.required, for: .horizontal)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var intrinsicContentSize: NSSize {
    let size = super.intrinsicContentSize
    return NSSize(width: size.width + 10, height: max(26, size.height))
  }
  override func draw(_ dirtyRect: NSRect) {
    let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
    (primary ? Ink.accent.withAlphaComponent(isEnabled ? 0.85 : 0.32)
      : NSColor.labelColor.withAlphaComponent(0.06)).setFill()
    shape.fill()
    Ink.hair.setStroke()
    shape.stroke()
    super.draw(dirtyRect)
  }
}

private final class FinderButton: FlatButton {
  func setFiles(_ files: [URL]) {
    isHidden = files.isEmpty
    toolTip = files.isEmpty ? nil : files.map(\.path).joined(separator: "\n")
    run = files.isEmpty ? nil : { NSWorkspace.shared.activateFileViewerSelecting(files) }
  }
}

private final class InboxRow: Surface {
  let file: InboxFile
  let content = column(6)
  let status = label("", size: 10.5, weight: .medium)
  let save = FileButton("Save to Mac", primary: true), saveAs = FlatButton(localized("Save As"))
  let reveal = FinderButton(localized("Finder"), symbol: "folder")
  let remove = FlatButton(symbol: "trash", help: localized("Delete"))

  init(_ file: InboxFile) {
    self.file = file
    super.init(Ink.tile, 11)
    let title = label(file.name, size: 12.5, weight: .semibold)
    title.maximumNumberOfLines = 0
    title.cell?.usesSingleLineMode = false
    title.lineBreakMode = .byCharWrapping
    title.toolTip = file.name
    title.setContentHuggingPriority(.init(1), for: .horizontal)
    let style: (String, NSColor)
    switch (file.name as NSString).pathExtension.lowercased() {
    case "csv", "tsv", "xls", "xlsx", "numbers": style = ("tablecells", Ink.green)
    case "png", "gif", "jpg", "jpeg", "heic", "webp": style = ("photo", Ink.purple)
    case "txt", "md", "pdf", "doc", "docx", "pages": style = ("doc.text", Ink.accent)
    case "zip", "gz", "tar", "7z": style = ("doc.zipper", Ink.warning)
    default: style = ("doc", Ink.purple)
    }
    let icon = Surface(style.1.withAlphaComponent(0.13), 6)
    pin(symbol(style.0, 14, color: style.1), to: icon, x: 6, y: 4)
    icon.heightAnchor.constraint(equalToConstant: 28).isActive = true
    remove.contentTintColor = Ink.muted
    remove.setAccessibilityLabel(localized("Delete") + " · " + file.name)
    fill(line([icon, title, remove], gap: 8), in: content)

    var details = [file.sender, file.size >= 0 ? ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file) : nil]
    if file.modified > 0 && file.modified < 253402300800 {
      let date = Date(timeIntervalSince1970: Double(file.modified))
      details.append(date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened))
    }
    let info = label(details.compactMap { $0 }.joined(separator: " · "), size: 10.5)
    info.textColor = Ink.tileText
    info.toolTip = info.stringValue
    info.setContentHuggingPriority(.init(1), for: .horizontal)
    status.setContentCompressionResistancePriority(.required, for: .horizontal)
    for b in [save, saveAs, reveal] {
      b.setAccessibilityLabel(b.title + " · " + file.name)
      b.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    reveal.contentTintColor = Ink.tileText
    let controls = line([info, status, reveal, saveAs, save], gap: 5)
    controls.heightAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
    fill(controls, in: content)
    pin(content, to: self, x: 10, y: 9)
  }
  required init?(coder: NSCoder) { fatalError() }

  func update(saved: URL?, busy: Bool) {
    let incoming = file.received != nil
    remove.isHidden = incoming
    saveAs.isHidden = incoming
    save.isHidden = incoming || saved != nil
    reveal.setFiles(incoming ? [] : saved.map { [$0] } ?? [])
    for b in [save, saveAs, remove] { b.isEnabled = !busy }
    status.isHidden = !incoming && saved == nil
    if let saved {
      status.textColor = Ink.green
      status.stringValue = localized("Saved")
      status.toolTip = saved.path
    }
  }
}

private final class PeerCard: InteractiveTile {
  let probe = FlatButton(symbol: "arrow.clockwise")
  let send = FileButton("Send", symbol: "paperplane")
  let content = column(4)
  var peerID: String?
  var drop: (([URL]) -> Void)?
  private var dropTarget: String?
  private let name = label("", size: 13, weight: .semibold), glyph = symbol("network", 14)
  private let pinned = TileBadge(), subnet = label("", size: 10, weight: .medium)
  private let dns = label("", size: 10), note = label("", size: 10)
  private let network = line(gap: 5), details = line(), actions: AddressActions
  init(copy: @escaping (String) -> Void) {
    actions = AddressActions(copy: copy)
    super.init()
    pinned.stringValue = localized("Overview")
    probe.imagePosition = .imageLeading
    probe.imageHugsTitle = true
    probe.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    probe.setContentCompressionResistancePriority(.init(760), for: .horizontal)
    dns.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
    name.lineBreakMode = .byTruncatingMiddle
    registerForDraggedTypes([.fileURL])
    fill(line([glyph, name, pinned, space(), send], gap: 6), in: content)
    for view in [actions.view, space(), probe] { network.addArrangedSubview(view) }
    for view in [subnet, space(), note] { details.addArrangedSubview(view) }
    fill(network, in: content)
    fill(dns, in: content)
    fill(details, in: content)
    pin(content, to: self, x: 10, y: 8)
    dns.textColor = Ink.tileText
    subnet.textColor = Ink.tileText
    note.textColor = Ink.muted
  }
  required init?(coder: NSCoder) { fatalError() }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard drop != nil, send.isEnabled, sender.draggingSourceOperationMask.contains(.copy) else { return [] }
    dropTarget = peerID
    needsDisplay = true
    return .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) {
    dropTarget = nil
    needsDisplay = true
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    defer { draggingExited(sender) }
    guard let dropTarget, dropTarget == peerID, let drop, send.isEnabled,
      let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
    DispatchQueue.main.async { drop(urls) }
    return true
  }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if let dropTarget, dropTarget == peerID {
      Ink.accent.setStroke()
      let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 13, yRadius: 13)
      path.lineWidth = 2
      path.stroke()
    }
  }
  func update(_ peer: PeerInfo, id: String, title: String, selected: Bool, sample: ProbeResult?,
    sampledAt: Date?, probing: Bool, canProbe: Bool) {
    if peerID != id { draggingExited(nil) }
    peerID = id
    let offline = peer.Online == false
    dim = offline
    tone = selected && !offline ? Ink.accent : nil
    name.stringValue = title
    name.toolTip = title
    name.textColor = offline ? Ink.muted : .labelColor
    button.setAccessibilityLabel(title)
    button.setAccessibilityValue(selected ? localized("Overview") : nil)
    button.toolTip = [localized("Show peer in overview"), peer.ID].compactMap { $0 }.joined(separator: "\n")
    glyph.image = NSImage(systemSymbolName: peer.deviceSymbol, accessibilityDescription: nil)
    glyph.contentTintColor = name.textColor
    pinned.tint = Ink.accent
    pinned.isHidden = !selected
    let routes = peer.PrimaryRoutes?.joined(separator: ", ") ?? ""
    let lastSeen = peer.lastSeenDate.map { localized("Last seen %@", $0.formatted(date: .abbreviated, time: .shortened)) }
    subnet.stringValue = offline ? lastSeen ?? localized("Offline")
      : routes.isEmpty ? "" : localized("Subnet") + "  " + routes
    subnet.toolTip = subnet.stringValue
    subnet.isHidden = subnet.stringValue.isEmpty
    let address = peer.TailscaleIPs?.first, hostname = peer.tailDNS
    dns.stringValue = hostname ?? ""
    dns.toolTip = hostname
    dns.isHidden = (offline && !selected) || dns.stringValue.isEmpty
    actions.update(ip: address, dns: hostname, showSSH: selected && !offline)
    network.isHidden = offline && (!selected || (address == nil && hostname == nil))
    probe.isHidden = offline
    probe.isEnabled = canProbe
    let result = sample.map { $0.displayRoute + " · " + $0.latency }
    probe.title = probing ? localized("Probing…") : result ?? localized(sampledAt == nil ? "Probe" : "Probe failed")
    let warning = sample?.isDERP == true || (sampledAt != nil && sample == nil)
    probe.contentTintColor = probing ? Ink.accent : warning ? Ink.warning : Ink.tileText
    probe.toolTip = localized("Peer probe")
    probe.setAccessibilityLabel([title, localized("Peer probe"), probe.title].joined(separator: " · "))
    note.stringValue = sampledAt.map { localized("Last probe %@", $0.formatted(date: .omitted, time: .standard)) }
      ?? localized("Awaiting probe")
    note.isHidden = !selected || offline
    details.isHidden = subnet.isHidden && note.isHidden
  }
}

private final class NodeRow: NSTableRowView {
  let row: DataRow, compact: Bool
  init(compact: Bool) {
    self.compact = compact
    row = DataRow(compact: compact)
    super.init(frame: .zero)
    pin(boxed(row.button, inset: 3), to: self, y: 1.5)
  }
  required init?(coder: NSCoder) { fatalError() }
}

extension Connection {
  func rowIdentity(mergeApps: Bool, remote: Bool = false) -> (title: String, subtitle: String, symbol: String) {
    let destination = host
    if let client = metadata.clientName(mergeBundle: mergeApps) {
      return (client, destination, metadata.appBundlePath == nil ? "terminal" : "app")
    }
    if remote, let ip = metadata.sourceIP, !ip.isEmpty { return (ip, destination, "network") }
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

private final class ConnectionRow: NSTableRowView {
  let button = FlatButton()
  private let icon = NSImageView(), client = label("", size: 12, weight: .semibold)
  private let subtitle = label("", size: 10.5), exit = label("", size: 11, weight: .medium)
  private let rate = label("", size: 10, numeric: true)
  private static let icons: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 160
    return cache
  }()
  init() {
    super.init(frame: .zero)
    button.frame = bounds
    button.autoresizingMask = [.width, .height]
    addSubview(button)
    for v in [icon, client, subtitle, exit, rate] { button.addSubview(v) }
    subtitle.textColor = Ink.muted
    rate.textColor = Ink.muted
    icon.imageScaling = .scaleProportionallyUpOrDown
  }
  override func layout() {
    super.layout()
    let bounds = button.bounds.insetBy(dx: 4, dy: 0)
    icon.frame = NSRect(x: bounds.minX, y: round(bounds.midY - 10.5), width: 21, height: 21)
    func naturalSize(_ field: NSTextField) -> NSSize {
      let alignmentRect = NSRect(origin: .zero, size: field.intrinsicContentSize)
      return field.frame(forAlignmentRect: alignmentRect).size
    }
    let rightWidth = min(floor(button.bounds.width * 0.34),
      max(naturalSize(exit).width, rate.isHidden ? 0 : naturalSize(rate).width))
    func place(_ title: NSTextField, _ sub: NSTextField, x: CGFloat, width: CGFloat, trailing: Bool) {
      let top = naturalSize(title), bottom = sub.isHidden ? .zero : naturalSize(sub)
      let y = floor(bounds.midY - (top.height + bottom.height) / 2)
      func frame(_ size: NSSize, at y: CGFloat) -> NSRect {
        let w = trailing ? min(width, size.width) : width
        return NSRect(x: trailing ? x + width - w : x, y: y, width: w, height: size.height)
      }
      title.frame = frame(top, at: button.isFlipped ? y : y + bottom.height)
      if !sub.isHidden { sub.frame = frame(bottom, at: button.isFlipped ? y + top.height : y) }
    }
    let left = icon.frame.maxX + 6, right = bounds.maxX - rightWidth
    place(client, subtitle, x: left, width: max(0, right - 6 - left), trailing: false)
    place(exit, rate, x: right, width: rightWidth, trailing: true)
  }
  required init?(coder: NSCoder) { fatalError() }
  func show(_ title: String, subtitle: String, outbound: String, speed: String = "",
    bundle: String? = nil, fallback: String, warn: Bool = false, help: String,
    action: @escaping () -> Void) {
    if client.stringValue != title { client.stringValue = title }
    if self.subtitle.stringValue != subtitle { self.subtitle.stringValue = subtitle }
    if exit.stringValue != outbound { exit.stringValue = outbound }
    self.subtitle.isHidden = subtitle.isEmpty
    rate.isHidden = speed.isEmpty
    exit.textColor = warn ? Ink.warning : .secondaryLabelColor
    if rate.stringValue != speed { rate.stringValue = speed }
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
    needsLayout = true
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

private final class TileBadge: NSTextField {
  var tint: NSColor? {
    didSet {
      if tint != oldValue { needsDisplay = true }
      textColor = tint ?? Ink.tileText
    }
  }
  init() {
    super.init(frame: .zero)
    isEditable = false
    isSelectable = false
    isBordered = false
    drawsBackground = false
    alignment = .center
    font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    lineBreakMode = .byTruncatingTail
    setContentHuggingPriority(.required, for: .horizontal)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var intrinsicContentSize: NSSize {
    let size = super.intrinsicContentSize
    return NSSize(width: size.width + 6, height: size.height)
  }
  override func draw(_ rect: NSRect) {
    if let tint {
      tint.withAlphaComponent(0.14).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
    super.draw(rect)
  }
}

private final class RouteTile: InteractiveTile {
  enum Style { case wide, primary, outbound, peer, compact }
  private(set) var style: Style?
  private lazy var copy = FlatButton("", symbol: "doc.on.doc", help: localized("Copy"))
  let caption = label("", size: 10, weight: .semibold), name = label("")
  let detail = label("", size: 10, numeric: true), metric = label("", size: 20, weight: .bold, numeric: true)
  let note = label("", size: 10, numeric: true), address = label("", size: 10, numeric: true)
  let bar = LatencyBar(), chevron = symbol("chevron.right", 8), route = TileBadge()
  private lazy var footer: NSStackView = {
    let stack = column(1), divider = Surface(Ink.hair)
    divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
    fill(divider, in: stack)
    fill(line([address, space(), copy], gap: 3), in: stack)
    return stack
  }()
  private var content: NSView?
  override init() {
    super.init()
    name.lineBreakMode = .byTruncatingTail
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for field in [caption, detail, note, address] { field.textColor = Ink.tileText }
    metric.setContentCompressionResistancePriority(.required, for: .horizontal)
    bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
  }
  required init?(coder: NSCoder) { fatalError() }

  func arrange(_ style: Style) {
    guard self.style != style else { return }
    self.style = style
    content?.removeFromSuperview()
    let stack = column(style == .compact ? 1 : 4)
    let primary = style == .primary || style == .wide
    name.font = .systemFont(ofSize: primary ? 17 : style == .compact ? 12 : 14, weight: .semibold)
    let root: NSStackView
    switch style {
    case .wide:
      fill(line([caption, detail, space()], gap: 5), in: stack)
      fill(name, in: stack)
      fill(bar, in: stack)
      let stats = column(2)
      stats.alignment = .trailing
      for view in [chevron, metric, note] { stats.addArrangedSubview(view) }
      stats.widthAnchor.constraint(greaterThanOrEqualToConstant: 66).isActive = true
      let separator = Surface(Ink.hair)
      separator.widthAnchor.constraint(equalToConstant: 1).isActive = true
      separator.heightAnchor.constraint(equalToConstant: 48).isActive = true
      root = line([stack, separator, stats], gap: 11)
      root.distribution = .fill
    case .primary, .outbound:
      fill(line([caption, space(), chevron]), in: stack)
      stack.addArrangedSubview(space())
      fill(name, in: stack)
      fill(bar, in: stack)
      fill(detail, in: stack)
      root = stack
    case .peer:
      fill(line([caption, space(), route], gap: 2), in: stack)
      stack.addArrangedSubview(space())
      fill(line([name, space(), metric], gap: 2), in: stack)
      fill(note, in: stack)
      fill(footer, in: stack)
      root = stack
    case .compact:
      fill(line([caption, space(), route], gap: 2), in: stack)
      fill(name, in: stack)
      root = stack
    }
    content = root
    pin(root, to: self, x: style == .wide ? 14 : primary ? 12 : 9, y: style == .compact ? 5 : 9)
  }

  func showAddress(_ ip: String?, copyAction: @escaping (String) -> Void) {
    footer.isHidden = ip == nil
    address.stringValue = ip ?? ""
    copy.toolTip = ip.map { localized("Copy") + " " + $0 }
    copy.setAccessibilityLabel(copy.toolTip)
    copy.run = ip.map { value in { copyAction(value) } }
  }

  func action(help: String, _ run: @escaping () -> Void) {
    button.toolTip = help
    toolTip = help
    button.setAccessibilityLabel([caption.stringValue, name.stringValue, help].joined(separator: " · "))
    button.run = run
  }
}

private let cardInset: CGFloat = 7
@MainActor private func boxed(_ child: NSView, inset: CGFloat = cardInset) -> NSView {
  let box = Surface(Ink.tile, 12)
  pin(child, to: box, x: inset, y: inset)
  return box
}

@MainActor final class Panel: NSViewController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
  private enum Page: Equatable {
    case home
    case group(String)
    case peers, inbox, settings, groups, connections
    case nodeInfo(String, String)

    static let tabs: [(title: String, page: Page)] = [
      ("Overview", .home), ("Connections", .connections), ("Nodes", .groups), ("Tailnet", .peers)
    ]
    var tabIndex: Int {
      let root: Page
      switch self {
      case .group, .nodeInfo: root = .groups
      case .inbox: root = .peers
      default: root = self
      }
      return Self.tabs.firstIndex { $0.page == root } ?? 0
    }
  }
  private let monitor: Monitor
  private let width: CGFloat = 404
  private var heightLimit: CGFloat = .greatestFiniteMagnitude
  private var overviewRowLimit: Int { hero.style == .wide ? 6 : 5 }
  private var trail: [Page] = [.home]
  private var currentPage: Page { trail.last! }
  private let tabs = SegmentTrack(equal: true), quick = SegmentTrack(equal: true)
  private let hero = RouteTile(), secondary = RouteTile(), tail = RouteTile()
  private let cards = line(gap: 7), side = column(6)
  private lazy var cardsHeight = cards.heightAnchor.constraint(equalToConstant: 86)
  private var heroWidth: NSLayoutConstraint?
  private var tailSource = "off"
  private weak var sourceTrack: SegmentTrack?, tailFields: NSStackView?, peerOptions: NSStackView?, mergeOption: NSButton?
  private weak var tailAddress: NSTextField?, tailSecret: NSSecureTextField?, tailTag: NSTextField?
  private var tailSecretAddress: ControllerAddress?
  private let stateLabel = label("", size: 10, weight: .medium)
  private let strip = Surface(Ink.tile, 11), choiceList = column(8)
  private lazy var localActions = AddressActions { [weak self] in self?.copyValue($0) }
  private let localName = label("", size: 12.5, weight: .semibold), clientStatus = label("", size: 10.5, numeric: true)
  private let localDot = symbol("circle.fill", 6), peerCount = TileBadge()
  private let localIcon = symbol("laptopcomputer", 14, color: .labelColor)
  private let localContent = column(4)
  private lazy var receive = FileButton("Receive Files…", symbol: "tray.and.arrow.down") { [weak self] in
    guard let self else { return }
    if self.monitor.taildrop?.api != nil { self.navigate(.inbox) }
    else { self.receiveFiles() }
  }
  private let inboxList = column(8), inboxCount = TileBadge()
  private let inboxHint = label("", size: 11)
  private lazy var saveAll = FlatButton(localized("Save All")) { [weak self] in
    guard let self, let api = self.inboxAPI else { return }
    self.monitor.startTransfer(.save(self.unsavedFiles, to: .folder(self.saveFolder)), via: .singBox(api))
  }
  private var saveFolder: URL {
    defaults.url(forKey: "taildropSaveFolder") ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
  }
  private lazy var folderButton = FlatButton("", symbol: "chevron.down") { [weak self] in self?.chooseSaveFolder() }
  private var inboxJob: Task<Void, Never>?, readJob: Task<Void, Never>?
  private var deleteJobs: [String: Task<Void, Never>] = [:]
  private var inboxAPI: TailnetAPI?, inboxFiles: [InboxFile]?
  private var inboxRows: [InboxRow] = []
  private var unsavedFiles: [InboxFile] {
    (inboxFiles ?? []).filter { $0.received == nil && monitor.savedFiles[$0] == nil }
  }
  private let resultTitle = label("", size: 11.5, weight: .semibold), resultDetail = label("", size: 11)
  private let resultError = label("", size: 11), resultTime = label("", size: 10.5, numeric: true)
  private let resultIcon = symbol("paperplane", 14), progress = NSProgressIndicator()
  private let retry = FlatButton(localized("Retry")), stop = FlatButton(symbol: "xmark")
  private let reveal = FinderButton(localized("Finder"), symbol: "folder")
  private lazy var receipt: Surface = {
    let box = Surface(.clear, 8), stack = column(3)
    resultTitle.lineBreakMode = .byTruncatingMiddle
    resultTitle.setContentCompressionResistancePriority(.init(500), for: .horizontal)
    resultDetail.setContentHuggingPriority(.init(1), for: .horizontal)
    resultDetail.lineBreakMode = .byTruncatingMiddle
    resultDetail.textColor = Ink.tileText
    resultTime.textColor = Ink.tileText
    resultTime.setContentCompressionResistancePriority(.required, for: .horizontal)
    resultError.textColor = Ink.warning
    resultError.cell?.usesSingleLineMode = false
    resultError.maximumNumberOfLines = 3
    resultError.lineBreakMode = .byWordWrapping
    stop.run = { [weak self] in self?.monitor.dismissTransfer() }
    retry.run = { [weak self] in self?.retryTransfer() }
    for b in [stop, retry, reveal] { b.setContentCompressionResistancePriority(.required, for: .horizontal) }
    retry.contentTintColor = Ink.accent
    progress.controlSize = .small
    progress.maxValue = 1
    fill(line([resultIcon, resultTitle, resultDetail, reveal, resultTime, retry, stop], gap: 5), in: stack)
    fill(resultError, in: stack)
    fill(progress, in: stack)
    pin(stack, to: box, x: 7, y: 4)
    return box
  }()
  private(set) var showingDialog = false
  private lazy var localStrip: NSView = {
    clientStatus.textColor = Ink.tileText
    let strip = Surface(Ink.tile.withAlphaComponent(0.50), 11)
    localName.lineBreakMode = .byTruncatingMiddle
    fill(line([localIcon, localName, localDot, space(), receive]), in: localContent)
    fill(line([localActions.view, space(), clientStatus], gap: 5), in: localContent)
    pin(localContent, to: strip, x: 10, y: 8)
    return strip
  }()
  private let dropHint = label(localized("Drop files to send"), size: 10.5)
  private let peerHint = label(""), onlineList = column(7), offlineList = column(7)
  private let offlineToggle = FlatButton("", symbol: "chevron.right")
  private var remoteCards: [PeerCard] = []
  private let search = NSSearchField(), pause = FlatButton("", symbol: "pause", help: localized("Pause list"))
  private let appFilter = FlatButton("", symbol: "line.3.horizontal.decrease.circle", help: localized("Filter by app"))
  private var showOffline = false
  private var frozen: (flows: [String: FlowRow], events: [CoreEvent])?
  private var expanded: Entry?, appName: String?, query = ""
  private var footer: NSView!, top: NSView!
  private var defaults: UserDefaults { monitor.defaults }
  private let secondaryHeader = line(), secondaryTitle = label("", size: 14, weight: .semibold)
  private let versionLabel = label("", size: 11)
  private let saveButton = NSButton()
  private let secondaryTest = FlatButton(
    localized("Test"), symbol: "bolt", help: localized("Test nodes in this group"))
  private let backButton = FlatButton("", symbol: "chevron.left", help: localized("Back"))
  private var displayedFilter = ""
  private let outer = column(9), modes = SegmentTrack(), filters = SegmentTrack()
  private let connection = label("●", size: 9), down = label("—", size: 12, numeric: true),
    up = label("—", size: 12, numeric: true)
  private let spark = Sparkline(), test = FlatButton(localized("Test"), symbol: "bolt")
  private let scroll = PanelScrollView(), document = Surface(.clear)
  private let body = column(8)
  private let listHeader = line(gap: 3), listTools = line(), listContents = column(4), listRows = column(4)
  private weak var outgoing: CALayer?
  private let detailFields = column(4)
  private var detailHeight: CGFloat = 0
  private lazy var detailHost: NSTableRowView = {
    let row = NSTableRowView()
    pin(boxed(detailFields), to: row)
    return row
  }()
  private lazy var listTitle = heading("")
  private lazy var allConnections = FlatButton(localized("All connections"), symbol: "chevron.right") { [weak self] in self?.navigate(.connections) }
  private lazy var listCard: NSView = {
    for view in [listTitle, space(), pause] { listHeader.addArrangedSubview(view) }
    for view in [space(), appFilter] { listTools.addArrangedSubview(view) }
    allConnections.imagePosition = .imageTrailing
    recentHint.textColor = Ink.muted
    listRows.wantsLayer = true
    fill(recentHint, in: listRows)
    for view in [listHeader, listTools, listRows, allConnections] { fill(view, in: listContents) }
    return boxed(listContents)
  }()
  private let nodeColumn = NSUserInterfaceItemIdentifier("nodes")
  private func listTable(_ id: NSUserInterfaceItemIdentifier) -> NSTableView {
    let table = NSTableView()
    let column = NSTableColumn(identifier: id)
    table.identifier = column.identifier
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.selectionHighlightStyle = .none
    table.intercellSpacing = .zero
    table.rowHeight = 34
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.delegate = self
    table.dataSource = self
    return table
  }
  private lazy var nodeList = listTable(nodeColumn)
  private lazy var nodeHeight: NSLayoutConstraint = {
    let constraint = nodeList.heightAnchor.constraint(equalToConstant: 0)
    constraint.isActive = true
    return constraint
  }()
  private let nodeHint = label("")
  private var nodeTags: [String] = [], recycledNodes: [NodeRow] = []
  private lazy var recentList: NSTableView = {
    let table = listTable(.init("connections"))
    table.focusRingType = .none
    listRows.insertArrangedSubview(table, at: 0)
    table.widthAnchor.constraint(equalTo: listRows.widthAnchor).isActive = true
    return table
  }()
  private lazy var listHeight: NSLayoutConstraint = {
    let height = recentList.heightAnchor.constraint(equalToConstant: 0)
    height.isActive = true
    return height
  }()
  private var recycledRows: [ConnectionRow] = []
  private var listed: [Entry] = [], detailRow: Int?
  private let recentHint = label("", size: 11), status = label("", size: 11),
    modesFallback = label("—", size: 12)
  private var filter = "all"
  private var feedback: String?, feedbackWork: DispatchWorkItem?
  private weak var addressField: NSTextField?, secretField: NSSecureTextField?, proxyField: NSTextField?
  private var secretAddress: ControllerAddress?
  private let copyButton = FlatButton(localized("Copy proxy env"), symbol: "terminal")
  private let apiState = label("", size: 11), tailState = label("", size: 11)
  private let showAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse
  init(_ monitor: Monitor, showAlert: @escaping @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
    self.monitor = monitor
    self.showAlert = showAlert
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
    stateLabel.lineBreakMode = .byTruncatingTail
    stateLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
    top = line([mark, brand, space(), modesFallback, modes])
    fill(top, in: outer)
    fill(tabs, in: outer)
    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
      let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
      versionLabel.stringValue = localized("Hopiris %@ · Build %@", version, build)
      versionLabel.textColor = .secondaryLabelColor
    }
    saveButton.title = localized("Save")
    saveButton.bezelStyle = .rounded
    saveButton.bezelColor = Ink.accent
    saveButton.keyEquivalent = "s"
    saveButton.keyEquivalentModifierMask = .command
    saveButton.target = self
    saveButton.action = #selector(saveSettings)
    folderButton.imageHugsTitle = true
    folderButton.widthAnchor.constraint(lessThanOrEqualToConstant: 130).isActive = true
    saveAll.contentTintColor = Ink.accent
    for item in [backButton, secondaryTitle, inboxCount, space(), saveAll, versionLabel, saveButton, secondaryTest] {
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
    down.widthAnchor.constraint(greaterThanOrEqualToConstant: 74).isActive = true
    spark.widthAnchor.constraint(equalToConstant: 120).isActive = true
    spark.heightAnchor.constraint(equalToConstant: 26).isActive = true
    spark.setAccessibilityLabel(localized("60-second throughput"))
    test.toolTip = localized("Measure outbound URL latency")
    test.run = { [weak self] in self?.monitor.testExits() }
    pause.run = { [weak self] in
      guard let self else { return }
      self.frozen = self.frozen == nil ? (self.monitor.flows.rows, self.monitor.events) : nil
      self.updateList(resetScroll: false)
    }
    filters.toolTip = localized("Retains up to 100 recent warnings and errors.")
    appFilter.imagePosition = .imageLeading
    appFilter.lineBreakMode = .byTruncatingTail
    appFilter.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    appFilter.run = { [weak self] in self?.chooseApp() }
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
    scroll.wantsLayer = true
    scroll.layer?.masksToBounds = true
    scroll.contentView.wantsLayer = true
    scroll.setContentHuggingPriority(.init(1), for: .vertical)
    scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    document.setFrameSize(.init(width: width - 28, height: 1))
    fill(scroll, in: outer)
    fill(rule(), in: outer)
    copyButton.run = { [weak self] in self?.copyProxy() }
    let reload = FlatButton(
      localized("Refresh"), symbol: "arrow.clockwise",
      help: localized("Refresh panel data and peer probe")
    ) { [weak self] in
      if self?.currentPage == .inbox { self?.stopInbox() }
      self?.monitor.refreshPanel()
    }
    let settings = FlatButton(localized("Settings"), symbol: "slider.horizontal.3") { [weak self] in
      self?.navigate(.settings)
    }
    let quit = FlatButton(
      "", symbol: "power", help: localized("Quit Hopiris (the proxy keeps running)")
    ) { NSApp.terminate(nil) }
    footer = line([copyButton, reload, space(), settings, quit], gap: 2)
    fill(footer, in: outer)

    cardsHeight.isActive = true
    cards.distribution = .fill
    cards.addArrangedSubview(hero)
    hero.heightAnchor.constraint(equalTo: cards.heightAnchor).isActive = true
    side.distribution = .fillEqually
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
    let forward = tab ? page.tabIndex > currentPage.tabIndex : page != .home
    if tab || page == .home { trail = [.home] }
    if page != .home { trail.append(page) }
    switchPage(offset: forward ? 64 : -64)
  }
  @discardableResult func goBack() -> Bool {
    guard trail.count > 1 else { return false }
    trail.removeLast()
    switchPage(offset: -64)
    return true
  }
  func showPeers() { navigate(.peers, tab: true) }

  func resetNavigation() {
    feedbackWork?.cancel()
    feedback = nil
    frozen = nil
    expanded = nil
    clearConnections()
    displayedFilter = ""
    if currentPage != .home {
      trail = [.home]
      buildPage()
    }
    recycledRows.removeAll()
    recycledNodes.removeAll()
    trimPeerCards(to: 0)
  }
  private func transition(in target: NSView, offset: CGFloat, update: () -> Void) {
    outgoing?.removeFromSuperlayer()
    guard view.window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      let layer = target.layer else { update(); return }

    let visible = target.visibleRect.intersection(target.bounds)
    var old: CALayer?
    if offset != 0, !visible.isEmpty, visible.width > 0, visible.height > 0,
      let bitmap = target.bitmapImageRepForCachingDisplay(in: visible) {
      target.cacheDisplay(in: visible, to: bitmap)
      let snapshot = CALayer()
      snapshot.frame = target.convert(visible, to: scroll)
      snapshot.contents = bitmap.cgImage
      old = snapshot
    }
    update()

    func slide(_ layer: CALayer, from x: CGFloat, to endX: CGFloat, opacity: (Float, Float)) {
      let move = CABasicAnimation(keyPath: "transform.translation.x")
      move.fromValue = x
      move.toValue = endX
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = opacity.0
      fade.toValue = opacity.1
      let group = CAAnimationGroup()
      group.animations = [move, fade]
      group.duration = 0.22
      group.timingFunction = CAMediaTimingFunction(name: .easeOut)
      layer.add(group, forKey: "listChange")
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let old {
      scroll.layer?.addSublayer(old)
      outgoing = old
      old.opacity = 0
      CATransaction.setCompletionBlock { [weak old] in old?.removeFromSuperlayer() }
      slide(old, from: 0, to: -offset, opacity: (1, 0))
    }
    slide(layer, from: offset, to: 0, opacity: (0.38, 1))
    CATransaction.commit()
  }
  private func switchPage(offset: CGFloat) {
    feedbackWork?.cancel()
    feedback = nil
    transition(in: scroll.contentView, offset: offset) {
      buildPage()
      refresh()
      scrollToTop()
      view.window?.makeFirstResponder(nil)
    }
  }
  func prepareToShow(availableHeight: CGFloat) {
    heightLimit = availableHeight
    if let feedback { tell(feedback) }
    sizeDocument()
  }
  private func scrollToTop() {
    scroll.contentView.scroll(to: .zero)
    scroll.reflectScrolledClipView(scroll.contentView)
  }
  private func buildPage() {
    monitor.peerListVisible = currentPage == .peers
    if currentPage != .inbox { stopInbox() }
    let listing = currentPage == .home || currentPage == .connections
    if !listing || listCard.superview !== body { clear(body) }
    if !listing { clearConnections() }
    displayedFilter = ""
    frozen = nil
    expanded = nil
    query = ""
    search.stringValue = ""
    let settings = currentPage == .settings
    secondaryTitle.toolTip = nil
    let details: Bool
    if case .nodeInfo = currentPage { details = true } else { details = false }
    let isGroup: Bool
    if case .group = currentPage { isGroup = true } else { isGroup = false }
    if !isGroup && currentPage != .groups && !nodeTags.isEmpty {
      nodeTags.removeAll()
      nodeList.reloadData()
    }
    top.isHidden = settings || details
    tabs.isHidden = settings || details
    secondaryHeader.isHidden = !(settings || details || isGroup || currentPage == .inbox)
    versionLabel.isHidden = !settings || versionLabel.stringValue.isEmpty
    saveButton.isHidden = !settings
    secondaryTest.isHidden = !isGroup
    inboxCount.isHidden = true
    saveAll.isHidden = true
    footer.isHidden = settings
    switch currentPage {
    case .home, .connections: buildConnections()
    case .group, .groups:
      if case .group(let name) = currentPage {
        secondaryTitle.stringValue = name
        addSearch("Search nodes")
      }
      fill(nodeList, in: body)
      fill(nodeHint, in: body)
    case .inbox:
      secondaryTitle.stringValue = localized("Taildrop inbox")
      secondaryTitle.toolTip = localName.stringValue
      let folder = label(localized("Save to"), size: 11)
      let keep = label(localized("Originals stay in inbox"), size: 10.5)
      folder.textColor = Ink.tileText
      keep.textColor = Ink.tileText
      folderButton.imagePosition = .imageTrailing
      folderButton.lineBreakMode = .byTruncatingMiddle
      updateFolder()
      fill(line([folder, folderButton, space(), keep], gap: 4), in: body)
      inboxHint.textColor = Ink.muted
      fill(inboxHint, in: body)
      fill(inboxList, in: body)
    case .peers:
      if choiceList.arrangedSubviews.isEmpty {
        offlineToggle.imagePosition = .imageLeading
        offlineToggle.run = { [weak self] in
          self?.showOffline.toggle()
          self?.updateList(resetScroll: false)
        }
        peerCount.tint = Ink.tileText
        offlineToggle.contentTintColor = Ink.muted
        dropHint.textColor = Ink.muted
        let section = line([heading(localized("Peers")), peerCount, space(), dropHint], gap: 5)
        for v in [localStrip, section, peerHint, onlineList] { fill(v, in: choiceList) }
        choiceList.addArrangedSubview(offlineToggle)
        fill(offlineList, in: choiceList)
      }
      fill(choiceList, in: body)
    case .nodeInfo(let group, let tag):
      secondaryTitle.stringValue = tag
      fill(boxed(fieldsView([(localized("Outbound path"), group + " → " + tag),
        (localized("Latency"), monitor.proxies[tag]?.latency ?? "—")])), in: body)
    case .settings:
      secondaryTitle.stringValue = localized("Settings")
      buildSettings()
    }
  }
  private func updateTabs() {
    let pages = Page.tabs.filter { $0.page != .peers || monitor.hasTailscale }
    let active = Page.tabs[currentPage.tabIndex].title
    tabs.update(pages.map { ($0.title, localized($0.title)) }, selected: active) { [weak self] key in
      if let tab = pages.first(where: { $0.title == key }) { self?.navigate(tab.page, tab: true) }
    }
  }
  private func addSearch(_ key: String) {
    search.isHidden = false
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
    if let field = obj.object as? NSTextField, field === addressField {
      let next = ControllerAddress(field.stringValue)
      if next != secretAddress {
        secretAddress = next
        secretField?.stringValue = next == monitor.controller ? monitor.key ?? "" : ""
        secretField?.isEnabled = next != nil
        proxyField?.isEnabled = next?.isLocal == true
        resetTailSettings(next)
        sizeDocument()
      }
      return
    }
    if let field = obj.object as? NSTextField, field === tailAddress {
      tailState.stringValue = ""
      let next = ControllerAddress(field.stringValue)
      if next != tailSecretAddress {
        tailSecretAddress = next
        tailSecret?.stringValue = next == monitor.tailnetAPI?.address ? monitor.tailnetAPI?.secret ?? "" : ""
        tailSecret?.isEnabled = next != nil
      }
      return
    }
    if let field = obj.object as? NSTextField, field === tailSecret || field === tailTag {
      tailState.stringValue = ""
      return
    }
    guard obj.object as? NSSearchField === search else { return }
    updateSearch()
  }
  private func updateSearch() {
    let text = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard query != text else { return }
    query = text
    expanded = nil
    updateList()
  }
  private func fieldsView(_ fields: [(String, String)], reusing existing: NSStackView? = nil,
    contentWidth: CGFloat? = nil) -> NSStackView {
    let stack = existing ?? column(4)
    let visible = fields.filter { !$0.1.isEmpty }
    var keyWidth: CGFloat = 0
    for (index, field) in visible.enumerated() {
      if index == stack.arrangedSubviews.count {
        let value = label("", size: 11)
        value.setContentHuggingPriority(.init(1), for: .horizontal)
        value.isSelectable = true
        value.maximumNumberOfLines = 0
        value.lineBreakMode = .byCharWrapping
        let key = heading("")
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = line([key, value])
        row.distribution = .fill
        row.alignment = .top
        let first = stack.arrangedSubviews.first as? NSStackView
        fill(row, in: stack)
        if let first {
          key.widthAnchor.constraint(equalTo: first.arrangedSubviews[0].widthAnchor).isActive = true
        }
      }
      let row = stack.arrangedSubviews[index] as! NSStackView
      let key = row.arrangedSubviews[0] as! NSTextField
      let value = row.arrangedSubviews[1] as! NSTextField
      key.stringValue = field.0
      value.stringValue = field.1
      keyWidth = max(keyWidth, ceil(key.intrinsicContentSize.width))
      row.isHidden = false
    }
    for row in stack.arrangedSubviews.dropFirst(visible.count) { row.isHidden = true }
    if let contentWidth {
      for case let row as NSStackView in stack.arrangedSubviews.prefix(visible.count) {
        let value = row.arrangedSubviews[1] as! NSTextField
        value.preferredMaxLayoutWidth = max(1, contentWidth - keyWidth - row.spacing)
      }
    }
    return stack
  }
  private func buildConnections() {
    if listCard.superview !== body {
      for view in [cards, quick, strip] { fill(view, in: body) }
      addSearch("Search host, app or outbound")
      fill(listCard, in: body)
    }
    let home = currentPage == .home
    for view in [cards, quick, strip, allConnections] { view.isHidden = !home }
    listTools.isHidden = home
    search.isHidden = home
    listTitle.stringValue = localized(home ? "Recent connections" : "Connections")
    let parent = home ? listHeader : listTools
    if filters.superview !== parent {
      filters.removeFromSuperview()
      parent.insertArrangedSubview(filters, at: home ? 2 : 0)
    }
  }
  private func applyAppearance() {
    switch defaults.string(forKey: "panelAppearance") {
    case "light": view.appearance = NSAppearance(named: .aqua)
    case "dark": view.appearance = NSAppearance(named: .darkAqua)
    default: view.appearance = nil
    }
  }
  func refresh(_ change: Monitor.Change = .all) {
    guard isViewLoaded else { return }
    if change == .transferProgress {
      if let fraction = monitor.transfer?.progress { updateProgress(fraction) }
      return
    }
    if change == .transfer { updateTransfer(); return }
    if change == .all {
      if !monitor.hasTailscale && trail.contains(.peers) {
        let previous = currentPage
        trail.removeAll { $0 == .peers || $0 == .inbox }
        if previous != currentPage { buildPage() }
      }
      updateTabs()
      copyButton.isEnabled = monitor.controller.isLocal
      if currentPage == .settings { updateTailSettings() }
    }
    if change == .connections && (frozen != nil || (currentPage != .home && currentPage != .connections)) { return }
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
    if peers && currentPage != .peers && !remoteCards.isEmpty {
      let devices = monitor.peers.items.values
      let visible = showOffline ? devices.count : devices.lazy.filter { $0.Online != false }.prefix(remoteCards.count).count
      trimPeerCards(to: visible)
    }
    if routes { updateModes() }
    let previousCount = listed.count
    switch currentPage {
    case .home:
      if routes { refreshOutbounds() }
      if monitor.hasTailscale && (peers || routes) { refreshPeerTile() }
      if connections || (routes && displayedFilter.isEmpty) { refreshRecent() }
    case .connections where connections: refreshRecent()
    case .group where routes, .groups where routes: refreshChoices()
    case .peers where peers: refreshChoices()
    case .inbox where peers: syncInbox()
    case .settings where peers: updateTailState()
    default: break
    }
    if peers && currentPage != .peers { updateTransfer() }
    let mode = monitor.config?.displayMode ?? monitor.apiStatus
    let source = monitor.isMihomo == true ? "Mihomo" : monitor.controller.isLocal ? "" : monitor.controller.host
    stateLabel.stringValue = source.isEmpty ? mode : source + " · " + mode
    let message =
      feedback
      ?? (!monitor.actionStatus.isEmpty
        ? monitor.actionStatus : (monitor.total == nil ? monitor.apiStatus : ""))
    status.stringValue = message
    status.toolTip = message
    let statusVisibilityChanged = status.isHidden != message.isEmpty
    status.isHidden = message.isEmpty
    if change == .all || statusVisibilityChanged || previousCount != listed.count || routes && currentPage != .connections
      || peers && (currentPage == .peers || currentPage == .home) { sizeDocument() }
  }
  private func updateModes() {
    let config = monitor.config
    let available = config?.modes ?? []
    let canonical = ControllerConfig.standardModes
    strip.toolTip = localized("%@ traffic · 3 s average", monitor.coreName)
    stateLabel.toolTip = monitor.controller.origin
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
  private func sizeDocument() {
    let size = NSSize(width: width - 28, height: ceil(body.fittingSize.height) + 2)
    if document.frame.size != size { document.setFrameSize(size) }
    guard currentPage == .home else { return }
    view.layoutSubtreeIfNeeded()
    // Leave room for the bounded live list so arriving connections don't move the footer.
    let spare = max(0, CGFloat(overviewRowLimit) * recentList.rowHeight - listRows.fittingSize.height)
    let chrome = view.bounds.height - scroll.contentSize.height
    let fitted = NSSize(width: width, height: min(heightLimit, ceil(chrome + size.height + spare)))
    if fitted != preferredContentSize { preferredContentSize = fitted }
  }
  private func groupRow(_ row: DataRow, _ tag: String) {
    let path = selectedPath(from: tag, in: monitor.proxies)
    let leaf = path.last ?? tag
    let p = monitor.proxies[leaf]
    let type = monitor.proxies[tag]?.type.lowercased()
    let method: String
    if monitor.proxies[tag]?.isAutomatic == true {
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
  private func layoutOutbounds(secondaryGroup: String?) {
    var tiles: [RouteTile] = []
    if secondaryGroup != nil { tiles.append(secondary) }
    if monitor.hasTailscale { tiles.append(tail) }
    hero.arrange(tiles.isEmpty ? .wide : .primary)
    guard side.arrangedSubviews != tiles else { return }
    cardsHeight.constant = tiles.isEmpty ? 86 : 100
    displayedFilter = ""
    if secondaryGroup != nil { secondary.arrange(tiles.count == 2 ? .compact : .outbound) }
    if monitor.hasTailscale { tail.arrange(tiles.count == 2 ? .compact : .peer) }
    heroWidth?.isActive = false
    clear(side)
    if tiles.isEmpty {
      side.removeFromSuperview()
    } else {
      if side.superview == nil {
        cards.addArrangedSubview(side)
        hero.heightAnchor.constraint(equalTo: side.heightAnchor).isActive = true
      }
      for tile in tiles { fill(tile, in: side) }
      let share: CGFloat = tiles == [tail] ? 0.54 : 0.55
      heroWidth = hero.widthAnchor.constraint(equalTo: cards.widthAnchor, multiplier: share, constant: -cards.spacing * share)
      heroWidth?.isActive = true
    }
  }
  private func refreshOutbounds() {
    let mode = monitor.config?.mode?.lowercased()
    let groups = monitor.primaryOutbounds
    let secondaryGroup = groups.dropFirst().first
    layoutOutbounds(secondaryGroup: secondaryGroup)
    let primary = groups.first
    let path = primary.map { [$0] + selectedPath(from: $0, in: monitor.proxies) } ?? []
    let leaf = path.last, latency = leaf.flatMap { monitor.proxies[$0]?.delay }
    let auto = path.contains { monitor.proxies[$0]?.isAutomatic == true }
    let direct = mode == "direct"
    let caption = direct ? "DIRECT" : mode == "global" ? "GLOBAL" : auto ? "AUTO" : primary != nil ? "MANUAL" : "Clash API"
    hero.tone = direct ? nil : primary == nil ? Ink.warning : mode == "global" ? Ink.purple : Ink.accent
    hero.bar.color = hero.tone ?? Ink.accent
    hero.bar.delay = direct ? nil : latency
    let pathText = path.joined(separator: " → ")
    hero.caption.stringValue = caption
    hero.name.stringValue = direct ? localized("Direct") : leaf ?? localized("Controller unavailable")
    hero.button.isEnabled = !direct
    hero.chevron.isHidden = direct
    hero.bar.isHidden = direct || latency == nil
    if hero.style == .wide {
      hero.detail.stringValue = direct ? localized("Direct routing") : pathText
      let interface = direct && monitor.controller.isLocal ? primaryInterfaceName() : nil
      hero.metric.stringValue = direct ? interface ?? "" : latency.map(String.init) ?? "—"
      if !direct, let latency {
        let value = NSMutableAttributedString(string: String(latency), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .bold)])
        value.append(NSAttributedString(string: " ms", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: Ink.muted]))
        hero.metric.attributedStringValue = value
      }
      hero.note.stringValue = direct ? (interface == nil ? "" : localized("System interface"))
        : latency.map { localized($0 < 80 ? "Low latency" : "Reachable") } ?? localized("Not measured")
      hero.note.textColor = !direct && latency != nil ? Ink.green : Ink.muted
    } else {
      hero.detail.stringValue = direct ? localized("Direct routing") : [latency.map { "\($0) ms" }, primary].compactMap { $0 }.joined(separator: "  ·  ")
    }
    hero.action(help: direct ? localized("Direct routing") : path.isEmpty ? monitor.apiStatus : pathText) { [weak self] in
      self?.navigate(primary.map(Page.group) ?? .settings)
    }
    if let group = secondaryGroup {
      let path = [group] + selectedPath(from: group, in: monitor.proxies)
      let leaf = path.last ?? group
      let node = monitor.proxies[leaf]
      let name = leaf.hasPrefix("IPv6 · ") ? String(leaf.dropFirst("IPv6 · ".count)) : leaf
      secondary.caption.stringValue = group
      secondary.name.stringValue = name
      secondary.route.stringValue = node?.latency ?? ""
      let automatic = path.contains { monitor.proxies[$0]?.isAutomatic == true }
      let method = automatic ? localized("Automatic") : monitor.proxies[group]?.type.lowercased() == "selector" ? localized("Manual") : monitor.proxies[group]?.type
      secondary.detail.stringValue = [node?.latency, method].compactMap { $0 }.joined(separator: "  ·  ")
      secondary.bar.color = Ink.green
      secondary.bar.delay = node?.delay
      secondary.bar.isHidden = node?.delay == nil
      secondary.action(help: path.joined(separator: " → ")) { [weak self] in self?.navigate(.group(group)) }
    }
    let options = primary.flatMap { monitor.proxies[$0] }
    quick.isHidden = direct || options?.type.lowercased() != "selector"
    let items = quickNodes(options?.all ?? [], selected: options?.now)
    quick.update(items.map { ($0, $0) }, selected: options?.now, enabled: !monitor.busy, showTags: true) { [weak self] node in
      if let primary { self?.monitor.selectNode(group: primary, node: node) }
    }
  }
  private func refreshPeerTile() {
    let id = monitor.peerID, peer = id.flatMap { monitor.peers.items[$0] }
    let sample = id.flatMap { monitor.probes[$0] }
    let result = peer?.Online == false ? nil : sample?.result
    let peerName = peer?.HostName ?? peer?.dnsLabel ?? peer?.TailscaleIPs?.first ?? monitor.peerStatus
    let tall = tail.style == .peer
    let route = peer?.Online == false ? localized("Offline") : result?.displayRoute ?? (sample == nil ? "" : localized("Probe failed"))
    tail.caption.stringValue = monitor.tailnetAPI == nil ? "Tailscale" : "Tailnet"
    tail.route.stringValue = route
    tail.dim = monitor.peers.backend != "Running" || peer?.Online == false
    let warning = !tail.dim && (result?.isDERP == true || (sample != nil && result == nil))
    tail.route.tint = warning ? Ink.warning : nil
    tail.name.stringValue = tall ? peerName : [peerName, result?.latency].compactMap { $0 }.joined(separator: "  ·  ")
    tail.name.textColor = tail.dim ? Ink.tileText : .labelColor
    tail.metric.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    tail.metric.stringValue = result?.latency ?? ""
    tail.metric.textColor = tail.route.tint ?? Ink.tileText
    tail.note.stringValue = peer?.PrimaryRoutes?.first ?? ""
    tail.note.isHidden = tail.note.stringValue.isEmpty
    if tall { tail.showAddress(peer?.TailscaleIPs?.first) { [weak self] in self?.copyValue($0) } }
    tail.action(help: [peerName, route, result?.latency, result?.time.formatted()].compactMap { $0 }.joined(separator: " · ")) {
      [weak self] in self?.navigate(.peers)
    }
  }
  private enum Entry {
    case flow(FlowRow)
    case log(CoreEvent)
    var fields: [(String, String)] {
      switch self {
      case .flow(let flow):
        let c = flow.connection, chain = c.chains ?? []
        return [(localized("Destination"), c.target), (localized("Client"), c.metadata.processSource ?? c.metadata.sourceIP ?? "—"),
          (localized("Matched rule"), c.matchedRule ?? "—"), (localized("Outbound path"), chain.reversed().joined(separator: " → ")),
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
  private var listFlows: [String: FlowRow] { frozen?.flows ?? monitor.flows.rows }
  private var mergeApps: Bool { defaults.bool(forKey: "mergeApps") }
  private func clientName(_ c: Connection, merge: Bool) -> String? {
    c.metadata.clientName(mergeBundle: merge) ?? (monitor.controller.isLocal ? nil : c.metadata.sourceIP)
  }
  private func chooseApp() {
    let merge = mergeApps
    let clients = Set(listFlows.values.compactMap { clientName($0.connection, merge: merge) }).sorted()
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
    let name = sender.representedObject as? String
    guard appName != name else { return }
    appName = name
    expanded = nil
    updateList()
  }
  private func updateList(resetScroll: Bool = true, offset: CGFloat = 0) {
    let target = currentPage == .home || currentPage == .connections ? listRows : scroll.contentView
    transition(in: target, offset: offset) {
      switch currentPage {
      case .connections, .home:
        let height = listHeight.constant
        displayedFilter = ""
        refreshRecent()
        if height != listHeight.constant || listed.isEmpty { sizeDocument() }
      case .group, .peers:
        refreshChoices()
        sizeDocument()
      default: break
      }
      if resetScroll { scrollToTop() }
    }
  }
  private func clearConnections() {
    guard !listed.isEmpty else { return }
    listed.removeAll()
    detailRow = nil
    listHeight.constant = 0
    recentList.reloadData()
  }
  func numberOfRows(in tableView: NSTableView) -> Int {
    tableView.identifier == nodeColumn ? nodeTags.count : listed.count + (detailRow == nil ? 0 : 1)
  }
  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    tableView.identifier != nodeColumn && row == detailRow ? detailHeight : tableView.rowHeight
  }
  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
  // AppKit uses this delegate method to select view-based table mode. Our rows own their content.
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { nil }
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    if tableView.identifier == nodeColumn {
      let compact = currentPage != .groups
      let view = recycledNodes.lastIndex(where: { $0.compact == compact }).map { recycledNodes.remove(at: $0) }
        ?? NodeRow(compact: compact)
      configureNode(view.row, at: row)
      return view
    }
    guard row != detailRow else { return detailHost }
    let view = recycledRows.popLast() ?? ConnectionRow()
    configure(view, at: row)
    return view
  }
  func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow index: Int) {
    if let row = rowView as? ConnectionRow { row.button.run = nil; recycledRows.append(row) }
    if let row = rowView as? NodeRow { row.row.button.run = nil; recycledNodes.append(row) }
  }
  private func configure(_ row: ConnectionRow, at index: Int) {
    let entry = listed[index - (detailRow.map { $0 < index } == true ? 1 : 0)]
    let select: () -> Void = { [weak self] in
      guard let self else { return }
      self.expanded = self.expanded?.id == entry.id ? nil : entry
      self.updateList(resetScroll: false)
    }
    switch entry {
    case .flow(let flow):
      let c = flow.connection
      let chain = c.chains ?? []
      let identity = c.rowIdentity(mergeApps: self.mergeApps, remote: !monitor.controller.isLocal)
      row.show(identity.title, subtitle: identity.subtitle, outbound: chain.first ?? "—",
        speed: currentPage == .connections ? speed(flow.rate.down + flow.rate.up) : "",
        bundle: monitor.controller.isLocal ? c.metadata.appBundlePath : nil, fallback: identity.symbol,
        help: [c.metadata.processSource, c.target, chain.first].compactMap { $0 }.joined(separator: " · "), action: select)
      row.alphaValue = frozen == nil && !monitor.flows.isActive(flow.id) ? 0.65 : 1
    case .log(let e):
      row.show(e.destination ?? e.summary, subtitle: localized("Core log") + " · " + e.severity, outbound: e.destination == nil ? "" : e.summary,
        fallback: "exclamationmark.triangle.fill", warn: true, help: e.text, action: select)
      row.alphaValue = 1
    }
    row.button.chosen = expanded?.id == entry.id
  }
  private func refreshRecent() {
    let trackingLog = monitor.logState.isEmpty
    let events = frozen?.events ?? monitor.events
    let badge = localized("Alerts") + " " + (trackingLog || !events.isEmpty ? String(events.count) : "—")
    filters.update([("all", localized("All")), ("proxy", localized("Proxy")), ("errors", badge)], selected: filter) {
      [weak self] f in
      guard let self, self.filter != f else { return }
      let order = ["all", "proxy", "errors"]
      let forward = (order.firstIndex(of: f) ?? 0) > (order.firstIndex(of: self.filter) ?? 0)
      self.filter = f
      self.expanded = nil
      self.updateList(offset: forward ? 38 : -38)
    }
    pause.chosen = frozen != nil
    pause.image = NSImage(systemSymbolName: frozen == nil ? "pause" : "play.fill", accessibilityDescription: nil)
    pause.toolTip = localized(frozen == nil ? "Pause list" : "Resume list")
    pause.setAccessibilityLabel(pause.toolTip)
    appFilter.title = appName ?? localized("All apps")
    let hovering = !listed.isEmpty && (recentList.window.map {
      recentList.visibleRect.intersection(recentList.bounds).contains(recentList.convert($0.mouseLocationOutsideOfEventStream, from: nil))
    } ?? false)
    if displayedFilter == filter, hovering, defaults.bool(forKey: "hoverFreeze") { return }
    displayedFilter = filter
    let cap = currentPage == .home ? overviewRowLimit : 120
    let merge = mergeApps, selectedApp = currentPage == .connections ? appName : nil
    func matches(_ entry: Entry) -> Bool {
      switch entry {
      case .log(let e):
        return filter != "proxy" && selectedApp == nil
          && (query.isEmpty || e.text.localizedCaseInsensitiveContains(query))
      case .flow(let r):
        if filter == "proxy" && !r.isProxy(in: monitor.proxies) { return false }
        if query.isEmpty && selectedApp == nil { return true }
        let c = r.connection, client = clientName(c, merge: merge)
        if let selectedApp, client != selectedApp { return false }
        return query.isEmpty || ([c.target, client ?? "", c.matchedRule ?? ""] + (c.chains ?? [])).contains { $0.localizedCaseInsensitiveContains(query) }
      }
    }
    // Keep only the newest matches. A snapshot can contain thousands of short-lived flows.
    var result: [Entry] = []
    func consider(_ entry: Entry) {
      func newer(than other: Entry) -> Bool {
        entry.date == other.date ? entry.id < other.id : entry.date > other.date
      }
      if result.count == cap && !newer(than: result[cap - 1]) { return }
      guard matches(entry) else { return }
      if result.count == cap { result.removeLast() }
      result.insert(entry, at: result.firstIndex(where: newer) ?? result.endIndex)
    }
    for event in events { consider(.log(event)) }
    let flows = listFlows
    if filter != "errors" {
      for flow in flows.values { consider(.flow(flow)) }
    }
    if case .flow(let row) = expanded, flows[row.id] == nil { expanded = nil }
    if let expanded, !result.contains(where: { $0.id == expanded.id }) {
      if result.count == cap { result.removeLast() }
      result.insert(expanded, at: 0)
    }
    let nextDetail = expanded.flatMap { entry in result.firstIndex { $0.id == entry.id }.map { $0 + 1 } }
    let detailChanged = nextDetail != detailRow || detailRow.map { listed[$0 - 1].id } != expanded?.id
    let countChanged = listed.count != result.count
    listed = result
    if detailChanged {
      detailRow = nextDetail
      if let expanded {
        _ = fieldsView(expanded.fields, reusing: detailFields, contentWidth: listRows.bounds.width - 2 * cardInset)
        detailHeight = ceil(detailFields.fittingSize.height) + 2 * cardInset
      }
    }
    if detailChanged || countChanged {
      listHeight.constant = CGFloat(listed.count) * recentList.rowHeight + (detailRow == nil ? 0 : detailHeight)
      recentList.reloadData()
    }
    if !listed.isEmpty && !countChanged && !detailChanged {
      for index in Range(recentList.rows(in: recentList.visibleRect)) ?? 0..<0 {
        if let row = recentList.rowView(atRow: index, makeIfNecessary: false) as? ConnectionRow {
          configure(row, at: index)
        }
      }
    }
    recentHint.stringValue = filter == "errors"
      ? (trackingLog ? localized("No warnings or errors received") : monitor.logState)
      : (monitor.detailsStatus.isEmpty ? localized("No connections") : monitor.detailsStatus)
    recentHint.isHidden = !result.isEmpty
  }
  private func configureNode(_ r: DataRow, at index: Int) {
    let tag = nodeTags[index]
    if currentPage == .groups { groupRow(r, tag); return }
    guard case .group(let group) = currentPage, let p = monitor.proxies[group] else { return }
    let writable = p.type.lowercased() == "selector"
    let child = monitor.proxies[tag]
    r.show(
      tag, value: child?.now ?? child?.type ?? "",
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
  }
  private func refreshNodes(_ group: String?) {
    let p = group.flatMap { monitor.proxies[$0] }
    let options = group == nil ? monitor.outboundGroups : (p?.all ?? [])
    let matches = query.isEmpty ? options : options.filter { tag in
      ([tag, regionCode(tag) ?? ""] + selectedPath(from: tag, in: monitor.proxies)).contains { $0.localizedCaseInsensitiveContains(query) }
    }
    nodeHint.stringValue = options.isEmpty ? (p?.type ?? localized("Waiting for data")) : localized("No matching nodes")
    nodeHint.isHidden = !matches.isEmpty
    nodeList.isHidden = matches.isEmpty
    let rowHeight: CGFloat = group == nil ? 42 : 34
    if matches != nodeTags || nodeList.rowHeight != rowHeight {
      nodeTags = matches
      nodeList.rowHeight = rowHeight
      nodeHeight.constant = CGFloat(matches.count) * nodeList.rowHeight
      nodeList.reloadData()
    } else {
      for index in Range(nodeList.rows(in: nodeList.visibleRect)) ?? 0..<0 {
        if let cell = nodeList.rowView(atRow: index, makeIfNecessary: false) as? NodeRow {
          configureNode(cell.row, at: index)
        }
      }
    }
  }
  private func refreshChoices() {
    switch currentPage {
    case .group(let group): refreshNodes(group)
    case .groups: refreshNodes(nil)
    case .peers: refreshPeerList()
    default: break
    }
  }
  private func trimPeerCards(to count: Int) {
    while remoteCards.count > count { remoteCards.removeLast().removeFromSuperview() }
    if count == 0 { remoteCards.removeAll(keepingCapacity: false) }
  }
  private func refreshPeerList() {
    let peers = monitor.peers, selected = monitor.peerID
    localStrip.isHidden = peers.backend == nil
    let identity = monitor.tailnetAPI == nil ? localized("This Mac") : "sing-box"
    let glyph = monitor.tailnetAPI == nil ? "laptopcomputer" : peers.local?.deviceSymbol ?? "network"
    localIcon.image = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)
    localName.stringValue = peers.local?.HostName ?? peers.local?.dnsLabel ?? identity
    localName.toolTip = localName.stringValue
    let running = peers.backend == "Running"
    switch peers.backend {
    case "Running": clientStatus.stringValue = peers.localIP == nil ? localized("Client running") : ""
    case "Stopped": clientStatus.stringValue = localized("Disconnected")
    case "NeedsLogin": clientStatus.stringValue = localized("Sign in to Tailscale")
    default: clientStatus.stringValue = peers.backend ?? ""
    }
    localDot.contentTintColor = running ? Ink.green : Ink.muted
    localStrip.toolTip = identity + " · " + (running ? localized("Client running") : clientStatus.stringValue)
    localActions.update(ip: running ? peers.localIP : nil, dns: running ? peers.local?.tailDNS : nil)
    let source = monitor.taildrop, api = source?.api
    let waiting = peers.inbox?.waiting
    receive.isHidden = source == nil || (api == nil && waiting == 0)
    let unread = peers.inbox?.unread ?? 0
    if api == nil {
      receive.title = localized("Receive Files…") + (waiting.map { $0 > 0 ? " · \($0)" : "" } ?? "")
    } else {
      receive.title = localized("Inbox") + (unread > 0 ? " · " + localized("%ld new", unread) : "")
    }
    receive.setAccessibilityLabel(api == nil ? receive.title : localized("Taildrop inbox"))
    receive.toolTip = api == nil ? localized("Move all completed files out of the Taildrop inbox into this folder. Keep both copies if names match.") : localized("Taildrop inbox")
    if clientStatus.stringValue.isEmpty && localName.stringValue != identity { clientStatus.stringValue = identity }
    if let api, !api.address.isLocal { clientStatus.stringValue = localized("Remote endpoint") }
    clientStatus.isHidden = clientStatus.stringValue.isEmpty
    let sorted = monitor.sortedPeers
    let online = sorted.filter { peers.items[$0]?.Online != false }, offline = sorted.filter { peers.items[$0]?.Online == false }
    let names = Dictionary(grouping: peers.items.values, by: { $0.HostName?.lowercased() ?? "" })
    let count = online.lazy.filter { peers.items[$0]?.Online == true }.count
    peerCount.stringValue = localized("%ld online", count)
    peerCount.isHidden = count == 0
    dropHint.isHidden = !online.contains { monitor.sendTarget($0) != nil }
    peerHint.stringValue = monitor.peerStatus
    peerHint.isHidden = !sorted.isEmpty
    onlineList.isHidden = online.isEmpty
    offlineList.isHidden = !showOffline || offline.isEmpty
    offlineToggle.isHidden = offline.isEmpty
    offlineToggle.title = localized("Offline devices (%ld)", offline.count)
    offlineToggle.setAccessibilityLabel(offlineToggle.title)
    offlineToggle.image = NSImage(systemSymbolName: showOffline ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
    let visible = showOffline ? online + offline : online
    trimPeerCards(to: visible.count)
    for (index, id) in visible.enumerated() {
      let active = index < online.count
      guard let peer = peers.items[id] else { continue }
      if index == remoteCards.count {
        remoteCards.append(PeerCard { [weak self] in self?.copyValue($0) })
      }
      let card = remoteCards[index], stack = active ? onlineList : offlineList
      if card.superview !== stack {
        card.removeFromSuperview()
        stack.insertArrangedSubview(card, at: active ? index : index - online.count)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }
      let sameName = names[peer.HostName?.lowercased() ?? ""]?.count ?? 0
      let name = sameName > 1 || peer.HostName == peers.local?.HostName
        ? peer.dnsLabel ?? peer.HostName : peer.HostName ?? peer.dnsLabel
      let sample = monitor.probes[id]
      let title = name ?? peer.TailscaleIPs?.first ?? localized("Unknown peer")
      let eligible = monitor.sendTarget(id) != nil
      card.send.isHidden = !eligible
      card.send.setAccessibilityLabel(localized("Send to %@", title))
      if let source, eligible {
        card.drop = { [weak self] urls in self?.sendFiles(urls, to: id, title: title, via: source) }
        card.send.run = { [weak card] in card?.drop?([]) }
      } else {
        card.drop = nil
        card.send.run = nil
      }
      card.update(peer, id: id, title: title,
        selected: selected == id, sample: sample?.result, sampledAt: sample?.time,
        probing: monitor.probingPeer == id, canProbe: active && monitor.probingPeer == nil)
      card.button.run = { [weak self] in self?.monitor.selectPeer(id) }
      card.probe.run = { [weak self] in self?.monitor.probe(id) }
    }
    updateTransfer()
  }
  private func copyValue(_ value: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    if pb.setString(value, forType: .string) { tell(localized("Copied")) }
  }
  private func buildSettings() {
    let api = column(6)
    apiState.textColor = Ink.muted
    apiState.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    fill(line([heading("Clash API"), space(), apiState]), in: api)
    let address = NSTextField(string: monitor.controller.origin)
    address.delegate = self
    address.placeholderString = "127.0.0.1:9090"
    address.setAccessibilityLabel(localized("Controller address"))
    address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    fill(address, in: api)
    let secret = NSSecureTextField(string: monitor.key ?? "")
    let http = defaults.integer(forKey: "httpProxyPort")
    let proxy = NSTextField(string: http == 0 ? "" : String(http))
    proxy.placeholderString = localized("Automatic")
    proxy.isEnabled = monitor.controller.isLocal
    addressField = address
    secretAddress = monitor.controller
    secretField = secret
    proxyField = proxy
    func input(_ title: String, _ field: NSTextField, in section: NSStackView) {
      let f = label(title)
      f.widthAnchor.constraint(equalToConstant: 145).isActive = true
      field.setAccessibilityLabel(title)
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      fill(line([f, field]), in: section)
    }
    input(localized("API secret (Keychain)"), secret, in: api)
    input(localized("Local HTTP proxy port"), proxy, in: api)
    fill(boxed(api), in: body)

    @discardableResult func checkbox(_ key: String, _ title: String, in stack: NSStackView) -> NSButton {
      let box = NSButton(checkboxWithTitle: localized(title), target: self, action: #selector(togglePreference(_:)))
      box.identifier = .init(key)
      box.state = defaults.bool(forKey: key) ? .on : .off
      stack.addArrangedSubview(box)
      return box
    }
    func choices(_ title: String, _ key: String, _ items: [(String, String)], in stack: NSStackView) {
      let track = SegmentTrack(equal: true)
      stack.addArrangedSubview(heading(localized(title)))
      fill(track, in: stack)
      updatePreferenceTrack(track, items: items, key: key)
    }
    let section = column(6), fields = column(6), probes = column(6)
    let source = SegmentTrack(equal: true)
    sourceTrack = source
    fill(line([heading(localized("Tailnet source")), space(), tailState]), in: section)
    fill(source, in: section)
    let url = NSTextField(), password = NSSecureTextField(), tag = NSTextField()
    url.placeholderString = "127.0.0.1:9095"
    url.delegate = self
    tag.placeholderString = localized("Optional for one endpoint")
    tag.delegate = self
    password.delegate = self
    tailAddress = url
    tailSecret = password
    tailTag = tag
    input("sing-box API", url, in: fields)
    input(localized("API secret (Keychain)"), password, in: fields)
    input(localized("Endpoint tag"), tag, in: fields)
    fill(fields, in: section)
    tailFields = fields
    choices("Peer probe", "probeCadence", [("5", "5 min"), ("15", "15 min"), ("manual", "Manual")], in: probes)
    mergeOption = checkbox("mergePeers", "Include standalone Tailscale (estimate)", in: probes)
    fill(probes, in: section)
    peerOptions = probes
    fill(boxed(section), in: body)
    resetTailSettings(monitor.controller)

    let appearance = column(7)
    choices("Appearance", "panelAppearance", [("system", "System"), ("light", "Light"), ("dark", "Dark")], in: appearance)
    choices("Accent", "panelAccent", [("system", "System"), ("emerald", "Emerald"), ("peach", "Peach"), ("indigo", "Indigo")], in: appearance)
    choices("Menu bar", "menuStyle", [("dual", "Upload / download"), ("node", "Node and latency"), ("icon", "Icon")], in: appearance)
    fill(boxed(appearance), in: body)
    let options = column(4)
    for (key, title) in [("dimIdle", "Dim idle speeds"), ("hoverFreeze", "Freeze list on hover"),
      ("keepClosed", "Keep closed connections for 45 s"), ("mergeApps", "Group processes by app"),
      ("hideIdle", "Only show the icon when idle")] {
      checkbox(key, title, in: options)
    }
    let login = NSButton(checkboxWithTitle: localized("Launch at login"), target: self, action: #selector(toggleLogin(_:)))
    let loginState = SMAppService.mainApp.status
    login.state = loginState == .enabled ? .on : loginState == .requiresApproval ? .mixed : .off
    options.addArrangedSubview(login)
    fill(boxed(options), in: body)
  }
  private func resetTailSettings(_ controller: ControllerAddress?) {
    let api = controller == monitor.controller ? monitor.tailnetAPI : nil
    tailSource = api != nil ? "api" : controller?.isLocal == true && defaults.bool(forKey: "autoDetectTailscale") ? "auto" : "off"
    tailAddress?.stringValue = api?.address.origin ?? ""
    tailSecretAddress = api?.address
    tailSecret?.stringValue = api?.secret ?? ""
    tailSecret?.isEnabled = api != nil
    tailTag?.stringValue = api?.tag ?? ""
    updateTailSettings()
  }
  private func updateTailSettings() {
    let local = secretAddress?.isLocal == true
    let items = (local ? [("auto", "Tailscale")] : []) + [("api", "sing-box"), ("off", localized("Off"))]
    sourceTrack?.update(items, selected: tailSource) { [weak self] source in
      guard let self else { return }
      self.tailSource = source
      self.updateTailSettings()
      self.sizeDocument()
    }
    tailFields?.isHidden = tailSource != "api"
    let standalone = tailSource == "auto" && monitor.tailnetAPI == nil && monitor.hasTailscale
    peerOptions?.isHidden = !standalone && tailSource != "api"
    mergeOption?.isHidden = !standalone
    updateTailState()
  }
  private func updateTailState() {
    guard tailSource == "api", let api = monitor.tailnetAPI, api.address == tailSecretAddress,
      api.tag == tailTag?.stringValue, (api.secret ?? "") == tailSecret?.stringValue else {
      tailState.stringValue = ""
      return
    }
    let running = monitor.peers.backend == "Running"
    tailState.stringValue = running ? localized("Connected") : monitor.peerStatus
    tailState.textColor = running ? Ink.muted : Ink.warning
    tailState.toolTip = tailState.stringValue
  }
  private func updatePreferenceTrack(_ track: SegmentTrack, items: [(String, String)], key: String) {
    track.update(items.map { ($0.0, localized($0.1)) }, selected: defaults.string(forKey: key) ?? items[0].0) {
      [weak self, weak track] choice in
      guard let self, let track else { return }
      guard self.defaults.string(forKey: key) != choice else { return }
      self.defaults.set(choice, forKey: key)
      if key == "panelAccent" {
        self.saveButton.bezelColor = Ink.accent
        func recolor(_ view: NSView) {
          if view is SegmentTrack { view.needsLayout = true }
          view.subviews.forEach(recolor)
        }
        recolor(self.view)
      }
      self.applyAppearance()
      self.updatePreferenceTrack(track, items: items, key: key)
      self.monitor.onChange(.all)
    }
  }
  @objc private func togglePreference(_ box: NSButton) {
    guard let key = box.identifier?.rawValue else { return }
    defaults.set(box.state == .on, forKey: key)
    if key == "mergePeers" { monitor.syncPeerSampling() }
    if key == "keepClosed" && box.state == .off { monitor.discardClosedConnections() }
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
  @objc private func saveSettings() {
    guard let addressField, let secretField, let proxyField else { return }
    guard let address = ControllerAddress(addressField.stringValue) else {
      tell(localized("Invalid controller address"))
      return
    }
    let input = proxyField.stringValue.trimmingCharacters(in: .whitespaces)
    if address.isLocal && !input.isEmpty && !(1...65535).contains(Int(input) ?? 0) {
      tell(localized("Enter a port from 1 to 65535."))
      return
    }
    let changed = monitor.controller != address
    do {
      var api: TailnetAPI?
      if tailSource == "api" {
        guard let target = ControllerAddress(tailAddress?.stringValue ?? "") else {
          tell(localized("Check the sing-box API address"))
          return
        }
        api = TailnetAPI(address: target, tag: tailTag?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
          secret: target == tailSecretAddress ? tailSecret?.stringValue : nil)
      }
      try monitor.save(address, secret: secretAddress == address ? secretField.stringValue : "", tailnet: api,
        detectTailscale: address.isLocal && api == nil ? tailSource == "auto" : nil)
      resetTailSettings(address)
    } catch {
      tell(error.localizedDescription)
      return
    }
    if address.isLocal { defaults.set(Int(input) ?? 0, forKey: "httpProxyPort") }
    if changed {
      appName = nil
      navigate(.home)
    } else {
      addressField.stringValue = address.origin
      tell(localized("Saved"))
    }
  }
  private func tell(_ text: String) {
    feedbackWork?.cancel()
    feedback = text
    guard monitor.open else { return }
    refresh(.progress)
    let work = DispatchWorkItem { [weak self] in
      self?.feedback = nil
      self?.refresh(.progress)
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

private extension Panel {
  func stopInbox() {
    inboxJob?.cancel()
    readJob?.cancel()
    for job in deleteJobs.values { job.cancel() }
    deleteJobs.removeAll()
    inboxJob = nil
    readJob = nil
    inboxAPI = nil
    inboxFiles = nil
    inboxCount.isHidden = true
    saveAll.isHidden = true
    inboxRows.removeAll()
    clear(inboxList)
  }

  func syncInbox() {
    let api = monitor.taildrop?.api
    if api != inboxAPI { stopInbox() }
    guard let api else {
      inboxHint.stringValue = localized("Disconnected")
      inboxHint.isHidden = false
      sizeDocument()
      return
    }
    if inboxJob != nil {
      markVisibleFilesRead()
      return
    }
    inboxAPI = api
    inboxHint.stringValue = localized("Loading…")
    inboxHint.isHidden = false
    inboxJob = Task { [weak self, session = monitor.session] in
      // stopInbox clears cancelled jobs before a new subscription can take their place.
      defer { if !Task.isCancelled { self?.inboxJob = nil } }
      var delay: UInt64 = 1
      while !Task.isCancelled {
        do {
          try await api.inbox(session) { files in
            guard let self, !Task.isCancelled else { return }
            delay = 1
            self.updateInbox(files)
          }
          throw URLError(.networkConnectionLost)
        } catch {
          guard let self, !Task.isCancelled else { return }
          self.inboxFiles = nil
          self.renderInbox()
          self.inboxHint.stringValue = error.localizedDescription
        }
        try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
        delay = min(30, delay * 2)
      }
    }
  }

  func updateInbox(_ files: [InboxFile]) {
    guard inboxFiles != files else { return }
    let old = inboxFiles
    inboxFiles = files
    // Keep buttons and focus intact when only the received byte counts change.
    if let old, old.elementsEqual(files, by: sameInboxRow) {
      for (row, file) in zip(inboxRows, files) where file.received != nil {
        row.status.stringValue = receivingText(file)
      }
      return
    }
    monitor.retainSavedFiles(in: files)
    renderInbox()
    markVisibleFilesRead()
  }

  func markVisibleFilesRead() {
    guard let api = inboxAPI, readJob == nil, (monitor.peers.inbox?.unread ?? 0) > 0,
      let ready = inboxFiles?.filter({ $0.received == nil }), !ready.isEmpty else { return }
    readJob = Task { [weak self, session = monitor.session] in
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

  func sameInboxRow(_ lhs: InboxFile, _ rhs: InboxFile) -> Bool {
    guard lhs.received != nil && rhs.received != nil else { return lhs == rhs }
    return lhs.name == rhs.name && lhs.size == rhs.size && lhs.sender == rhs.sender
  }

  func receivingText(_ file: InboxFile) -> String {
    let caption = localized("Receiving")
    guard let received = file.received, file.size > 0 else { return caption }
    return caption + " \(Int(100 * min(1, Double(received) / Double(file.size))))%"
  }

  func renderInbox() {
    guard let api = inboxAPI else { return }
    clear(inboxList)
    inboxHint.stringValue = localized("Inbox is empty")
    inboxHint.isHidden = inboxFiles?.isEmpty == false
    inboxRows = (inboxFiles ?? []).map { file in
      let row = InboxRow(file)
      if file.received != nil { row.status.stringValue = receivingText(file) }
      row.save.run = { [weak self] in
        guard let self, self.inboxFiles?.contains(file) == true else { return }
        self.monitor.startTransfer(.save([file], to: .folder(self.saveFolder)), via: .singBox(api))
      }
      row.saveAs.run = { [weak self] in self?.saveAs(file, via: api) }
      row.remove.run = { [weak self] in self?.deleteFile(file, via: api) }
      fill(row, in: inboxList)
      return row
    }
    updateTransfer()
    sizeDocument()
  }

  func updateFolder() {
    folderButton.title = FileManager.default.displayName(atPath: saveFolder.path)
    folderButton.toolTip = saveFolder.path
    folderButton.setAccessibilityLabel(localized("Save to") + " " + folderButton.title)
  }

  func chooseSaveFolder() {
    guard let folder = pickFolder(message: localized("Originals stay in inbox"), prompt: localized("Choose Folder")) else { return }
    defaults.set(folder, forKey: "taildropSaveFolder")
    updateFolder()
  }

  func runDialog(_ show: () -> NSApplication.ModalResponse) -> NSApplication.ModalResponse {
    showingDialog = true
    defer { showingDialog = false }
    NSApp.activate(ignoringOtherApps: true)
    return show()
  }

  func sendFiles(_ dropped: [URL], to peer: String, title: String, via source: FileTransfer.Source) {
    guard monitor.transfer?.running != true, monitor.taildrop == source,
      let target = monitor.sendTarget(peer), let device = monitor.peers.items[peer] else { return }
    let remote = source.api.map { $0.address.isLocal ? "" : " (\($0.address.host))" } ?? ""
    let heading = localized("Send to %@", title) + "  ·  " + (device.TailscaleIPs?.first ?? peer)
    let via = localized("Via %@", localName.stringValue + remote)
    let urls: [URL]
    if dropped.isEmpty {
      let picker = NSOpenPanel()
      picker.canChooseDirectories = false
      picker.allowsMultipleSelection = true
      picker.message = heading + "\n" + via
      picker.prompt = localized("Send")
      guard runDialog(picker.runModal) == .OK else { return }
      urls = picker.urls
    } else {
      do { try dropped.forEach { _ = try transferFileSize($0) } }
      catch { tell(error.localizedDescription); return }
      let alert = NSAlert()
      alert.messageText = heading
      let names = dropped.prefix(3).map(\.lastPathComponent).joined(separator: "\n")
      alert.informativeText = via + "\n\n" + names + (dropped.count > 3 ? "\n… (\(dropped.count))" : "")
      alert.addButton(withTitle: localized("Send"))
      alert.addButton(withTitle: localized("Cancel"))
      guard runDialog({ showAlert(alert) }) == .alertFirstButtonReturn else { return }
      urls = dropped
    }
    guard monitor.taildrop == source, monitor.sendTarget(peer) == target else { tell(localized("Disconnected")); return }
    if let error = monitor.startTransfer(.send(urls, peer: peer, name: title), via: source) { tell(error) }
  }

  func pickFolder(message: String, prompt: String) -> URL? {
    let picker = NSOpenPanel()
    picker.canChooseFiles = false
    picker.canChooseDirectories = true
    picker.canCreateDirectories = true
    picker.directoryURL = saveFolder
    picker.prompt = prompt
    picker.message = message
    return runDialog(picker.runModal) == .OK ? picker.url : nil
  }

  func receiveFiles() {
    guard monitor.transfer?.running != true, let source = monitor.taildrop, case .tailscale = source else { return }
    guard let folder = pickFolder(message: localized("Move all completed files out of the Taildrop inbox into this folder. Keep both copies if names match."),
      prompt: localized("Receive All")) else { return }
    guard source == monitor.taildrop else { tell(localized("Disconnected")); return }
    monitor.startTransfer(.receiveAll(folder), via: source)
  }

  func saveAs(_ file: InboxFile, via api: TailnetAPI) {
    guard monitor.transfer?.running != true else { return }
    let picker = NSSavePanel()
    picker.directoryURL = monitor.savedFiles[file]?.deletingLastPathComponent() ?? saveFolder
    picker.nameFieldStringValue = file.name
    picker.prompt = localized("Save")
    picker.message = localized("Originals stay in inbox")
    guard runDialog(picker.runModal) == .OK, let url = picker.url else { return }
    guard api == monitor.taildrop?.api, currentPage != .inbox || inboxFiles?.contains(file) == true
    else { tell(localized("File no longer available")); return }
    monitor.startTransfer(.save([file], to: .file(url)), via: .singBox(api))
  }

  func deleteFile(_ file: InboxFile, via api: TailnetAPI) {
    guard deleteJobs[file.name] == nil else { return }
    let alert = NSAlert()
    alert.messageText = localized("Delete from %@’s inbox?", localName.stringValue)
    alert.informativeText = file.name + "\n" + localized("Saved copies on this Mac are unaffected.")
    alert.addButton(withTitle: localized("Delete")).hasDestructiveAction = true
    alert.addButton(withTitle: localized("Cancel")).keyEquivalent = "\u{1b}"
    guard runDialog({ showAlert(alert) }) == .alertFirstButtonReturn, api == inboxAPI,
      inboxFiles?.contains(file) == true, deleteJobs[file.name] == nil else { return }
    deleteJobs[file.name] = Task {
      guard !Task.isCancelled else { return }
      var failure: Error?
      do { try await api.delete(monitor.session, file: file) }
      catch { failure = error }
      guard !Task.isCancelled else { return }
      deleteJobs[file.name] = nil
      if let failure { tell(failure.localizedDescription) }
      else if let files = inboxFiles, files.contains(file) {
        // The subscription may already have removed it or delivered a replacement.
        updateInbox(files.filter { $0 != file })
        return
      }
      updateTransfer()
    }
    updateTransfer()
  }

  func retryTransfer() {
    guard let job = monitor.transfer, job.error != nil else { return }
    guard job.source == monitor.taildrop else { tell(localized("Disconnected")); return }
    switch job.action {
    case .send(_, let peer, _):
      guard monitor.sendTarget(peer) != nil else { tell(localized("Offline")); return }
      if let error = monitor.startTransfer(job.action, via: job.source, resumingAt: job.completed) {
        monitor.dismissTransfer()
        tell(error)
      }
    case .save(let files, let target):
      let failed = files.filter { job.failures[$0] != nil && (inboxFiles?.contains($0) ?? true) }
      guard let file = failed.first, let api = job.source.api else { tell(localized("File no longer available")); return }
      if case .file = target { saveAs(file, via: api) }
      else { monitor.startTransfer(.save(failed, to: target), via: job.source) }
    case .receiveAll: receiveFiles()
    }
  }

  // Move one receipt with the active operation. A closed or off-page card must not hide the result.
  func updateTransfer() {
    let job = monitor.transfer
    let running = job?.running == true
    if currentPage == .peers {
      receive.isEnabled = monitor.taildrop?.api != nil || !running
      for card in remoteCards { card.send.isEnabled = !running }
    } else if currentPage == .inbox {
      let pending = unsavedFiles.count
      let done = pending == 0 && !inboxRows.contains { $0.file.received != nil }
      inboxCount.isHidden = inboxRows.isEmpty
      inboxCount.tint = done ? Ink.green : Ink.tileText
      inboxCount.stringValue = done ? localized("All saved") : pending > 0 ? localized("%ld unsaved", pending) : localized("Receiving")
      saveAll.isHidden = pending == 0
      saveAll.isEnabled = !running && deleteJobs.isEmpty
      folderButton.isEnabled = !running
      for row in inboxRows {
        row.update(saved: monitor.savedFiles[row.file], busy: running || deleteJobs[row.file.name] != nil)
      }
    }

    var host: NSStackView? = job == nil ? nil : outer
    if let job {
      switch job.action {
      case .send(_, let peer, _) where currentPage == .peers:
        host = remoteCards.first { $0.peerID == peer }?.content ?? outer
      case .receiveAll where currentPage == .peers && !localStrip.isHidden:
        host = localContent
      case .save where currentPage == .inbox:
        if let file = job.currentFile {
          host = inboxRows.first { $0.file == file }?.content ?? outer
        } else if case .finished = job.phase {
          // Saved rows already expose their final URL and Finder action.
          host = nil
        }
      default: break
      }
    }
    let error = job?.error
    let moved = receipt.superview !== host
    let resize = moved || progress.isHidden == running || resultError.isHidden != (error == nil)
    if moved {
      receipt.removeFromSuperview()
      if let host {
        let index = host === outer ? outer.arrangedSubviews.firstIndex(of: scroll) : nil
        host.insertArrangedSubview(receipt, at: index ?? host.arrangedSubviews.count)
        receipt.widthAnchor.constraint(equalTo: host.widthAnchor).isActive = true
      }
    }
    defer { if resize { sizeDocument() } }
    let indeterminate = running && job?.progress == nil
    progress.isHidden = !running
    if progress.isIndeterminate != indeterminate {
      progress.isIndeterminate = indeterminate
      if indeterminate { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }
    resultError.isHidden = error == nil
    guard let job, host != nil else { reveal.setFiles([]); return }
    var title: String, detail: String, icon: String
    var canRetry = error != nil, empty = false
    let finished = !running && error == nil
    reveal.setFiles(finished ? job.savedURLs : [])
    switch job.action {
    case .send(let urls, _, _):
      icon = "paperplane"
      title = localized(finished ? "Sent to %@" : "Sending to %@", job.destination)
      let i = min(job.completed, urls.count - 1)
      if urls.count == 1 { detail = urls[0].lastPathComponent }
      else if finished { detail = localized("%ld files", urls.count) }
      else { detail = "\(i + 1)/\(urls.count)  " + urls[i].lastPathComponent }
      canRetry = canRetry && job.completed < urls.count
    case .save(let files, let target):
      icon = "arrow.down.to.line"
      title = localized(finished ? "Saved to %@" : "Saving to %@", job.destination)
      if files.count == 1 {
        if case .file(let url) = target { detail = url.lastPathComponent }
        else { detail = monitor.savedFiles[files[0]]?.lastPathComponent ?? files[0].name }
      } else if finished { detail = localized("%ld files", files.count) }
      else { detail = job.currentFile?.name ?? "" }
    case .receiveAll:
      icon = "tray.and.arrow.down"
      empty = finished && job.completed == 0
      title = empty ? localized("Inbox is empty") : localized(finished ? "Saved to %@" : "Saving to %@", job.destination)
      if finished, let file = job.savedURLs.first {
        detail = job.savedURLs.count == 1 ? file.lastPathComponent : localized("%ld files", job.savedURLs.count)
      } else { detail = "" }
    }
    let color: NSColor
    switch job.phase {
    case .running:
      color = Ink.accent
      if indeterminate { resultTime.stringValue = "" }
      else { updateProgress(job.fraction) }
    case .finished(let time):
      icon = empty ? "tray" : "checkmark.circle.fill"
      color = empty ? Ink.muted : Ink.green
      resultTime.stringValue = time.formatted(date: Calendar.current.isDateInToday(time) ? .omitted : .abbreviated, time: .shortened)
    case .interrupted(let reason):
      icon = "exclamationmark.circle.fill"
      color = Ink.warning
      title = localized("Transfer interrupted") + " · " + job.destination
      resultTime.stringValue = ""
      resultError.stringValue = reason
      resultError.toolTip = reason
    }
    receipt.paint = color.withAlphaComponent(0.11)
    resultIcon.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
    resultIcon.contentTintColor = color
    resultTitle.stringValue = title
    resultTitle.toolTip = title
    resultDetail.stringValue = detail.isEmpty ? "" : "· " + detail
    resultDetail.toolTip = detail
    resultTime.isHidden = resultTime.stringValue.isEmpty
    retry.isHidden = !canRetry
    stop.title = running ? localized("Cancel") : ""
    stop.image = running ? nil : NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
    stop.imagePosition = running ? .noImage : .imageOnly
    stop.toolTip = localized(running ? "Cancel transfer" : "Dismiss")
    stop.setAccessibilityLabel(stop.toolTip)
  }

  func updateProgress(_ fraction: Double) {
    progress.doubleValue = fraction
    resultTime.stringValue = "\(Int(fraction * 100))%"
  }
}
