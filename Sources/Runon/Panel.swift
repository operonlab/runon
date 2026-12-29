import AppKit
import RunonCore

final class DraftPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  let editor = NSTextView()
  let preview = NSTextField(wrappingLabelWithString: "")
  let message = NSTextField(labelWithString: "")
  let suggestions = NSTextField(labelWithString: "")
  let toggle = NSButton(title: String(localized: "繼續"), target: nil, action: nil)
  private let changesBox = NSStackView()
  private let changesRows = NSStackView()
  private var recentChanges: [SoundFixChange] = []
  private let panes = NSPopUpButton()
  var dictionary: UserDictionary?
  var onSent: (() -> Void)?
  var onIgnore: ((String) -> Void)?
  var onAddToDictionary: ((String) -> Void)?
  var onChangesUpdated: (([SoundFixChange]) -> Void)?

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 610, height: 410),
      styleMask: [.titled, .closable, .nonactivatingPanel, .resizable], backing: .buffered,
      defer: false)
    title = String(localized: "語音草稿")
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
    scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
    scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
    preview.textColor = .secondaryLabelColor
    preview.maximumNumberOfLines = 2
    preview.heightAnchor.constraint(equalToConstant: 40).isActive = true
    for label in [message, suggestions, preview] {
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    let changesTitle = NSTextField(labelWithString: String(localized: "剛才依發音改的字"))
    changesTitle.font = .systemFont(ofSize: 12, weight: .medium)
    changesTitle.textColor = .secondaryLabelColor
    changesRows.orientation = .vertical
    changesRows.alignment = .leading
    changesRows.spacing = 4
    changesBox.orientation = .vertical
    changesBox.alignment = .leading
    changesBox.spacing = 4
    changesBox.addArrangedSubview(changesTitle)
    changesBox.addArrangedSubview(changesRows)
    changesBox.isHidden = true
    panes.addItem(withTitle: String(localized: "請更新 pane"))
    panes.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    var buttons = [
      toggle, button(String(localized: "清空"), #selector(clear)),
      button(String(localized: "複製"), #selector(copyDraft)),
      button(String(localized: "加進字典…"), #selector(addToDictionary)),
    ]
    if TmuxPaneTarget.isAvailable {
      buttons += [
        button(String(localized: "更新 pane"), #selector(refresh)), panes,
        button(String(localized: "送到 tmux"), #selector(send)),
      ]
    }
    let commands = NSStackView(views: buttons)
    let stack = NSStackView(views: [message, scroll, preview, suggestions, changesBox, commands])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 9
    stack.translatesAutoresizingMaskIntoConstraints = false
    guard let view = contentView else { return }
    view.addSubview(stack)
    for row in stack.arrangedSubviews {
      row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    changesRows.widthAnchor.constraint(equalTo: changesBox.widthAnchor).isActive = true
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
  func append(_ text: String, highlights: [NSRange] = []) {
    let ranges = editor.selectedRanges
    let piece = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: NSFont.systemFont(ofSize: 17), .foregroundColor: NSColor.textColor,
      ])
    let length = (text as NSString).length
    for range in highlights where range.location >= 0 && range.length > 0
      && range.location + range.length <= length
    {
      piece.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
    }
    editor.textStorage?.append(piece)
    editor.selectedRanges = ranges
  }
  func recordChanges(_ changes: [SoundFixChange]) {
    var updated = recentChanges
    for change in changes.reversed() {
      updated.removeAll { $0.original == change.original && $0.replacement == change.replacement }
      updated.insert(change, at: 0)
    }
    recentChanges = Array(updated.prefix(3))
    renderChanges()
    onChangesUpdated?(recentChanges)
  }
  func setRecentChanges(_ changes: [SoundFixChange]) {
    recentChanges = Array(changes.prefix(3))
    renderChanges()
  }
  private func renderChanges() {
    for view in changesRows.arrangedSubviews {
      changesRows.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    guard !recentChanges.isEmpty else {
      changesBox.isHidden = true
      return
    }
    for (index, change) in recentChanges.enumerated() {
      let label = NSTextField(labelWithString: "\(change.original) → \(change.replacement)")
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let ignore = NSButton(
        title: String(localized: "別再改這個"), target: self, action: #selector(ignoreChange(_:)))
      ignore.tag = index
      ignore.bezelStyle = .rounded
      ignore.controlSize = .small
      ignore.setContentHuggingPriority(.required, for: .horizontal)
      ignore.setAccessibilityLabel(String(localized: "別再改這個：\(change.original)"))
      let row = NSStackView(views: [label, ignore])
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 8
      row.distribution = .gravityAreas
      changesRows.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: changesRows.widthAnchor).isActive = true
    }
    changesBox.isHidden = false
  }
  @objc private func ignoreChange(_ sender: NSButton) {
    guard sender.tag >= 0, sender.tag < recentChanges.count else { return }
    let word = recentChanges[sender.tag].original
    onIgnore?(word)
    recentChanges.removeAll { $0.original == word }
    renderChanges()
    onChangesUpdated?(recentChanges)
  }
  @objc private func addToDictionary() {
    let word = (editor.string as NSString).substring(with: editor.selectedRange())
      .trimmingCharacters(in: .whitespacesAndNewlines)
    onAddToDictionary?(word)
  }
  @objc private func clear() {
    guard !editor.string.isEmpty else { return }
    clearDraft()
    showMessage(String(localized: "已清空，⌘Z 可以救回來"))
  }
  @objc private func copyDraft() {
    do {
      try ClipboardTarget().send(editor.string)
      showMessage(String(localized: "已複製定稿"))
    } catch { showMessage(error.localizedDescription) }
  }
  @objc private func refresh() {
    panes.removeAllItems()
    panes.addItem(withTitle: String(localized: "選擇 pane"))
    do { panes.addItems(withTitles: try TmuxPaneTarget.panes()) } catch {
      showMessage(error.localizedDescription)
    }
  }
  @objc private func send() {
    guard panes.indexOfSelectedItem > 0,
      let id = panes.titleOfSelectedItem?.split(separator: " ").first
    else {
      showMessage(String(localized: "請更新並選擇 pane"))
      return
    }
    do {
      try TmuxPaneTarget(pane: String(id)).send(editor.string)
      onSent?()
      showMessage(String(localized: "已貼到 \(String(id))，還沒按 Enter。草稿已清空，⌘Z 可復原"))
    } catch { showMessage(error.localizedDescription) }
  }
}
