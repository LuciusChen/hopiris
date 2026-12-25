import AppKit

// Copy controls stay separate from the card's selection target, including for keyboard users.
@MainActor final class AddressActions {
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

final class FileButton: FlatButton {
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

final class FinderButton: FlatButton {
  var onReveal: (([URL]) -> Void)?
  func setFiles(_ files: [URL]) {
    isHidden = files.isEmpty
    toolTip = files.isEmpty ? nil : files.map(\.path).joined(separator: "\n")
    run = files.isEmpty ? nil : { [weak self] in self?.onReveal?(files) }
  }
}

final class InboxRow: Surface {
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

final class PeerCard: InteractiveTile {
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

final class TransferReceipt: Surface {
  private let resultTitle = label("", size: 11.5, weight: .semibold), resultDetail = label("", size: 11)
  private let resultError = label("", size: 11), resultTime = label("", size: 10.5, numeric: true)
  private let resultIcon = symbol("paperplane", 14), progress = NSProgressIndicator()
  let retry = FlatButton(localized("Retry")), stop = FlatButton(symbol: "xmark")
  let reveal = FinderButton(localized("Finder"), symbol: "folder")
  init() {
    super.init(.clear, 8)
    let stack = column(3)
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
    for b in [stop, retry, reveal] { b.setContentCompressionResistancePriority(.required, for: .horizontal) }
    retry.contentTintColor = Ink.accent
    progress.controlSize = .small
    progress.maxValue = 1
    fill(line([resultIcon, resultTitle, resultDetail, reveal, resultTime, retry, stop], gap: 5), in: stack)
    fill(resultError, in: stack)
    fill(progress, in: stack)
    pin(stack, to: self, x: 7, y: 4)
  }
  required init?(coder: NSCoder) { fatalError() }

  func update(_ job: FileTransfer?, retryEnabled: Bool) -> Bool {
    let running = job?.running == true, error = job?.error
    let resize = progress.isHidden == running || resultError.isHidden != (error == nil)
    let indeterminate = running && job?.progress == nil
    progress.isHidden = !running
    if progress.isIndeterminate != indeterminate {
      progress.isIndeterminate = indeterminate
      if indeterminate { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }
    resultError.isHidden = error == nil
    guard let job else { reveal.setFiles([]); return resize }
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
        else { detail = job.savedURLs.first?.lastPathComponent ?? files[0].name }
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
    paint = color.withAlphaComponent(0.11)
    resultIcon.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
    resultIcon.contentTintColor = color
    resultTitle.stringValue = title
    resultTitle.toolTip = title
    resultDetail.stringValue = detail.isEmpty ? "" : "· " + detail
    resultDetail.toolTip = detail
    resultTime.isHidden = resultTime.stringValue.isEmpty
    retry.isHidden = !canRetry
    retry.isEnabled = retryEnabled
    stop.title = running ? localized("Cancel") : ""
    stop.image = running ? nil : NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
    stop.imagePosition = running ? .noImage : .imageOnly
    stop.toolTip = localized(running ? "Cancel transfer" : "Dismiss")
    stop.setAccessibilityLabel(stop.toolTip)
    return resize
  }

  func updateProgress(_ fraction: Double) {
    progress.doubleValue = fraction
    resultTime.stringValue = "\(Int(fraction * 100))%"
  }
}
