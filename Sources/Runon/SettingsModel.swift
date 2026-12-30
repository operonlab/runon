import AppKit
import AVFoundation
import Foundation
import Observation
import RunonCore
import ServiceManagement

enum SettingsPage: String, CaseIterable, Identifiable {
  case overview
  case dictation
  case dictionary
  case advanced

  var id: String { rawValue }

  var title: String {
    switch self {
    case .overview: return String(localized: "總覽")
    case .dictation: return String(localized: "聽寫")
    case .dictionary: return String(localized: "字典")
    case .advanced: return String(localized: "進階")
    }
  }

  var symbolName: String {
    switch self {
    case .overview: return "square.grid.2x2.fill"
    case .dictation: return "waveform"
    case .dictionary: return "textformat"
    case .advanced: return "slider.horizontal.3"
    }
  }
}

struct DictionaryEditorDraft: Identifiable, Equatable {
  struct VariantRow: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var mode: DictionaryEntry.Mode
  }

  let id = UUID()
  let isNew: Bool
  var canonical: String
  var variants: [VariantRow]
  let originalCanonical: String?
  let originalVariants: [String]
  let focusCanonical: Bool
}

@MainActor @Observable final class SettingsModel {
  static let pageKey = "settingsPage"

  private let defaults: UserDefaults
  let isPreview: Bool
  let choice: LanguageChoice
  let updateChecker: UpdateChecker
  var dictionary: UserDictionary?

  var selectedPage: SettingsPage {
    didSet {
      guard !isPreview else { return }
      defaults.set(selectedPage.rawValue, forKey: Self.pageKey)
    }
  }

  var showUpdateSheet = false
  var editingGroup: DictionaryEditorDraft?
  var dictionaryError: String?

  // Status is derived solely from lamp(_:) in VoiceApp. isRunning tracks the real switch state.
  var status: RunonStatusKind = .stopped
  var isRunning = false
  var warningText: String?
  var micAuthorized = false
  var accessibilityTrusted = false
  var recentChanges: [SoundFixChange] = []
  var dictionaryGroups: [DictionaryGroup] = []
  var soundFixEnabled = false
  var soundFixStatus: SoundFixStatus = .missing
  var ignoredWords: [String] = []
  var toggleKey = HotKeyPolicy.defaultToggle
  var switchKey = HotKeyPolicy.defaultFlip
  var hotKeyError: String?

  // Login item state read from SMAppService.mainApp
  var loginItemEnabled = false
  var loginItemNeedsApproval = false
  var loginItemError: String?

  var dataFolderURL: URL = voiceHome

  // Callbacks wired by VoiceApp
  var onToggleRecording: () -> Void = {}
  var onOpenDraft: () -> Void = {}
  var onClearWarning: () -> Void = {}
  var onRequestMicPermission: () -> Void = {}
  var onRequestAccessibility: () -> Void = {}
  var onIgnoreChange: (String) -> Void = { _ in }
  var onRemoveIgnored: (String) -> Void = { _ in }
  var onSelectPrimaryLanguage: (Locale?) -> Void = { _ in }
  var onSelectSecondLanguage: (Locale?) -> Void = { _ in }
  var onChangeHotKey: (Bool, String) -> String? = { _, _ in nil }
  var onToggleSoundFix: (Bool) -> Void = { _ in }
  var onDictionaryChanged: () -> Void = {}
  var onOpenDataFolder: () -> Void = {}
  var onOpenLogFolder: () -> Void = {}
  var onCopyDiagnostics: () -> Void = {}
  var onLoginItemEvent: (String) -> Void = { _ in }
  var onPermissionChanged: (String, Bool) -> Void = { _, _ in }
  var onRefreshSoundFix: () async -> SoundFixStatus = { .missing }
  private var lastMicAuthorized: Bool?
  private var lastAccessibilityTrusted: Bool?

  private var pollTask: Task<Void, Never>?
  private var isVisible = false

  init(
    defaults: UserDefaults = .standard,
    choice: LanguageChoice,
    updateChecker: UpdateChecker,
    isPreview: Bool = false
  ) {
    self.defaults = defaults
    self.choice = choice
    self.updateChecker = updateChecker
    self.isPreview = isPreview
    if !isPreview,
      let saved = defaults.string(forKey: Self.pageKey),
      let page = SettingsPage(rawValue: saved)
    {
      self.selectedPage = page
    } else {
      self.selectedPage = .overview
    }
    if !isPreview {
      refreshLoginItemStatus()
    }
  }

  func openUpdateSheet() {
    showUpdateSheet = true
    updateChecker.checkNow()
  }

  func setVisible(_ visible: Bool) {
    guard !isPreview else { return }
    isVisible = visible
    if visible {
      refreshDictionary()
      refreshPermissions()
      refreshLoginItemStatus()
      refreshSoundFixOnce()
      startPolling()
    } else {
      stopPolling()
    }
  }

  func windowBecameKey() {
    guard !isPreview else { return }
    refreshDictionary()
    refreshPermissions()
    refreshLoginItemStatus()
    refreshSoundFixOnce()
    Task { await choice.refresh() }
  }

  private func refreshSoundFixOnce() {
    Task { [weak self] in
      guard let self else { return }
      let status = await self.onRefreshSoundFix()
      if self.isVisible {
        self.soundFixStatus = status
      }
    }
  }

  private func startPolling() {
    pollTask?.cancel()
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self, self.isVisible else { return }
        self.refreshPermissions()
        self.refreshLoginItemStatus()
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  private func stopPolling() {
    pollTask?.cancel()
    pollTask = nil
  }

  func refreshPermissions() {
    guard !isPreview else { return }
    let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    let ax = CursorTarget.trusted(prompt: false)
    if let prev = lastMicAuthorized, prev != mic {
      onPermissionChanged("microphone", mic)
    }
    if let prev = lastAccessibilityTrusted, prev != ax {
      onPermissionChanged("accessibility", ax)
    }
    lastMicAuthorized = mic
    lastAccessibilityTrusted = ax
    micAuthorized = mic
    accessibilityTrusted = ax
  }

  func refreshLoginItemStatus() {
    guard !isPreview else { return }
    let service = SMAppService.mainApp
    switch service.status {
    case .enabled:
      loginItemEnabled = true
      loginItemNeedsApproval = false
    case .requiresApproval:
      loginItemEnabled = false
      loginItemNeedsApproval = true
    default:
      loginItemEnabled = false
      loginItemNeedsApproval = false
    }
  }

  func setLoginItem(_ enable: Bool) {
    guard !isPreview else {
      loginItemEnabled = enable
      return
    }
    loginItemError = nil
    let service = SMAppService.mainApp
    do {
      if enable {
        try service.register()
      } else {
        try service.unregister()
      }
      onLoginItemEvent("enabled=\(enable ? "true" : "false")")
    } catch {
      loginItemError = error.localizedDescription
      onLoginItemEvent("action=\(enable ? "enable" : "disable") failed=1 \(EventLog.noteField(error.localizedDescription))")
    }
    refreshLoginItemStatus()
    if service.status == .requiresApproval {
      SMAppService.openSystemSettingsLoginItems()
    }
  }

  func refreshDictionary() {
    guard !isPreview, let dictionary else { return }
    dictionary.refresh()
    reloadGroups(from: dictionary.entries)
  }

  func reloadGroups(from entries: [DictionaryEntry]) {
    dictionaryGroups = DictionaryGroup.group(entries).sorted {
      $0.canonical.localizedStandardCompare($1.canonical) == .orderedAscending
    }
  }

  func openAddDictionary(prefilled: String = "") {
    dictionaryError = nil
    switch DictionaryEditorRules.prefillAction(word: prefilled, groups: dictionaryGroups) {
    case .edit(let existing):
      openEditDictionary(existing)
    case .addNew(let misheard):
      editingGroup = DictionaryEditorDraft(
        isNew: true,
        canonical: "",
        variants: [.init(text: misheard, mode: .auto)],
        originalCanonical: nil,
        originalVariants: [],
        focusCanonical: true
      )
    case .addEmpty:
      editingGroup = DictionaryEditorDraft(
        isNew: true,
        canonical: "",
        variants: [],
        originalCanonical: nil,
        originalVariants: [],
        focusCanonical: true
      )
    }
  }

  func openEditDictionary(_ group: DictionaryGroup) {
    dictionaryError = nil
    let rows = group.variants.map {
      DictionaryEditorDraft.VariantRow(text: $0.variant, mode: $0.mode)
    }
    editingGroup = DictionaryEditorDraft(
      isNew: false,
      canonical: group.canonical,
      variants: rows,
      originalCanonical: group.canonical,
      originalVariants: group.allVariants,
      focusCanonical: false
    )
  }

  func saveDraft(_ draft: DictionaryEditorDraft) -> Bool {
    dictionaryError = nil
    let plan = DictionaryEditorRules.savePlan(
      isNew: draft.isNew,
      canonical: draft.canonical,
      variants: draft.variants.map { (variant: $0.text, mode: $0.mode) },
      originalCanonical: draft.originalCanonical,
      originalVariants: draft.originalVariants,
      existingGroups: dictionaryGroups
    )
    if isPreview {
      return true
    }
    guard let dictionary else {
      dictionaryError = String(localized: "字典無法載入")
      return false
    }
    do {
      try dictionary.replaceGroup(
        canonical: plan.canonical,
        variants: plan.variants,
        replacing: plan.replacing
      )
      reloadGroups(from: dictionary.entries)
      onDictionaryChanged()
      return true
    } catch {
      dictionaryError = error.localizedDescription
      return false
    }
  }

  func setGroupEnabled(_ enabled: Bool, for group: DictionaryGroup) {
    dictionaryError = nil
    if isPreview { return }
    guard let dictionary else { return }
    do {
      try dictionary.setEnabled(enabled, for: group.allVariants)
      reloadGroups(from: dictionary.entries)
      onDictionaryChanged()
    } catch {
      dictionaryError = error.localizedDescription
    }
  }

  func deleteGroup(_ group: DictionaryGroup, undoManager: UndoManager?) {
    dictionaryError = nil
    if isPreview {
      dictionaryGroups.removeAll { $0.canonical == group.canonical }
      return
    }
    guard let dictionary else { return }
    do {
      let removed = try dictionary.remove(variants: group.allVariants)
      guard !removed.isEmpty else { return }
      reloadGroups(from: dictionary.entries)
      onDictionaryChanged()
      registerUndoRestore(removed, undoManager: undoManager)
    } catch {
      dictionaryError = error.localizedDescription
    }
  }

  // Register synchronously inside undo/redo so AppKit places the inverse on the opposite stack.
  private func registerUndoRestore(_ removed: [DictionaryEntry], undoManager: UndoManager?) {
    undoManager?.registerUndo(withTarget: self) { target in
      MainActor.assumeIsolated {
        target.performUndoRestore(removed, undoManager: undoManager)
      }
    }
    if let name = removed.first?.canonical {
      undoManager?.setActionName(String(localized: "刪除「\(name)」"))
    }
  }

  private func performUndoRestore(_ removed: [DictionaryEntry], undoManager: UndoManager?) {
    guard let dictionary else { return }
    do {
      try dictionary.restore(removed)
      reloadGroups(from: dictionary.entries)
      onDictionaryChanged()
      dictionaryError = nil
      let variants = removed.map(\.variant)
      undoManager?.registerUndo(withTarget: self) { target in
        MainActor.assumeIsolated {
          target.performRedoDelete(variants: variants, undoManager: undoManager)
        }
      }
    } catch {
      dictionaryError = String(localized: "無法還原：\(error.localizedDescription)")
    }
  }

  private func performRedoDelete(variants: [String], undoManager: UndoManager?) {
    guard let dictionary else { return }
    do {
      let deletedAgain = try dictionary.remove(variants: variants)
      reloadGroups(from: dictionary.entries)
      onDictionaryChanged()
      dictionaryError = nil
      if !deletedAgain.isEmpty {
        registerUndoRestore(deletedAgain, undoManager: undoManager)
      }
    } catch {
      dictionaryError = error.localizedDescription
    }
  }

  func changeHotKey(isToggle: Bool, letter: String) {
    hotKeyError = nil
    let other = isToggle ? switchKey : toggleKey
    guard HotKeyPolicy.canPick(letter, other: other) else { return }
    let previous = isToggle ? toggleKey : switchKey
    if isPreview {
      if isToggle { toggleKey = letter } else { switchKey = letter }
      return
    }
    if let error = onChangeHotKey(isToggle, letter) {
      hotKeyError = error
      if isToggle { toggleKey = previous } else { switchKey = previous }
    } else {
      if isToggle { toggleKey = letter } else { switchKey = letter }
    }
  }

  static func preview(page: SettingsPage, showUpdate: Bool, mode: String? = nil) -> SettingsModel {
    let suite = UserDefaults(suiteName: "com.operonlab.runon.preview.\(UUID().uuidString)")!
    let choice = LanguageChoice(store: suite, isPreview: true)
    let zh = Locale(identifier: "zh-TW")
    let en = Locale(identifier: "en-US")
    let ja = Locale(identifier: "ja-JP")
    let ko = Locale(identifier: "ko-KR")
    choice.seedPreview(
      supported: [zh, en, ja, ko],
      installed: ["zh-TW", "en-US"],
      automatic: zh,
      primary: nil,
      second: en
    )
    let checker = UpdateChecker(
      defaults: suite,
      currentVersion: "0.2.0",
      homebrewPath: "/opt/homebrew/bin/brew",
      isPreview: true
    )
    checker.seedPreview(
      result: .newer("0.2.1"),
      lastSuccess: .newer("0.2.1"),
      latestPublicVersion: "0.2.1",
      lastCheckedAt: Date()
    )
    let model = SettingsModel(
      defaults: suite,
      choice: choice,
      updateChecker: checker,
      isPreview: true
    )
    model.selectedPage = page
    model.showUpdateSheet = showUpdate
    if mode == "empty" {
      model.selectedPage = .overview
      model.status = .stopped
      model.isRunning = false
      model.micAuthorized = false
      model.accessibilityTrusted = false
      model.warningText = String(localized: "有字沒送出去，在視窗裡。")
      model.recentChanges = []
      model.soundFixEnabled = false
      model.soundFixStatus = .missing
      model.ignoredWords = []
      model.reloadGroups(from: [])
      return model
    }
    model.status = page == .overview ? .listening : .stopped
    model.isRunning = page == .overview
    model.micAuthorized = true
    model.accessibilityTrusted = true
    model.recentChanges = [
      SoundFixChange(start: 0, end: 7, original: "teh dog", replacement: "the dog"),
      SoundFixChange(start: 0, end: 9, original: "kubernets", replacement: "Kubernetes"),
    ]
    model.soundFixEnabled = true
    model.soundFixStatus = .available(path: "/opt/homebrew/bin/phonofix", version: "0.2.1")
    model.ignoredWords = ["Radish", "opens"]
    model.reloadGroups(from: [
      DictionaryEntry("post grass", "Postgres", mode: .auto),
      DictionaryEntry("read is", "Redis", mode: .auto),
      DictionaryEntry("red is", "Redis", mode: .auto),
      DictionaryEntry("葛拉芬", "Grafana", mode: .auto),
      DictionaryEntry("葛拉分", "Grafana", mode: .auto),
      DictionaryEntry("engine ex", "Nginx", mode: .suggest),
      DictionaryEntry("the dock", "the dog", mode: .auto),
      DictionaryEntry("the duck", "the dog", mode: .auto),
      DictionaryEntry("Kubernetes", "Kubernetes", mode: .auto),
    ])
    if mode == "editor", let redis = model.dictionaryGroups.first(where: { $0.canonical == "Redis" }) {
      model.selectedPage = .dictionary
      model.openEditDictionary(redis)
    }
    return model
  }
}
