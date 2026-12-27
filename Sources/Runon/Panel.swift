import AppKit
import RunonCore

final class DraftPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  let editor = NSTextView()
  let preview = NSTextField(wrappingLabelWithString: "")
  let message = NSTextField(labelWithString: "")
  let suggestions = NSTextField(labelWithString: "")
  let toggle = NSButton(title: "繼續", target: nil, action: nil)
  private let panes = NSPopUpButton()
  private let original = NSTextField()
  private let replacement = NSTextField()
  private let mode = NSPopUpButton()
  var dictionary: UserDictionary?
  var onSent: (() -> Void)?

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 610, height: 410),
      styleMask: [.titled, .closable, .nonactivatingPanel, .resizable], backing: .buffered,
      defer: false)
    title = "語音草稿"
    level = .floating
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    minSize = NSSize(width: 610, height: 420)
    center()
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    editor.isRichText = false
    editor.isVerticallyResizable = true
    editor.autoresizingMask = .width
    editor.textContainer?.widthTracksTextView = true
    editor.textContainerInset = NSSize(width: 8, height: 8)
    editor.font = .systemFont(ofSize: 17)
    editor.allowsUndo = true
    scroll.documentView = editor
    preview.textColor = .secondaryLabelColor
    preview.maximumNumberOfLines = 2
    preview.heightAnchor.constraint(equalToConstant: 40).isActive = true
    for label in [message, suggestions, preview] {
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    original.placeholderString = "原字（繁體）"
    replacement.placeholderString = "改成"
    mode.addItems(withTitles: ["只提示", "直接換"])
    panes.addItem(withTitle: "請更新 pane")
    panes.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let commands = NSStackView(views: [
      toggle, button("清空", #selector(clear)), button("複製", #selector(copyDraft)),
      button("更新 pane", #selector(refresh)), panes, button("送到 tmux", #selector(send)),
    ])
    let form = NSStackView(views: [
      button("選取詞 →", #selector(fillDictionaryForm)), original, replacement, mode,
      button("儲存詞條", #selector(save)),
    ])
    original.widthAnchor.constraint(equalTo: replacement.widthAnchor).isActive = true
    let stack = NSStackView(views: [message, scroll, preview, suggestions, commands, form])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 9
    stack.translatesAutoresizingMaskIntoConstraints = false
    guard let view = contentView else { return }
    view.addSubview(stack)
    for row in stack.arrangedSubviews {
      row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
    ])
  }
  private func button(_ title: String, _ action: Selector) -> NSButton {
    NSButton(title: title, target: self, action: action)
  }
  func showMessage(_ text: String) {
    message.stringValue = text
    message.toolTip = text
  }
  // Goes through the text view so that undo brings the sent draft back.
  func clearDraft() {
    let all = NSRange(location: 0, length: (editor.string as NSString).length)
    guard editor.shouldChangeText(in: all, replacementString: "") else { return }
    editor.replaceCharacters(in: all, with: "")
    editor.didChangeText()
  }
  func append(_ text: String) {
    let ranges = editor.selectedRanges
    editor.textStorage?.append(
      NSAttributedString(
        string: text,
        attributes: [
          .font: NSFont.systemFont(ofSize: 17), .foregroundColor: NSColor.textColor,
        ]))
    editor.selectedRanges = ranges
  }
  @objc private func fillDictionaryForm() {
    let word = (editor.string as NSString).substring(with: editor.selectedRange())
    guard !word.isEmpty else {
      showMessage("請先選取草稿中的詞")
      return
    }
    original.stringValue = word
    let entry = dictionary?.entries.first { $0.variant == word }
    replacement.stringValue = entry?.canonical ?? ""
    mode.selectItem(at: entry?.mode == .auto ? 1 : 0)
    makeFirstResponder(replacement)
  }
  @objc private func save() {
    do {
      guard let dictionary else { throw VoiceError("字典無法載入") }
      try dictionary.upsert(
        .init(
          original.stringValue, replacement.stringValue,
          mode: mode.indexOfSelectedItem == 1 ? .auto : .suggest))
      showMessage("詞條已儲存，從下一段生效")
    } catch { showMessage(error.localizedDescription) }
  }
  @objc private func clear() {
    guard !editor.string.isEmpty else { return }
    clearDraft()
    showMessage("已清空，⌘Z 可以救回來")
  }
  @objc private func copyDraft() {
    do {
      try ClipboardTarget().send(editor.string)
      showMessage("已複製定稿")
    } catch { showMessage(error.localizedDescription) }
  }
  @objc private func refresh() {
    panes.removeAllItems()
    panes.addItem(withTitle: "選擇 pane")
    do { panes.addItems(withTitles: try TmuxPaneTarget.panes()) } catch {
      showMessage(error.localizedDescription)
    }
  }
  @objc private func send() {
    guard panes.indexOfSelectedItem > 0,
      let id = panes.titleOfSelectedItem?.split(separator: " ").first
    else {
      showMessage("請更新並選擇 pane")
      return
    }
    do {
      try TmuxPaneTarget(pane: String(id)).send(editor.string)
      onSent?()
      showMessage("已貼到 \(id)，還沒按 Enter。草稿已清空，⌘Z 可復原")
    } catch { showMessage(error.localizedDescription) }
  }
}
