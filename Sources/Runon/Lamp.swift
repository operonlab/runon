import AppKit

// Drawn over the empty middle of every menu bar while recording. Menu bar managers hide
// status items; this cannot be hidden, clicked or focused.
@MainActor final class Lamp {
  private final class Pill: NSPanel {
    let label = NSTextField(labelWithString: "")
    init() {
      super.init(
        contentRect: NSRect(x: 0, y: 0, width: 150, height: 22),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      level = .screenSaver
      ignoresMouseEvents = true
      hidesOnDeactivate = false
      isOpaque = false
      hasShadow = false
      backgroundColor = .clear
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
      let box = NSView()
      box.wantsLayer = true
      box.layer?.cornerRadius = 11
      label.alignment = .center
      label.textColor = .white
      label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
      label.translatesAutoresizingMaskIntoConstraints = false
      box.addSubview(label)
      contentView = box
      NSLayoutConstraint.activate([
        label.centerXAnchor.constraint(equalTo: box.centerXAnchor),
        label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
      ])
    }
    override var canBecomeKey: Bool { false }
  }
  private var pills: [Pill] = []

  func show(_ text: String, color: NSColor, quiet: Bool = false) {
    let screens = NSScreen.screens
    while pills.count < screens.count { pills.append(Pill()) }
    for (i, pill) in pills.enumerated() {
      guard i < screens.count else {
        pill.orderOut(nil)
        continue
      }
      pill.label.stringValue = text
      pill.alphaValue = quiet ? 0.75 : 1
      pill.contentView?.layer?.backgroundColor = color.cgColor
      let width = pill.label.intrinsicContentSize.width + 26
      let area = screens[i].frame
      let bar = max(area.maxY - screens[i].visibleFrame.maxY, 24)
      pill.setFrame(
        NSRect(x: area.midX - width / 2, y: area.maxY - bar / 2 - 11, width: width, height: 22),
        display: true)
      if !pill.isVisible { pill.orderFrontRegardless() }
    }
  }
  func hide() { pills.forEach { $0.orderOut(nil) } }
}
