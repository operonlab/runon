import AppKit
import Carbon.HIToolbox
import RunonCore

// ⌥Space belongs to the ChatGPT app. Override with
// `defaults write com.operonlab.runon hotKey z` and `switchKey x` (one letter, always with ⌥).
enum HotKey: UInt32 {
  case toggle = 1
  case flip = 2
  static let codes: [String: Int] = [
    "a": kVK_ANSI_A, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "g": kVK_ANSI_G, "q": kVK_ANSI_Q,
    "r": kVK_ANSI_R, "s": kVK_ANSI_S, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
    "z": kVK_ANSI_Z,
  ]
  private static func saved(_ key: String, _ fallback: String) -> String {
    let letter = UserDefaults.standard.string(forKey: key)?.lowercased() ?? fallback
    return codes[letter] == nil ? fallback : letter
  }
  var letter: String {
    let main = Self.saved("hotKey", "z")
    if self == .toggle { return main }
    let other = Self.saved("switchKey", "x")
    // Both on one key: the start key wins and this one moves aside.
    return other != main ? other : main == "x" ? "z" : "x"
  }
  var code: UInt32 { UInt32(Self.codes[letter]!) }
  var label: String { "⌥" + letter.uppercased() }
}

@MainActor final class VoiceApp: NSObject, NSApplicationDelegate, NSTextViewDelegate, NSMenuDelegate {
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
  var keys: [HotKey: EventHotKeyRef] = [:]
  let choice = LanguageChoice()
  let languageItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
  let flipItem = NSMenuItem(title: "", action: #selector(flip), keyEquivalent: "")
  let soundFix = SoundFix()
  let ignoreStore = SoundFixIgnoreStore()
  let soundFixItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
  var soundFixStatus: SoundFixStatus = .missing
  let soundFixKey = "soundFixEnabled"
  var soundFixEnabled: Bool {
    get { UserDefaults.standard.bool(forKey: soundFixKey) }
    set { UserDefaults.standard.set(newValue, forKey: soundFixKey) }
  }
  var mic: AppleSpeechSource?
  var preparing = false
  var fetching: (task: Task<Void, Never>, language: Locale, start: Bool)?
  var flashing: Task<Void, Never>?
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
    menu.autoenablesItems = false
    menu.delegate = self
    notice.isHidden = true
    notice.isEnabled = false
    menu.addItem(notice)
    func add(_ title: String, _ action: Selector) {
      menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    add(String(localized: "停止／繼續") + "  " + HotKey.toggle.label, #selector(toggle))
    languageItem.submenu = choice.menu
    menu.addItem(languageItem)
    flipItem.target = self
    flipItem.isHidden = true
    menu.addItem(flipItem)
    soundFixItem.target = self
    soundFixItem.action = #selector(toggleSoundFix)
    updateSoundFixMenu()
    menu.addItem(soundFixItem)
    add(String(localized: "打開視窗：字典、沒送出的字"), #selector(show))
    add(String(localized: "開啟直接輸入的權限…"), #selector(permission))
    menu.addItem(.separator())
    add(String(localized: "結束"), #selector(quit))
    item.menu = menu
    NSApp.mainMenu = editMenu()
    panel.onSent = { [weak self] in self?.panel.clearDraft() }
    panel.onIgnore = { [weak self] word in self?.ignoreSoundFixWord(word) }
    soundFix.setOnDisabled { [weak self] in
      Task { @MainActor in
        self?.panel.showMessage(String(localized: "發音校正連續失敗 3 次，這次收音已暫停使用"))
      }
    }
    lamp(stoppedLabel)
    if misplaced() { return }
    if CommandLine.arguments.contains("--preview") {
      preview(menu)
      return
    }
    panel.toggle.target = self
    panel.toggle.action = #selector(toggle)
    do {
      log = try EventLog()
      let dict = try UserDictionary()
      panel.dictionary = dict
      let saved = try Transcript(TextPipeline(dict, soundFix: soundFix, ignoreStore: ignoreStore))
      transcript = saved
      panel.editor.string = saved.draft
      panel.editor.delegate = self
      panel.showMessage(String(localized: "按 \(HotKey.toggle.label) 開始收音"))
    } catch { warn(String(localized: "無法開啟資料，已禁止收音。") + " " + error.localizedDescription) }
    Task { await refreshSoundFixStatus() }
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
    registerKeys()
    choice.onSecond = { [weak self] in self?.secondChanged($0) }
    Task {
      await choice.load()
      showLanguage()
      await recover()
    }
  }
  // Shows the lamp and the window and prints the menu, without the microphone or the shortcuts.
  func preview(_ menu: NSMenu) {
    lamp(withTag("● " + String(localized: "收音中")))
    Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
      Task { @MainActor in self.tick() }
    }
    // For the pictures in the README.
    let arguments = UserDefaults.standard
    panel.editor.string = arguments.string(forKey: "previewText") ?? ""
    panel.orderFrontRegardless()
    if arguments.bool(forKey: "previewGuide") { guide.show() }
    func write(_ menu: NSMenu, _ indent: String) {
      for item in menu.items where !item.isHidden {
        print(indent + (item.isSeparatorItem ? "—" : (item.state == .on ? "✓ " : "") + item.title))
        if let below = item.submenu { write(below, indent + "    ") }
      }
    }
    print("Accessibility", CursorTarget.trusted(prompt: false))
    Task {
      await choice.load()
      languageItem.title = String(localized: "聽寫語言：\(choice.name(choice.primary))")
      if let other = choice.other(than: active) {
        flipItem.isHidden = false
        flipItem.title =
          String(localized: "切換成 \(choice.name(other))") + "  " + HotKey.flip.label
      }
      write(menu, "")
      fflush(stdout)
    }
  }
  var stoppedLabel: String { "■ " + String(localized: "已停止") }
  // Permissions stick to the place the app runs from. On the disk image, or in the hidden copy
  // macOS runs a fresh download from, they would be lost the next time.
  func misplaced() -> Bool {
    let path = Bundle.main.bundlePath
    guard path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/Runon") else {
      return false
    }
    let alert = NSAlert()
    alert.messageText = String(localized: "先把 Runon 拖進「應用程式」檔案夾")
    alert.informativeText = String(localized: "再從那裡打開。從磁碟映像檔直接執行，給過的權限留不住。")
    alert.addButton(withTitle: String(localized: "結束"))
    NSApp.activate()
    alert.runModal()
    NSApp.terminate(nil)
    return true
  }

  func menuWillOpen(_ menu: NSMenu) {
    Task { await refreshSoundFixStatus() }
  }
  func refreshSoundFixStatus() async {
    soundFixStatus = await soundFix.checkStatusAsync()
    updateSoundFixMenu()
  }
  func updateSoundFixMenu() {
    let base = String(localized: "沒教過的錯字也校正")
    switch soundFixStatus {
    case .available:
      soundFixItem.title = base
      soundFixItem.isEnabled = true
      soundFixItem.state = soundFixEnabled ? .on : .off
    case .missing:
      soundFixItem.title = String(localized: "沒教過的錯字也校正（要先安裝 phonofix）")
      soundFixItem.isEnabled = false
      soundFixItem.state = .off
    case .outdated:
      soundFixItem.title = String(localized: "沒教過的錯字也校正（phonofix 要更新）")
      soundFixItem.isEnabled = false
      soundFixItem.state = .off
    }
  }
  @objc func toggleSoundFix() {
    guard case .available = soundFixStatus else { return }
    soundFixEnabled.toggle()
    updateSoundFixMenu()
    if source != nil {
      if soundFixEnabled {
        startSoundFixIfEnabled()
      } else {
        soundFix.stop()
      }
    }
  }
  func startSoundFixIfEnabled() {
    guard soundFixEnabled, let dict = panel.dictionary,
      case .available(let path, _) = soundFixStatus
    else {
      soundFix.stop()
      return
    }
    soundFix.start(
      enabled: true,
      entries: dict.entries,
      ignored: ignoreStore.load(),
      executablePath: path)
  }
  func ignoreSoundFixWord(_ word: String) {
    do {
      try ignoreStore.add(word)
      if let dict = panel.dictionary {
        soundFix.updateConfiguration(entries: dict.entries, ignored: ignoreStore.load())
      }
    } catch {
      panel.showMessage(String(localized: "無法儲存忽略清單") + " " + error.localizedDescription)
    }
  }
  // MARK: Language

  var active: Locale { mic?.language ?? choice.current }
  func showLanguage() {
    languageItem.title = String(localized: "聽寫語言：\(choice.name(choice.primary))")
    let other = choice.other(than: active)
    flipItem.isHidden = other == nil
    if let other {
      flipItem.title =
        String(localized: "切換成 \(choice.name(other))") + "  " + HotKey.flip.label
    }
    register(.flip, on: other != nil)
  }
  func secondChanged(_ second: Locale?) {
    showLanguage()
    // Fetched right away, so that the shortcut never has to wait.
    if let second, !choice.isInstalled(second) { fetch(second) }
  }
  @objc func flip() {
    guard !locked, stopping == nil, let next = choice.other(than: active) else { return }
    guard choice.isInstalled(next) else {
      fetch(next)
      return
    }
    choice.current = next
    record("language", Languages.id(next))
    if let mic {
      mic.change(to: next)
      if shown.hasPrefix("●") || shown.hasPrefix("○") { lamp(withTag(shown)) }
    } else {
      // Nothing is lit while stopped, so say briefly what the next start will listen for.
      pill.show(choice.tag(next) + "　" + choice.name(next), color: .darkGray)
      flashing?.cancel()
      flashing = Task {
        try? await Task.sleep(for: .milliseconds(1500))
        if !Task.isCancelled && shown.hasPrefix("■") { pill.hide() }
      }
    }
    showLanguage()
  }
  // Downloads a language once. The first start on a new Mac comes through here as well.
  func fetch(_ language: Locale, then start: Bool = false) {
    // A start that was waiting for another download still counts.
    let start = start || fetching?.start ?? false
    if let fetching {
      if choice.same(fetching.language, language) && fetching.start == start { return }
      fetching.task.cancel()
    }
    let name = Languages.localName(language)
    record("download", Languages.id(language))
    let task = Task {
      var failure: Error?
      do {
        try await Languages.download(
          language, keeping: [choice.primary, choice.second, active].compactMap { $0 }
        ) { [weak self] done in
          guard let self, !Task.isCancelled, mic == nil else { return }
          lamp("◌ " + String(localized: "下載\(name)") + " \(Int(done * 100))%")
        }
      } catch { failure = error }
      // Cancelled: whoever did that has taken over the lamp.
      if Task.isCancelled { return }
      fetching = nil
      await choice.refresh()
      if failure == nil && !choice.isInstalled(language) {
        failure = VoiceError(String(localized: "這個語言的辨識模型還沒下載"))
      }
      record(failure == nil ? "downloaded" : "downloadFailed", Languages.id(language))
      if mic == nil { lamp(stoppedLabel) }
      if let failure {
        warn(String(localized: "\(name)下載失敗，沒有開始收音。") + " " + failure.localizedDescription)
      } else if start {
        // The choice may have changed meanwhile.
        if choice.isInstalled(choice.current) { begin() } else { fetch(choice.current, then: true) }
      }
    }
    fetching = (task, language, start)
  }
  func withTag(_ label: String) -> String {
    let tag = choice.tag(active)
    guard let symbol = label.first else { return label }
    let words = label.dropFirst(2)
    let bare = words.split(separator: "　", maxSplits: 1).last.map(String.init) ?? String(words)
    return tag.isEmpty ? "\(symbol) \(bare)" : "\(symbol) \(tag)　\(bare)"
  }
  // Audio still on disk means the last run died before its text was done.
  func recover() async {
    let folders: [URL]
    do { folders = try Leftover.folders() } catch {
      record("recoverFailed", error.localizedDescription)
      return
    }
    // One that cannot be read must not keep the others from being tried.
    for folder in folders {
      do { try await recover(folder) } catch {
        record("recoverFailed", error.localizedDescription)
        warn(
          String(localized: "上次的錄音救不回來，檔案還留著。") + " " + error.localizedDescription)
      }
    }
  }
  func recover(_ folder: URL) async throws {
    var text = ""
    for (audio, language) in try Leftover.join(folder) {
      let file = AudioFileSource(
        url: audio, language: language.isEmpty ? choice.primary : Locale(identifier: language),
        vocabulary: panel.dictionary?.vocabulary ?? [])
      let reading = Task { await file.start() }
      var failure: String?
      for await event in file.events {
        if case .final(let raw, _) = event { text += try transcript?.preview(raw) ?? raw }
        if case .status(.failed(let reason)) = event { failure = reason }
      }
      await reading.value
      if let failure { throw VoiceError(failure) }
    }
    if !text.isEmpty {
      panel.append(text)
      try transcript?.edit(panel.editor.string)
      record("recovered text", String(text.count))
      warn(String(localized: "上次沒有正常結束，救回的字在視窗裡"))
    }
    try FileManager.default.removeItem(at: folder)
  }
  // Without a main menu an agent app gets no standard editing shortcuts.
  func editMenu() -> NSMenu {
    let edit = NSMenu(title: String(localized: "編輯"))
    for (title, action, key) in [
      (String(localized: "還原"), Selector(("undo:")), "z"), (String(localized: "重做"), Selector(("redo:")), "Z"),
      (String(localized: "剪下"), #selector(NSText.cut(_:)), "x"), (String(localized: "拷貝"), #selector(NSText.copy(_:)), "c"),
      (String(localized: "貼上"), #selector(NSText.paste(_:)), "v"), (String(localized: "全選"), #selector(NSText.selectAll(_:)), "a"),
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
      warn(String(localized: "無法儲存草稿") + " " + error.localizedDescription)
    }
  }
  func registerKeys() {
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let result = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        var pressed = EventHotKeyID()
        GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &pressed)
        let key = HotKey(rawValue: pressed.id)
        Task { @MainActor in
          let app = NSApp.delegate as? VoiceApp
          switch key {
          case .toggle: app?.toggle()
          case .flip: app?.flip()
          case nil: break
          }
        }
        return noErr
      }, 1, &type, nil, nil)
    if result != noErr { keyFailed(.toggle, result) }
    register(.toggle, on: true)
  }
  // The second key is taken only while there is a second language; otherwise it stays free.
  func register(_ which: HotKey, on: Bool) {
    if !on {
      if let old = keys.removeValue(forKey: which) { UnregisterEventHotKey(old) }
      return
    }
    guard keys[which] == nil else { return }
    var key: EventHotKeyRef?
    let result = RegisterEventHotKey(
      which.code, UInt32(optionKey), EventHotKeyID(signature: 0x5255_4E4F, id: which.rawValue),
      GetApplicationEventTarget(), 0, &key)
    keys[which] = key
    if result != noErr { keyFailed(which, result) }
  }
  func keyFailed(_ which: HotKey, _ result: OSStatus) {
    let reason =
      result == -9878
      ? String(localized: "已被其他 App 占用")
      : NSError(domain: NSOSStatusErrorDomain, code: Int(result)).localizedDescription
    warn(String(localized: "快捷鍵 \(which.label) 不能用：") + " " + reason)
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
  private static let bird: NSImage? = {
    let image = Bundle.main.image(forResource: "menu-36")
    image?.size = NSSize(width: 18, height: 18)
    return image
  }()
  // Black or white as the menu bar needs it, unless there is something to tell.
  func icon(_ color: NSColor?) -> NSImage? {
    guard let bird = Self.bird, let color else {
      Self.bird?.isTemplate = true
      return Self.bird
    }
    return NSImage(size: bird.size, flipped: false) {
      bird.draw(in: $0)
      color.setFill()
      $0.fill(using: .sourceIn)
      return true
    }
  }
  func lamp(_ label: String) {
    // Only a picture: the words are in the lamp. And menu bar managers tell items apart by title, so a
    // clock in it would look like another app every second.
    let alert = label.hasSuffix("!") || label.hasPrefix("⚠") || label.hasPrefix("◌")
    item.button?.image = icon(alert ? .systemOrange : label.hasPrefix("●") ? .systemRed : nil)
    item.button?.setAccessibilityTitle("Runon")
    item.button?.setAccessibilityValue(label)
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
        lamp(withTag("○ " + String(localized: "待命，直接講就好")))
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
    let clock = String(format: " %d:%02d", seconds / 60, seconds % 60)
    lamp(withTag("● " + String(localized: "收音中") + clock + bad))
  }
  func record(_ kind: String, _ value: String = "-") {
    do { try log?.write(kind, value) } catch { warn(String(localized: "事件記錄失敗") + " " + error.localizedDescription) }
  }
  @objc func switched(_ notification: Notification) {
    guard hasAudio, stopping == nil else { return }
    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    record("app", app?.bundleIdentifier ?? "unknown")
  }
  @objc func lock(_ notification: Notification) {
    locked = true
    stop("locked")
  }
  @objc func unlock(_ notification: Notification) { locked = false }
  @objc func show() { panel.orderFrontRegardless() }
  @objc func permission() { guide.begin() }
  @objc func quit() { NSApp.terminate(nil) }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    soundFix.stopAndWait()
    guard source != nil else { return .terminateNow }
    quitting = true
    stop("quit")
    // Whatever is left then is still on disk and becomes text at the next start.
    Task {
      try? await Task.sleep(for: .seconds(15))
      NSApp.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
  func applicationWillTerminate(_ notification: Notification) {
    soundFix.stopAndWait()
  }
  @objc func toggle() {
    guard !locked, stopping == nil, !preparing, transcript != nil else { return }
    if source != nil {
      stop("manual")
      return
    }
    if let fetching {
      fetching.task.cancel()
      self.fetching = nil
      record("downloadStopped", Languages.id(fetching.language))
      lamp(stoppedLabel)
      return
    }
    preparing = true
    Task {
      await choice.load()
      preparing = false
      if choice.isInstalled(choice.current) { begin() } else { fetch(choice.current, then: true) }
    }
  }
  func begin() {
    guard !locked, stopping == nil, source == nil, let transcript else { return }
    let mic = AppleSpeechSource(
      choice.current, vocabulary: { [weak self] in self?.panel.dictionary?.vocabulary ?? [] })
    self.mic = mic
    mic.onVoice = { [weak self] in self?.lastVoice = .now }
    mic.undelivered = { [weak self, weak transcript] in
      guard let self, let transcript else { return true }
      return !outbox.isEmpty || transcript.partials.values.contains { !$0.isEmpty }
    }
    source = mic
    lastVoice = .now
    live = StableText()
    startSoundFixIfEnabled()
    record("prepare")
    lamp("◌ " + String(localized: "準備"))
    panel.toggle.title = String(localized: "停止")
    panel.showMessage(String(localized: "準備中，請等選單列顯示收音"))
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
          stop("idle")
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
          if case .breath = event { live.breathe() }
          if let segment = try transcript.consume(event) {
            let added = live.finish(segment.processed)
            let highlights = SoundFix.highlightRanges(
              input: transcript.lastSoundFixInput,
              processed: segment.processed,
              deliveredTail: added,
              changes: transcript.lastChanges)
            deliver(added, highlights: highlights)
            if !transcript.lastChanges.isEmpty {
              panel.recordChanges(transcript.lastChanges)
            }
            panel.suggestions.stringValue = transcript.suggestions.map {
              "\($0.variant) → \($0.canonical)"
            }.joined(separator: "　")
            record("final", String(segment.raw.count))
          }
          panel.preview.stringValue = transcript.partials.values.joined()
        } catch {
          if case .final(let raw, _) = event { panel.append(raw) }
          stop("write-failed")
          warn(String(localized: "文字存檔失敗，請複製備份。") + " " + error.localizedDescription)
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
            lamp(withTag("● " + String(localized: "收音中")))
            panel.showMessage(String(localized: "收音中。下方是即時辨識，上方的字可以直接改"))
          case .stalled:
            record("stalled")
            lamp("⚠ " + String(localized: "中斷"))
            panel.showMessage(String(localized: "收音或辨識中斷，正在重試"))
          case .failed(let reason):
            record("failed")
            deliver(live.abandon())
            warn(reason)
            stopping = "failed"
          case .stopped: record("stopped")
          }
        }
      }
      hasAudio = false
      await outbox.drain()
      soundFix.stop()
      record("stop", stopping ?? "ended")
      idle?.cancel()
      NSSound(named: "Pop")?.play()
      await choice.refresh()
      source = nil
      self.mic = nil
      stopping = nil
      showLanguage()
      lamp(stoppedLabel)
      if !notice.isHidden { mark() }
      panel.toggle.title = String(localized: "繼續")
      panel.toggle.isEnabled = true
      if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }
    Task { await mic.start() }
  }
  // The draft only holds what could not be delivered.
  func deliver(_ text: String, highlights: [NSRange] = []) {
    guard !text.isEmpty else { return }
    guard !panel.isKeyWindow else {
      panel.append(text, highlights: highlights)
      return
    }
    do { try transcript?.edit(panel.editor.string) } catch { record("draftFailed") }
    outbox.add(text)
  }
  func undelivered(_ text: String, _ error: Error) {
    panel.append(text)
    do { try transcript?.edit(panel.editor.string) } catch { record("draftFailed") }
    record("undelivered", error.localizedDescription)
    warn(String(localized: "有字沒送出去，在視窗裡。") + " " + error.localizedDescription)
  }
  func stop(_ reason: String) {
    guard let source, stopping == nil else { return }
    stopping = reason
    record("stopRequested", reason)
    panel.toggle.isEnabled = false
    panel.showMessage(String(localized: "已停止"))
    lamp(stoppedLabel)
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
