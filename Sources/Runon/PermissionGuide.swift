import AppKit

// The app's own icon as a draggable file, to drop into the Accessibility list.
@MainActor final class AppIconView: NSImageView, NSDraggingSource {
  override init(frame: NSRect) {
    super.init(frame: frame)
    image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    imageScaling = .scaleProportionallyUpOrDown
    // NSImageView would otherwise take the drop itself.
    unregisterDraggedTypes()
    setAccessibilityLabel(String(localized: "Runon，拖到輔助使用清單"))
  }
  required init?(coder: NSCoder) { nil }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {}
  override func mouseDragged(with event: NSEvent) {
    let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
    item.setDraggingFrame(bounds, contents: image)
    beginDraggingSession(with: [item], event: event, source: self)
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation { [.copy, .link, .generic] }
}

@MainActor final class PermissionGuide: NSPanel {
  private let status = NSTextField(labelWithString: "")
  private var watch: Task<Void, Never>?

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 460, height: 250),
      styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
    title = String(localized: "最後一步")
    level = .floating
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let head = NSTextField(labelWithString: String(localized: "把這個圖示拖進「輔助使用」清單"))
    head.font = .boldSystemFont(ofSize: 17)
    let icon = AppIconView(frame: .zero)
    icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 96).isActive = true
    let open = NSButton(title: String(localized: "重新打開設定"), target: self, action: #selector(openSettings))
    status.textColor = .secondaryLabelColor
    let stack = NSStackView(views: [head, icon, status, open])
    stack.orientation = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView?.addSubview(stack)
    if let view = contentView {
      NSLayoutConstraint.activate([
        stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      ])
    }
  }
  @objc private func openSettings() {
    let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
  }
  func show() {
    status.stringValue = String(localized: "已經在清單裡的話，把開關打開就好")
    if let area = NSScreen.main?.visibleFrame {
      setFrameOrigin(NSPoint(x: area.maxX - frame.width - 24, y: area.midY - frame.height / 2))
    }
    orderFrontRegardless()
  }
  func begin() {
    openSettings()
    show()
    watch?.cancel()
    watch = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(700))
        guard let self, isVisible else { return }
        if CursorTarget.trusted(prompt: false) {
          status.stringValue = String(localized: "好了，接下來講的字會直接打進游標")
          try? await Task.sleep(for: .seconds(2))
          orderOut(nil)
          return
        }
      }
    }
  }
}
