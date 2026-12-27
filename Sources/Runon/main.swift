import AppKit
import Carbon.HIToolbox
import RunonCore

// ⌥Space belongs to the ChatGPT app. Override with
// `defaults write com.operonlab.runon hotKey z` (one letter, always with ⌥).
enum HotKey {
  static let codes: [String: Int] = [
    "a": kVK_ANSI_A, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "g": kVK_ANSI_G, "q": kVK_ANSI_Q,
    "r": kVK_ANSI_R, "s": kVK_ANSI_S, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
    "z": kVK_ANSI_Z,
  ]
  static let letter: String = {
    let saved = UserDefaults.standard.string(forKey: "hotKey")?.lowercased() ?? "z"
    return codes[saved] == nil ? "z" : saved
  }()
  static var code: UInt32 { UInt32(codes[letter]!) }
  static var label: String { "⌥" + letter.uppercased() }
}

@MainActor final class VoiceApp: NSObject, NSApplicationDelegate, NSTextViewDelegate {
  let panel = DraftPanel()
  let cursor = CursorTarget()
  lazy var outbox = Outbox(
    deliver: { [weak self] text in
      try await self?.cursor.paste(text)
      self?.record("typed", String(text.count))
    },
    gaveUp: { [weak self] text, error in self?.undelivered(text, error) })
  let guide = PermissionGuide()
  let notice = NSMenuItem(title: "", action: nil, keyEquivalent: "")
  var guided = false
  var live = StableText()
  var began = Date()
  lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  var key: EventHotKeyRef?
  var transcript: Transcript?
  var source: (any InputSource)?
  var log: EventLog?
  var lastVoice = ContinuousClock.now
  var idle: Task<Void, Never>?
  var hasAudio = false
  var stopping: String?
  var locked = false
  var quitting = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    notice.isHidden = true
    menu.addItem(notice)
    for (title, action) in [
      ("打開視窗：字典、沒送出的字", #selector(show)), ("停止／繼續  \(HotKey.label)", #selector(toggle)),
      ("開啟直接輸入的權限…", #selector(permission)), ("結束", #selector(quit)),
    ] {
      menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    item.menu = menu
    NSApp.mainMenu = editMenu()
    panel.onSent = { [weak self] in self?.panel.clearDraft() }
    lamp("■ 停止")
    if CommandLine.arguments.contains("--lamp-preview") {
      began = Date()
      lamp("● 收音中")
      Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
        Task { @MainActor in self.tick() }
      }
      return
    }
    panel.toggle.target = self
    panel.toggle.action = #selector(toggle)
    do {
      log = try EventLog()
      let dict = try UserDictionary()
      panel.dictionary = dict
      let saved = try Transcript(TextPipeline(dict))
      transcript = saved
      panel.editor.string = saved.draft
      panel.editor.delegate = self
      panel.showMessage("\(HotKey.label) 開始收音 · 已載入 \(saved.segments.count) 段定稿")
    } catch { warn("無法開啟資料，已禁止收音。" + error.localizedDescription) }
    let workspace = NSWorkspace.shared.notificationCenter
    workspace.addObserver(
      self, selector: #selector(switched), name: NSWorkspace.didActivateApplicationNotification,
      object: nil)
    workspace.addObserver(
      self, selector: #selector(lock), name: NSWorkspace.sessionDidResignActiveNotification,
      object: nil)
    workspace.addObserver(
      self, selector: #selector(unlock), name: NSWorkspace.sessionDidBecomeActiveNotification,
      object: nil)
    let center = DistributedNotificationCenter.default()
    center.addObserver(
      self, selector: #selector(lock), name: .init("com.apple.screenIsLocked"), object: nil,
      suspensionBehavior: .deliverImmediately)
    center.addObserver(
      self, selector: #selector(unlock), name: .init("com.apple.screenIsUnlocked"), object: nil,
      suspensionBehavior: .deliverImmediately)
    registerKey()
    Task { await recover() }
  }
  // Audio still on disk means the last run died before its text was done.
  func recover() async {
    do {
      for folder in try Leftover.folders() {
        if let audio = try Leftover.join(folder) {
          let file = AudioFileSource(url: audio, vocabulary: panel.dictionary?.vocabulary ?? [])
          var text = ""
          let reading = Task { await file.start() }
          for await event in file.events {
            if case .final(let raw, _) = event { text += try transcript?.preview(raw) ?? raw }
            if case .status(.failed(let reason)) = event { throw VoiceError(reason) }
          }
          await reading.value
          if !text.isEmpty {
            panel.append(text)
            try transcript?.edit(panel.editor.string)
            record("recovered text", String(text.count))
            warn("上次沒有正常結束，救回的字在視窗裡")
          }
        }
        try FileManager.default.removeItem(at: folder)
      }
    } catch {
      record("recoverFailed", error.localizedDescription)
      warn("上次的錄音救不回來，檔案還留著：" + error.localizedDescription)
    }
  }
  // Without a main menu an agent app gets no standard editing shortcuts.
  func editMenu() -> NSMenu {
    let edit = NSMenu(title: "編輯")
    for (title, action, key) in [
      ("還原", Selector(("undo:")), "z"), ("重做", Selector(("redo:")), "Z"),
      ("剪下", #selector(NSText.cut(_:)), "x"), ("拷貝", #selector(NSText.copy(_:)), "c"),
      ("貼上", #selector(NSText.paste(_:)), "v"), ("全選", #selector(NSText.selectAll(_:)), "a"),
    ] {
      edit.addItem(withTitle: title, action: action, keyEquivalent: key)
    }
    let main = NSMenu()
    let holder = NSMenuItem()
    holder.submenu = edit
    main.addItem(holder)
    return main
  }
  func textDidChange(_ notification: Notification) {
    do { try transcript?.edit(panel.editor.string) } catch {
      warn("無法儲存草稿編輯 " + error.localizedDescription)
    }
  }
  func registerKey() {
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    var result = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, _ in
        Task { @MainActor in (NSApp.delegate as? VoiceApp)?.toggle() }
        return noErr
      }, 1, &type, nil, nil)
    if result == noErr {
      result = RegisterEventHotKey(
        HotKey.code, UInt32(optionKey),
        EventHotKeyID(signature: 0x564F_4943, id: 1), GetApplicationEventTarget(), 0, &key)
    }
    if result != noErr {
      let reason =
        result == -9878
        ? "快捷鍵已被占用" : NSError(domain: NSOSStatusErrorDomain, code: Int(result)).localizedDescription
      warn("\(HotKey.label) 註冊失敗（\(result)）\(reason)")
    }
  }
  // Never opens a window: the user is typing somewhere else. The menu bar carries it.
  func warn(_ message: String) {
    panel.showMessage(message)
    notice.title = "⚠ " + message
    notice.isHidden = false
    mark()
  }
  func mark() {
    if !shown.hasSuffix(" !") { lamp(shown + " !") }
  }
  func lamp(_ label: String) {
    let on = label.hasPrefix("●")
    let button = item.button
    button?.wantsLayer = true
    button?.layer?.cornerRadius = 5
    button?.layer?.backgroundColor = on ? NSColor.systemRed.cgColor : nil
    button?.attributedTitle = NSAttributedString(
      string: " \(label) ",
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: on ? .bold : .regular),
        .foregroundColor: on ? NSColor.white : NSColor.labelColor,
      ])
    shown = label
    switch label.first {
    case "●": pill.show(label, color: .systemRed)
    case "⚠", "◌": pill.show(label, color: .systemOrange)
    case "○": pill.show(label, color: .darkGray, quiet: true)
    default: pill.hide()
    }
  }
  var shown = ""
  let pill = Lamp()
  func tick() {
    guard shown.hasPrefix("●") || shown.hasPrefix("○") else { return }
    if CapturePolicy.isResting(voiceGap: lastVoice.duration(to: .now)) {
      if !shown.hasPrefix("○") {
        record("rest")
        lamp("○ 待命，直接講就好")
      }
      return
    }
    // The clock counts this stretch of talking, not the time the microphone has been open.
    if shown.hasPrefix("○") {
      record("awake")
      began = Date()
    }
    let seconds = Int(Date().timeIntervalSince(began))
    let bad = shown.hasSuffix("!") ? " !" : ""
    lamp(String(format: "● 收音中 %d:%02d", seconds / 60, seconds % 60) + bad)
  }
  func record(_ kind: String, _ value: String = "-") {
    do { try log?.write(kind, value) } catch { warn("事件記錄失敗 " + error.localizedDescription) }
  }
  @objc func switched(_ notification: Notification) {
    guard hasAudio, stopping == nil else { return }
    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    record("app", app?.bundleIdentifier ?? "unknown")
  }
  @objc func lock(_ notification: Notification) {
    locked = true
    stop("鎖屏")
  }
  @objc func unlock(_ notification: Notification) { locked = false }
  @objc func show() { panel.orderFrontRegardless() }
  @objc func permission() { guide.begin() }
  @objc func quit() { NSApp.terminate(nil) }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard source != nil else { return .terminateNow }
    quitting = true
    stop("結束程式")
    return .terminateLater
  }
  @objc func toggle() {
    guard !locked, stopping == nil, let transcript else { return }
    if source != nil {
      stop("手動")
      return
    }
    let mic = AppleSpeechSource()
    mic.onVoice = { [weak self] in self?.lastVoice = .now }
    mic.vocabulary = { [weak self] in self?.panel.dictionary?.vocabulary ?? [] }
    mic.undelivered = { [weak self, weak transcript] in
      guard let self, let transcript else { return true }
      return !outbox.isEmpty || transcript.partials.values.contains { !$0.isEmpty }
    }
    source = mic
    lastVoice = .now
    live = StableText()
    record("prepare")
    lamp("◌ 準備")
    panel.toggle.title = "停止"
    panel.showMessage("準備中，請等選單列顯示收音")
    notice.isHidden = true
    if !CursorTarget.trusted(prompt: false) && !guided {
      guided = true
      guide.begin()
    }
    idle = Task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(150))
        if Task.isCancelled { return }
        tick()
        let ready = live.take(at: .now)
        if !ready.isEmpty { deliver(ready) }
        if CapturePolicy.shouldStop(voiceGap: lastVoice.duration(to: .now)) {
          stop("待命三十分鐘")
          return
        }
      }
    }
    Task {
      for await event in mic.events {
        do {
          if case .partial(let text, _) = event {
            live.update(try transcript.preview(text), at: .now)
          }
          if let segment = try transcript.consume(event) {
            deliver(live.finish(segment.processed))
            panel.suggestions.stringValue = transcript.suggestions.map {
              "\($0.variant) → \($0.canonical)"
            }.joined(separator: "　")
            record("final", String(segment.raw.count))
          }
          panel.preview.stringValue = transcript.partials.values.joined()
        } catch {
          if case .final(let raw, _) = event { panel.append(raw) }
          stop("資料寫入失敗")
          warn("定稿儲存失敗，請複製備份。" + error.localizedDescription)
        }
        if case .status(let status) = event {
          switch status {
          case .listening, .recovered:
            if !hasAudio {
              record("start")
              hasAudio = true
              began = Date()
              NSSound(named: "Tink")?.play()
              lastVoice = .now
            }
            record(status == .listening ? "listening" : "recovered")
            lamp("● 收音中")
            panel.showMessage("收音中 · 下方顯示即時辨識，定稿可直接編輯")
          case .stalled:
            record("stalled")
            lamp("⚠ 中斷")
            panel.showMessage("收音或辨識中斷，正在重試")
          case .failed(let reason):
            record("failed")
            warn(reason)
            stopping = "失敗"
          case .stopped: record("stopped")
          }
        }
      }
      hasAudio = false
      await outbox.drain()
      record("stop", stopping ?? "串流結束")
      idle?.cancel()
      NSSound(named: "Pop")?.play()
      source = nil
      stopping = nil
      lamp("■ 停止")
      if !notice.isHidden { mark() }
      panel.toggle.title = "繼續"
      panel.toggle.isEnabled = true
      if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }
    Task { await mic.start() }
  }
  // The draft only holds what could not be delivered.
  func deliver(_ text: String) {
    guard !text.isEmpty else { return }
    guard !panel.isKeyWindow else {
      panel.append(text)
      return
    }
    do { try transcript?.edit(panel.editor.string) } catch { record("draftFailed") }
    outbox.add(text)
  }
  func undelivered(_ text: String, _ error: Error) {
    panel.append(text)
    do { try transcript?.edit(panel.editor.string) } catch { record("draftFailed") }
    record("undelivered", error.localizedDescription)
    warn("有字沒送出去，在視窗裡：" + error.localizedDescription)
  }
  func stop(_ reason: String) {
    guard let source, stopping == nil else { return }
    stopping = reason
    record("stopRequested", reason)
    panel.toggle.isEnabled = false
    panel.showMessage("已停止 · " + reason)
    lamp("■ 停止")
    Task { await source.stop() }
  }
}

if CommandLine.arguments.dropFirst().first == "session-report" {
  let path = CommandLine.arguments.dropFirst(2).first
  try EventLog.report(path.map { URL(filePath: $0) } ?? EventLog.url)
} else {
  let app = NSApplication.shared
  let delegate = VoiceApp()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  app.run()
}
