import AppKit
import AVFoundation
import Carbon.HIToolbox
import Darwin
import RunonCore
import ServiceManagement

// ⌥Space belongs to the ChatGPT app. Configure both shortcuts in Settings (always with ⌥).
enum HotKey: UInt32 {
  case toggle = 1
  case flip = 2
  static let codes: [String: Int] = [
    "a": kVK_ANSI_A, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "g": kVK_ANSI_G, "q": kVK_ANSI_Q,
    "r": kVK_ANSI_R, "s": kVK_ANSI_S, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
    "z": kVK_ANSI_Z,
  ]
  static func defaultsKey(for which: HotKey) -> String {
    which == .toggle ? "hotKey" : "switchKey"
  }
  var letter: String {
    let resolved = HotKeyPolicy.resolve(
      toggle: UserDefaults.standard.string(forKey: "hotKey"),
      flip: UserDefaults.standard.string(forKey: "switchKey")
    )
    return self == .toggle ? resolved.toggle : resolved.flip
  }
  var code: UInt32 { UInt32(Self.codes[letter]!) }
  var label: String { HotKeyPolicy.formatLabel(letter) }
}

@MainActor final class VoiceApp: NSObject, NSApplicationDelegate, NSTextViewDelegate, NSMenuDelegate {
  let panel = DraftPanel()
  let cursor = CursorTarget()
  lazy var outbox = Outbox(
    deliver: { [weak self] text in
      try await self?.cursor.paste(text)
      self?.stats.recordDelivered(chars: text.count)
    },
    gaveUp: { [weak self] text, error in self?.undelivered(text, error) })
  let guide = PermissionGuide()
  let notice = NSMenuItem(title: "", action: #selector(openNotice), keyEquivalent: "")
  let updateItem = NSMenuItem(title: "", action: #selector(openUpdate), keyEquivalent: "")
  let toggleItem = NSMenuItem(title: "", action: #selector(toggle), keyEquivalent: "")
  let flipItem = NSMenuItem(title: "", action: #selector(flip), keyEquivalent: "")
  let settingsItem = NSMenuItem(
    title: String(localized: "設定…"), action: #selector(openSettings), keyEquivalent: ",")
  var guided = false
  var live = StableText()
  var began = Date()
  lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  var keys: [HotKey: EventHotKeyRef] = [:]
  let choice = LanguageChoice()
  lazy var updateChecker = UpdateChecker()
  lazy var settingsModel = SettingsModel(choice: choice, updateChecker: updateChecker)
  lazy var settingsController = SettingsWindowController(model: settingsModel)
  let soundFix = SoundFix()
  let ignoreStore = SoundFixIgnoreStore()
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
  let soundFixCoalescer = EventCoalescer()
  var stats = SessionStats()
  var sessionStart = Date()
  var stalledAt: ContinuousClock.Instant?
  var quitRecorded = false
  var lastVoice = ContinuousClock.now
  var idle: Task<Void, Never>?
  var hasAudio = false
  var stopping: String?
  var locked = false
  var quitting = false
  var hasUnreadWarning = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    if handlePreviewShotIfRequested() { return }
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.delegate = self
    notice.isHidden = true
    notice.target = self
    menu.addItem(notice)
    updateItem.isHidden = true
    updateItem.target = self
    menu.addItem(updateItem)
    toggleItem.target = self
    updateToggleMenuTitle()
    menu.addItem(toggleItem)
    flipItem.target = self
    flipItem.isHidden = true
    menu.addItem(flipItem)
    settingsItem.target = self
    menu.addItem(settingsItem)
    menu.addItem(.separator())
    let quitItem = menu.addItem(
      withTitle: String(localized: "結束"), action: #selector(quit), keyEquivalent: "")
    quitItem.target = self
    item.menu = menu
    NSApp.mainMenu = editMenu()
    panel.onSent = { [weak self] in self?.panel.clearDraft() }
    panel.onIgnore = { [weak self] word in self?.ignoreSoundFixWord(word) }
    panel.onAddToDictionary = { [weak self] word in
      self?.settingsController.openAddDictionary(prefilled: word)
    }
    panel.onChangesUpdated = { [weak self] changes in
      self?.settingsModel.recentChanges = changes
    }
    soundFix.setOnDisabled { [weak self] in
      Task { @MainActor in
        self?.panel.showMessage(String(localized: "發音校正連續失敗 3 次，這次收音已暫停使用"))
      }
    }
    soundFix.setOnEvent { [weak self] event in
      guard let self else { return }
      let (key, detail): (String, String) = switch event {
      case .started(let version): ("started:\(version)", "event=started version=\(EventLog.fieldValue(version))")
      case .warmupFailed(let reason): ("warmup_failed:\(reason)", "event=warmup_failed \(EventLog.noteField(reason))")
      case .timeout(let ms): ("timeout:\(ms)", "event=timeout ms=\(ms)")
      case .workerDied: ("worker_died", "event=worker_died")
      case .restarted: ("restarted", "event=restarted")
      case .disabled: ("disabled", "event=disabled")
      case .missing: ("missing", "event=missing")
      case .outdated(let version): ("outdated:\(version)", "event=outdated version=\(EventLog.fieldValue(version))")
      }
      Task { @MainActor [weak self] in
        guard let self else { return }
        for item in self.soundFixCoalescer.ingest(key: key, detail: detail) {
          self.log?.write(item.kind, item.detail)
        }
      }
    }
    lamp(stoppedLabel)
    if misplaced() { return }
    if CommandLine.arguments.contains("--preview") {
      preview(menu)
      return
    }
    wireSettings()
    settingsModel.refreshPermissions()
    updateChecker.onAnnouncedChanged = { [weak self] version in
      self?.updateAnnouncedMenu(version)
    }
    updateChecker.onChecked = { [weak self] outcome, manual in
      let kind = manual ? "manual" : "auto"
      switch outcome {
      case .upToDate:
        self?.record("update", "mode=\(kind) result=up_to_date")
      case .newer(let version):
        self?.record("update", "mode=\(kind) result=newer version=\(EventLog.fieldValue(version))")
      case .failed(let reason):
        self?.record("update", "mode=\(kind) result=failed \(EventLog.noteField(reason))")
      }
    }
    updateAnnouncedMenu(updateChecker.announced)
    panel.toggle.target = self
    panel.toggle.action = #selector(toggle)
    do {
      let eventLog = EventLog()
      eventLog.setOnWriteError { [weak self] error in
        Task { @MainActor in
          self?.warnWithoutLog(String(localized: "事件記錄失敗") + " " + error.localizedDescription)
        }
      }
      log = eventLog
      recordLaunch()
      let dict = try UserDictionary()
      panel.dictionary = dict
      settingsModel.dictionary = dict
      settingsModel.reloadGroups(from: dict.entries)
      let saved = try Transcript(TextPipeline(dict, soundFix: soundFix, ignoreStore: ignoreStore))
      transcript = saved
      panel.editor.string = saved.draft
      panel.editor.delegate = self
      panel.showMessage(String(localized: "按 \(HotKey.toggle.label) 開始收音"))
    } catch { warn(String(localized: "無法開啟資料，已禁止收音。") + " " + error.localizedDescription) }
    Task {
      let status = await refreshSoundFixStatus()
      settingsModel.soundFixStatus = status
    }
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
  private func handlePreviewShotIfRequested() -> Bool {
    guard CommandLine.arguments.contains("--preview"),
      let shot = UserDefaults.standard.string(forKey: "previewShot"), !shot.isEmpty
    else { return false }
    let rawPage = UserDefaults.standard.string(forKey: "previewPage") ?? "overview"
    let showUpdate = rawPage == "update"
    let mode: String? = (rawPage == "editor" || rawPage == "empty") ? rawPage : nil
    let page: SettingsPage
    switch rawPage {
    case "update": page = .advanced
    case "editor": page = .dictionary
    case "empty": page = .overview
    default: page = SettingsPage(rawValue: rawPage) ?? .overview
    }
    let dark = UserDefaults.standard.bool(forKey: "previewDark")
    let ok = SettingsWindowController.renderPreview(
      page: page,
      showUpdate: showUpdate,
      mode: mode,
      dark: dark,
      outputPath: shot
    )
    Darwin.exit(ok ? 0 : 1)
  }
  private func wireSettings() {
    settingsModel.soundFixEnabled = soundFixEnabled
    settingsModel.ignoredWords = ignoreStore.load()
    settingsModel.toggleKey = HotKey.toggle.letter
    settingsModel.switchKey = HotKey.flip.letter
    settingsModel.onToggleRecording = { [weak self] in self?.toggle() }
    settingsModel.onOpenDraft = { [weak self] in self?.show() }
    settingsModel.onClearWarning = { [weak self] in self?.clearWarning() }
    settingsModel.onRequestMicPermission = { [weak self] in
      AVCaptureDevice.requestAccess(for: .audio) { granted in
        Task { @MainActor in
          self?.settingsModel.refreshPermissions()
          if !granted,
            let url = URL(
              string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
          {
            NSWorkspace.shared.open(url)
          }
        }
      }
    }
    settingsModel.onRequestAccessibility = { [weak self] in self?.permission() }
    settingsModel.onIgnoreChange = { [weak self] word in
      guard let self else { return }
      self.ignoreSoundFixWord(word)
      var remaining = self.settingsModel.recentChanges
      remaining.removeAll { $0.original == word }
      self.settingsModel.recentChanges = remaining
      self.panel.setRecentChanges(remaining)
    }
    settingsModel.onRemoveIgnored = { [weak self] word in self?.removeIgnoredWord(word) }
    settingsModel.onSelectPrimaryLanguage = { [weak self] locale in
      guard let self else { return }
      self.choice.setPrimary(locale)
      self.record("setting", "key=primary_language value=\(locale.map(Languages.id) ?? "auto")")
      self.showLanguage()
      if let target = self.choice.chosenPrimary, !self.choice.isInstalled(target) {
        self.fetch(target)
      }
    }
    settingsModel.onSelectSecondLanguage = { [weak self] locale in
      self?.choice.setSecond(locale)
      self?.record("setting", "key=second_language value=\(locale.map(Languages.id) ?? "none")")
    }
    settingsModel.onChangeHotKey = { [weak self] isToggle, letter in
      self?.changeHotKey(isToggle ? .toggle : .flip, to: letter)
    }
    settingsModel.onToggleSoundFix = { [weak self] enabled in
      self?.setSoundFixEnabled(enabled)
    }
    settingsModel.onDictionaryChanged = { [weak self] in
      guard let self, let dict = self.panel.dictionary else { return }
      self.soundFix.updateConfiguration(entries: dict.entries, ignored: self.ignoreStore.load())
    }
    settingsModel.onOpenDataFolder = {
      NSWorkspace.shared.activateFileViewerSelecting([voiceHome])
    }
    settingsModel.onOpenLogFolder = {
      let url = EventLog.defaultURL
      if FileManager.default.fileExists(atPath: url.path) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      } else {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
          at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(dir)
      }
    }
    settingsModel.onCopyDiagnostics = { [weak self] in
      guard let self else { return }
      self.record("report", "source=settings")
      self.log?.flush()
      let text = buildDiagnosticsText(
        currentLanguage: Languages.id(self.active),
        primaryLanguage: self.choice.chosenPrimary.map(Languages.id) ?? "auto",
        secondLanguage: self.choice.second.map(Languages.id) ?? "none",
        soundFixStatus: self.soundFixStatus,
        soundFixEnabled: self.soundFixEnabled,
        autoUpdateEnabled: self.updateChecker.autoEnabled,
        dictionaryCount: self.panel.dictionary?.entries.count ?? 0,
        homebrewPath: self.updateChecker.homebrewPath
      )
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }
    settingsModel.onLoginItemEvent = { [weak self] detail in
      self?.record("login", detail)
    }
    settingsModel.onPermissionChanged = { [weak self] name, granted in
      self?.record("permission", "\(name)=\(granted ? "granted" : "denied")")
    }
    settingsModel.onRefreshSoundFix = { [weak self] in
      await self?.refreshSoundFixStatus() ?? .missing
    }
  }
  private func updateToggleMenuTitle() {
    toggleItem.title = String(localized: "停止／繼續") + "  " + HotKey.toggle.label
  }
  private func updateAnnouncedMenu(_ version: String?) {
    if let version {
      updateItem.title = String(localized: "有新版 \(version)…")
      updateItem.isHidden = false
    } else {
      updateItem.isHidden = true
    }
  }
  private func syncRunningState() {
    settingsModel.isRunning = source != nil || preparing || fetching != nil
  }
  private func clearWarning() {
    hasUnreadWarning = false
    notice.isHidden = true
    settingsModel.warningText = nil
    if shown.hasSuffix(" !") {
      lamp(String(shown.dropLast(2)))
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
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    settingsController.open()
    return true
  }
  func menuWillOpen(_ menu: NSMenu) {
    Task {
      let status = await refreshSoundFixStatus()
      settingsModel.soundFixStatus = status
    }
  }
  @discardableResult
  func refreshSoundFixStatus() async -> SoundFixStatus {
    soundFixStatus = await soundFix.checkStatusAsync()
    return soundFixStatus
  }
  func setSoundFixEnabled(_ enabled: Bool) {
    guard case .available = soundFixStatus else {
      settingsModel.soundFixEnabled = soundFixEnabled
      return
    }
    soundFixEnabled = enabled
    settingsModel.soundFixEnabled = enabled
    record("setting", "key=soundfix value=\(enabled ? "on" : "off")")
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
      case .available(let path, let version) = soundFixStatus
    else {
      soundFix.stop()
      return
    }
    soundFix.start(
      enabled: true,
      entries: dict.entries,
      ignored: ignoreStore.load(),
      executablePath: path,
      executableVersion: version)
  }
  func ignoreSoundFixWord(_ word: String) {
    do {
      try ignoreStore.add(word)
      let ignored = ignoreStore.load()
      settingsModel.ignoredWords = ignored
      if let dict = panel.dictionary {
        soundFix.updateConfiguration(entries: dict.entries, ignored: ignored)
      }
    } catch {
      panel.showMessage(String(localized: "無法儲存忽略清單") + " " + error.localizedDescription)
    }
  }
  func removeIgnoredWord(_ word: String) {
    do {
      try ignoreStore.remove(word)
      let ignored = ignoreStore.load()
      settingsModel.ignoredWords = ignored
      if let dict = panel.dictionary {
        soundFix.updateConfiguration(entries: dict.entries, ignored: ignored)
      }
    } catch {
      panel.showMessage(String(localized: "無法儲存忽略清單") + " " + error.localizedDescription)
    }
  }
  // MARK: Language

  var active: Locale { mic?.language ?? choice.current }
  func showLanguage() {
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
    let task = Task { [weak self] in
      guard let self else { return }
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
      syncRunningState()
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
    syncRunningState()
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
      (String(localized: "關閉視窗"), #selector(NSWindow.performClose(_:)), "w"),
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
  @discardableResult
  func register(_ which: HotKey, on: Bool, notify: Bool = true) -> OSStatus {
    if !on {
      if let old = keys.removeValue(forKey: which) { UnregisterEventHotKey(old) }
      return noErr
    }
    guard keys[which] == nil else { return noErr }
    var key: EventHotKeyRef?
    let result = RegisterEventHotKey(
      which.code, UInt32(optionKey), EventHotKeyID(signature: 0x5255_4E4F, id: which.rawValue),
      GetApplicationEventTarget(), 0, &key)
    keys[which] = key
    if result != noErr && notify { keyFailed(which, result) }
    return result
  }
  func changeHotKey(_ which: HotKey, to letter: String) -> String? {
    guard HotKey.codes[letter] != nil else { return nil }
    let defaultsKey = HotKey.defaultsKey(for: which)
    let previous = which.letter
    let wasRegistered = keys[which] != nil
    if wasRegistered { register(which, on: false, notify: false) }
    UserDefaults.standard.set(letter, forKey: defaultsKey)
    let shouldRegister = which == .toggle || choice.other(than: active) != nil
    if shouldRegister {
      let status = register(which, on: true, notify: false)
      if status != noErr {
        register(which, on: false, notify: false)
        UserDefaults.standard.set(previous, forKey: defaultsKey)
        if wasRegistered { register(which, on: true, notify: false) }
        let reason = hotKeyFailureReason(letter: letter, status: status)
        record("hotkey", "action=change key=\(which == .toggle ? "toggle" : "flip") to=\(letter) status=\(status) result=failed")
        return reason
      }
    }
    record("hotkey", "action=change key=\(which == .toggle ? "toggle" : "flip") from=\(previous) to=\(letter)")
    updateToggleMenuTitle()
    showLanguage()
    if source == nil {
      panel.showMessage(String(localized: "按 \(HotKey.toggle.label) 開始收音"))
    }
    return nil
  }
  private func hotKeyFailureReason(letter: String, status: OSStatus) -> String {
    let reason =
      status == -9878
      ? String(localized: "已被其他 App 占用")
      : NSError(domain: NSOSStatusErrorDomain, code: Int(status)).localizedDescription
    return String(localized: "快捷鍵 \(HotKeyPolicy.formatLabel(letter)) 不能用：") + " " + reason
  }
  func keyFailed(_ which: HotKey, _ result: OSStatus) {
    record("hotkey", "action=register key=\(which == .toggle ? "toggle" : "flip") letter=\(which.letter) status=\(result) result=failed")
    warn(hotKeyFailureReason(letter: which.letter, status: result))
  }
  // Never opens a window: the user is typing somewhere else. The menu bar carries it.
  func warn(_ message: String) {
    record("warn", EventLog.noteField(message))
    warnWithoutLog(message)
  }
  private func warnWithoutLog(_ message: String) {
    panel.showMessage(message)
    notice.title = "⚠ " + message
    notice.isHidden = false
    hasUnreadWarning = true
    settingsModel.warningText = message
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
    settingsModel.status = RunonStatusKind.fromLamp(label)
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
    log?.write(kind, value)
  }
  private func flushSoundFixCoalescer() {
    for item in soundFixCoalescer.flush() {
      log?.write(item.kind, item.detail)
    }
  }
  private func recordLaunch() {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    let os = macOSVersion()
    let prev = EventLog.previousExit(from: EventLog.defaultURL)
    switch prev {
    case .clean:
      record("launch", "version=\(EventLog.fieldValue(version)) os=\(EventLog.fieldValue(os)) exit=clean")
    case .unclean(let lastKind, let lastTime, let reports):
      let reportList = reports.isEmpty ? "none" : reports.joined(separator: ",")
      record(
        "launch",
        "version=\(EventLog.fieldValue(version)) os=\(EventLog.fieldValue(os)) exit=unclean last=\(EventLog.fieldValue(lastKind)) lastTime=\(EventLog.formatTimestamp(lastTime)) reports=\(EventLog.fieldValue(reportList))"
      )
    }
  }
  private func recordQuitIfNeeded(reason: String) {
    guard !quitRecorded else { return }
    quitRecorded = true
    flushSoundFixCoalescer()
    record("quit", "reason=\(EventLog.fieldValue(reason))")
    log?.flush()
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
  @objc func openNotice() {
    clearWarning()
    show()
  }
  @objc func openSettings() { settingsController.open() }
  @objc func openUpdate() { settingsController.openUpdateSheet() }
  @objc func permission() { guide.begin() }
  @objc func quit() { NSApp.terminate(nil) }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    soundFix.stopAndWait()
    guard source != nil else {
      recordQuitIfNeeded(reason: "normal")
      return .terminateNow
    }
    quitting = true
    stop("quit")
    // Whatever is left then is still on disk and becomes text at the next start.
    Task {
      try? await Task.sleep(for: .seconds(15))
      self.recordQuitIfNeeded(reason: "timeout")
      NSApp.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
  func applicationWillTerminate(_ notification: Notification) {
    soundFix.stopAndWait()
    recordQuitIfNeeded(reason: "terminate")
  }
  @objc func toggle() {
    guard !locked else {
      record("blocked", "reason=locked")
      return
    }
    guard stopping == nil else {
      record("blocked", "reason=stopping")
      return
    }
    guard !preparing else {
      record("blocked", "reason=preparing")
      return
    }
    guard transcript != nil else {
      record("blocked", "reason=data-unavailable")
      return
    }
    if source != nil {
      stop("manual")
      return
    }
    if let fetching {
      fetching.task.cancel()
      self.fetching = nil
      syncRunningState()
      record("downloadStopped", Languages.id(fetching.language))
      lamp(stoppedLabel)
      return
    }
    preparing = true
    syncRunningState()
    Task {
      await choice.load()
      preparing = false
      syncRunningState()
      if choice.isInstalled(choice.current) { begin() } else { fetch(choice.current, then: true) }
    }
  }
  func begin() {
    guard !locked, stopping == nil, source == nil, let transcript else { return }
    let mic = AppleSpeechSource(
      choice.current, vocabulary: { [weak self] in self?.panel.dictionary?.vocabulary ?? [] })
    self.mic = mic
    mic.onVoice = { [weak self] in
      self?.lastVoice = .now
      self?.stats.recordVoice()
    }
    mic.undelivered = { [weak self, weak transcript] in
      guard let self, let transcript else { return true }
      return !outbox.isEmpty || transcript.partials.values.contains { !$0.isEmpty }
    }
    source = mic
    syncRunningState()
    lastVoice = .now
    live = StableText()
    startSoundFixIfEnabled()
    // Otherwise a permission taken away is only noticed while the settings window is open.
    settingsModel.refreshPermissions()
    record("prepare")
    lamp("◌ " + String(localized: "準備"))
    panel.toggle.title = String(localized: "停止")
    panel.showMessage(String(localized: "準備中，請等選單列顯示收音"))
    if !hasUnreadWarning { notice.isHidden = true }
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
            stats.recordCorrections(transcript.lastChanges.count)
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
              stats = SessionStats()
              sessionStart = Date()
              stalledAt = nil
              let pf: String
              if soundFixEnabled, case .available(_, let version) = soundFixStatus {
                pf = version
              } else {
                pf = "off"
              }
              record(
                "start",
                "lang=\(Languages.id(active)) mic=\(EventLog.fieldValue(mic.currentMicrophoneName)) phonofix=\(EventLog.fieldValue(pf))"
              )
              hasAudio = true
              began = Date()
              NSSound(named: "Tink")?.play()
              lastVoice = .now
            }
            if status == .listening {
              record("listening")
            } else {
              let elapsed: String
              if let stalledAt {
                let d = stalledAt.duration(to: .now).components
                let secs = Double(d.seconds) + Double(d.attoseconds) / 1e18
                elapsed = String(format: "%.1fs", max(0, secs))
              } else {
                elapsed = "unknown"
              }
              stalledAt = nil
              record("recovered", "after=\(elapsed) mic=\(EventLog.fieldValue(mic.currentMicrophoneName))")
            }
            lamp(withTag("● " + String(localized: "收音中")))
            panel.showMessage(String(localized: "收音中。下方是即時辨識，上方的字可以直接改"))
          case .stalled(let reason):
            stats.recordStall()
            if stalledAt == nil { stalledAt = .now }
            record("stalled", "reason=\(EventLog.fieldValue(reason))")
            lamp("⚠ " + String(localized: "中斷"))
            panel.showMessage(String(localized: "收音或辨識中斷，正在重試"))
          case .failed(let reason):
            record("failed", EventLog.noteField(reason))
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
      flushSoundFixCoalescer()
      let secs = Int(max(0, Date().timeIntervalSince(sessionStart)))
      record("stop", stats.formatSummary(reason: stopping ?? "ended", seconds: secs))
      idle?.cancel()
      NSSound(named: "Pop")?.play()
      await choice.refresh()
      source = nil
      self.mic = nil
      stopping = nil
      syncRunningState()
      showLanguage()
      lamp(stoppedLabel)
      if !notice.isHidden { mark() }
      panel.toggle.title = String(localized: "繼續")
      panel.toggle.isEnabled = true
      if quitting {
        recordQuitIfNeeded(reason: "quit")
        NSApp.reply(toApplicationShouldTerminate: true)
      }
    }
    Task { await mic.start() }
  }
  // The draft only holds what could not be delivered.
  func deliver(_ text: String, highlights: [NSRange] = []) {
    guard !text.isEmpty else { return }
    let keyWindow = NSApp.keyWindow
    let textView = keyWindow?.firstResponder as? NSTextView
    let route = SpeechRouting.route(
      draftIsKey: keyWindow === panel,
      ownWindowIsKey: keyWindow != nil && keyWindow !== panel,
      editingText: textView?.isEditable == true
    )
    switch route {
    case .draft:
      panel.append(text, highlights: highlights)
      stats.recordDelivered(chars: text.count)
      record("draft", "chars=\(text.count)")
    case .insert:
      let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
      if let textView, !line.isEmpty {
        textView.insertText(line, replacementRange: textView.selectedRange())
        stats.recordDelivered(chars: line.count)
      }
    case .paste:
      do { try transcript?.edit(panel.editor.string) } catch { record("draftFailed") }
      outbox.add(text)
    }
  }
  func undelivered(_ text: String, _ error: Error) {
    let frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
    panel.append(text)
    do { try transcript?.edit(panel.editor.string) } catch { record("draftFailed") }
    record("undelivered", "app=\(EventLog.fieldValue(frontApp)) \(EventLog.noteField(error.localizedDescription))")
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

// The system's own string is in the user's language, which makes logs hard to compare.
func macOSVersion() -> String {
  let v = ProcessInfo.processInfo.operatingSystemVersion
  return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
}

func hardwareModel() -> String {
  var size = 0
  sysctlbyname("hw.model", nil, &size, nil, 0)
  guard size > 0 else { return "unknown" }
  var buffer = [CChar](repeating: 0, count: size)
  guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "unknown" }
  let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
  return String(decoding: bytes, as: UTF8.self)
}

func formatSoundFixStatus(_ status: SoundFixStatus) -> String {
  switch status {
  case .available(_, let version): return "available (\(version))"
  case .outdated(_, let version): return "outdated (\(version))"
  case .missing: return "missing"
  }
}

@MainActor func buildDiagnosticsText(
  currentLanguage: String,
  primaryLanguage: String,
  secondLanguage: String,
  soundFixStatus: SoundFixStatus,
  soundFixEnabled: Bool,
  autoUpdateEnabled: Bool,
  dictionaryCount: Int,
  homebrewPath: String?,
  logURL: URL = EventLog.defaultURL
) -> String {
  let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
  #if arch(arm64)
  let arch = "arm64"
  #else
  let arch = "x86_64"
  #endif
  let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? "authorized" : "not_authorized"
  let ax = CursorTarget.trusted(prompt: false) ? "trusted" : "not_trusted"
  let login: String
  switch SMAppService.mainApp.status {
  case .enabled: login = "enabled"
  case .requiresApproval: login = "requires_approval"
  default: login = "disabled"
  }
  let install = homebrewPath != nil ? "homebrew" : version == UpdatePanelState.selfBuiltVersion ? "self-built" : "manual"
  let resolved = HotKeyPolicy.resolve(
    toggle: UserDefaults.standard.string(forKey: "hotKey"),
    flip: UserDefaults.standard.string(forKey: "switchKey")
  )
  let info = DiagnosticInfo(
    version: version,
    macOS: macOSVersion(),
    model: hardwareModel(),
    architecture: arch,
    micPermission: mic,
    accessibilityPermission: ax,
    phonofixStatus: formatSoundFixStatus(soundFixStatus),
    primaryLanguage: primaryLanguage,
    secondLanguage: secondLanguage,
    currentLanguage: currentLanguage,
    toggleKey: HotKeyPolicy.formatLabel(resolved.toggle),
    flipKey: HotKeyPolicy.formatLabel(resolved.flip),
    soundFixEnabled: soundFixEnabled,
    autoUpdateEnabled: autoUpdateEnabled,
    loginItemStatus: login,
    dictionaryCount: dictionaryCount,
    installKind: install,
    recentLogLines: EventLog.recentLines(from: logURL, limit: 200)
  )
  return EventLog.formatDiagnostics(info)
}

let firstArg = CommandLine.arguments.dropFirst().first
if firstArg == "session-report" {
  let path = CommandLine.arguments.dropFirst(2).first
  try EventLog.report(path.map { URL(filePath: $0) } ?? EventLog.defaultURL)
} else if firstArg == "diagnose" {
  let defaults = UserDefaults.standard
  let dictCount = (try? UserDictionary().entries.count) ?? 0
  let pfStatus = SoundFix.check()
  let primary = defaults.string(forKey: "language") ?? "auto"
  let second = defaults.string(forKey: "secondLanguage") ?? "none"
  let text = buildDiagnosticsText(
    currentLanguage: primary,
    primaryLanguage: primary,
    secondLanguage: second,
    soundFixStatus: pfStatus,
    soundFixEnabled: defaults.bool(forKey: "soundFixEnabled"),
    autoUpdateEnabled: defaults.bool(forKey: UpdateChecker.enabledKey),
    dictionaryCount: dictCount,
    homebrewPath: HomebrewInstall.brewPath()
  )
  print(text, terminator: "")
} else {
  let app = NSApplication.shared
  let delegate = VoiceApp()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  app.run()
}
