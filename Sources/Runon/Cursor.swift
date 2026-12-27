import AppKit
import Carbon.HIToolbox
import RunonCore

// Pastes into whatever has the keyboard focus.
@MainActor final class CursorTarget {
  private var saved: [NSPasteboardItem]?
  private var mine = 0
  private var restoring: Task<Void, Never>?

  static func trusted(prompt: Bool) -> Bool {
    AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
  }

  private static func canType() -> Bool {
    func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
      var found: CFTypeRef?
      let result = AXUIElementCopyAttributeValue(element, name as CFString, &found)
      return result == .success ? found : nil
    }
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.3)
    var focus = value(system, kAXFocusedUIElementAttribute)
    let front = NSWorkspace.shared.frontmostApplication
    if focus == nil, let front {
      let app = AXUIElementCreateApplication(front.processIdentifier)
      AXUIElementSetMessagingTimeout(app, 0.3)
      focus = value(app, kAXFocusedUIElementAttribute)
    }
    var role: String?
    var editable: DarwinBoolean = false
    var owner = front?.bundleIdentifier
    if let focus, CFGetTypeID(focus) == AXUIElementGetTypeID() {
      let element = focus as! AXUIElement
      role = value(element, kAXRoleAttribute) as? String
      AXUIElementIsAttributeSettable(
        element, kAXSelectedTextRangeAttribute as CFString, &editable)
      var pid: pid_t = 0
      if AXUIElementGetPid(element, &pid) == .success {
        owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? owner
      }
    }
    return TypingPlace.accepts(role: role, editable: editable.boolValue, app: owner)
  }

  func paste(_ raw: String) async throws {
    // A newline could submit a prompt or run a shell command.
    let text = raw.split(whereSeparator: \.isNewline).joined(separator: " ")
    guard !text.isEmpty else { return }
    guard Self.trusted(prompt: false) else { throw VoiceError(String(localized: "還沒開啟「輔助使用」權限")) }
    guard !IsSecureEventInputEnabled() else { throw VoiceError(String(localized: "目前是密碼欄或安全輸入")) }
    guard Self.canType() else { throw VoiceError(String(localized: "這裡沒有可以打字的地方")) }
    let held: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
    guard CGEventSource.flagsState(.hidSystemState).isDisjoint(with: held),
      let source = CGEventSource(stateID: .privateState),
      let down = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
      let up = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false),
      let release = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: false)
    else { throw VoiceError(String(localized: "還按著 ⌘、⌥、⌃ 或 ⇧")) }
    let board = NSPasteboard.general
    restoring?.cancel()
    // Keep the user's clipboard once per burst, not our own previous chunk.
    if saved == nil || board.changeCount != mine {
      saved = (board.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for type in item.types {
          if let data = item.data(forType: type) { copy.setData(data, forType: type) }
        }
        return copy
      }
    }
    let item = NSPasteboardItem()
    item.setString(text, forType: .string)
    // Tells clipboard managers not to keep it.
    item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
    board.clearContents()
    guard board.writeObjects([item]) else { throw VoiceError(String(localized: "寫入剪貼簿失敗")) }
    mine = board.changeCount
    down.flags = .maskCommand
    up.flags = .maskCommand
    // Without the release the system keeps reporting Command as held after our own paste, and
    // the check above then blocks the next one. The session tap leaves the hardware state alone.
    release.flags = []
    for event in [down, up, release] { event.post(tap: .cgSessionEventTap) }
    // The next chunk must not replace the clipboard before this one has been read.
    try await Task.sleep(for: .milliseconds(120))
    restoring = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(700))
      guard !Task.isCancelled, let self else { return }
      // Someone else copied meanwhile: theirs wins.
      if board.changeCount == mine {
        board.clearContents()
        if let saved, !saved.isEmpty { board.writeObjects(saved) }
      }
      saved = nil
    }
  }
}
