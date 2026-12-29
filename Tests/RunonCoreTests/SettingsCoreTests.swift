import Foundation
import Testing

@testable import RunonCore

private func tempDir(_ name: String = UUID().uuidString) throws -> URL {
  let dir = FileManager.default.temporaryDirectory
    .appending(path: "runon-settings-tests-\(name)")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

// MARK: - UpdatePolicy

@Test func updatePolicyIsDueBoundaries() {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  #expect(UpdatePolicy.isDue(now: now, checkedAt: nil, failedAt: nil, running: false))

  let justBefore = now.addingTimeInterval(-(UpdatePolicy.interval - 1))
  let exactly = now.addingTimeInterval(-UpdatePolicy.interval)
  #expect(!UpdatePolicy.isDue(now: now, checkedAt: justBefore, failedAt: nil, running: false))
  #expect(UpdatePolicy.isDue(now: now, checkedAt: exactly, failedAt: nil, running: false))

  #expect(UpdatePolicy.retryAfterFailure == 3_600)
  let recentFailure = now.addingTimeInterval(-(UpdatePolicy.retryAfterFailure - 1))
  let oldFailure = now.addingTimeInterval(-UpdatePolicy.retryAfterFailure)
  #expect(!UpdatePolicy.isDue(now: now, checkedAt: nil, failedAt: recentFailure, running: false))
  #expect(UpdatePolicy.isDue(now: now, checkedAt: nil, failedAt: oldFailure, running: false))
  // An old success does not lift a recent failure's backoff.
  let oldSuccess = now.addingTimeInterval(-2 * UpdatePolicy.interval)
  #expect(!UpdatePolicy.isDue(now: now, checkedAt: oldSuccess, failedAt: recentFailure, running: false))

  #expect(!UpdatePolicy.isDue(now: now, checkedAt: nil, failedAt: nil, running: true))
  #expect(!UpdatePolicy.isDue(now: now, checkedAt: oldSuccess, failedAt: oldFailure, running: true))

  let ahead = now.addingTimeInterval(1)
  #expect(UpdatePolicy.isDue(now: now, checkedAt: ahead, failedAt: nil, running: false))
  #expect(UpdatePolicy.isDue(now: now, checkedAt: nil, failedAt: ahead, running: false))
  #expect(UpdatePolicy.isDue(now: now, checkedAt: ahead, failedAt: ahead, running: false))
}

@Test func updatePolicyParseAndCompare() {
  func parse(_ json: String, current: String = "0.6.3") -> UpdateCheckResult {
    UpdatePolicy.parseLatestRelease(Data(json.utf8), current: current)
  }
  func isFailed(_ result: UpdateCheckResult) -> Bool {
    if case .failed(let reason) = result { return !reason.isEmpty }
    return false
  }

  #expect(parse(#"{"tag_name": "v0.7.0"}"#) == .newer("0.7.0"))
  #expect(parse(#"{"tag_name": "0.7.0"}"#) == .newer("0.7.0"))
  #expect(parse(#"{"tag_name": "v0.10.0"}"#, current: "0.9.9") == .newer("0.10.0"))
  #expect(parse(#"{"tag_name": "v0.6.3"}"#) == .upToDate)
  #expect(parse(#"{"tag_name": "0.6.2"}"#) == .upToDate)
  #expect(parse(#"{"tag_name": "v0.6"}"#, current: "0.6.0") == .upToDate)
  #expect(UpdatePolicy.compare("1.2.10", "1.2.2") == .orderedDescending)
  #expect(UpdatePolicy.compare("0.7", "0.7.0") == .orderedSame)

  #expect(isFailed(parse(#"{"tag_name": "vv0.7.0"}"#)))
  for bad in ["1.2.beta", "", "v", "1..2", "1.2.", ".1", "18446744073709551616", "+1.0", "-1.0", "1.0 ", "１.0"] {
    #expect(isFailed(parse(#"{"tag_name": "\#(bad)"}"#)))
  }
  #expect(!isFailed(parse(#"{"tag_name": "18446744073709551615"}"#)))
  #expect(isFailed(parse(#"{"name": "v0.7.0"}"#)))
  #expect(isFailed(parse(#"{"tag_name": 7}"#)))
  #expect(isFailed(parse(#"["v0.7.0"]"#)))
  #expect(isFailed(parse("not json")))
  #expect(isFailed(parse("")))
}

@Test func updatePolicyVersionToAnnounce() {
  #expect(UpdatePolicy.versionToAnnounce(.newer("0.7.0"), skipped: nil) == "0.7.0")
  #expect(UpdatePolicy.versionToAnnounce(.newer("0.7.0"), skipped: "0.7.0") == nil)
  #expect(UpdatePolicy.versionToAnnounce(.newer("0.7.0"), skipped: "0.7") == nil)
  #expect(UpdatePolicy.versionToAnnounce(.newer("0.7.1"), skipped: "0.7.0") == "0.7.1")
  #expect(UpdatePolicy.versionToAnnounce(.newer("0.7.0"), skipped: "0.8.0") == nil)
  #expect(UpdatePolicy.versionToAnnounce(nil, skipped: nil) == nil)
  #expect(UpdatePolicy.versionToAnnounce(.upToDate, skipped: nil) == nil)
  #expect(UpdatePolicy.versionToAnnounce(.failed("HTTP 500"), skipped: nil) == nil)
}

// MARK: - HomebrewInstall

@Test func homebrewInstallDetectsCaskAndIgnoresManual() throws {
  let root = try tempDir()
  defer { try? FileManager.default.removeItem(at: root) }

  let prefix = root.appending(path: "opt/homebrew")
  let otherPrefix = root.appending(path: "usr/local")
  let caskApp = prefix.appending(path: "Caskroom/runon/1.2.3/Runon.app")
  let manualApp = root.appending(path: "Applications/Runon.app")
  let symlinkApp = root.appending(path: "Linked/Runon.app")

  try FileManager.default.createDirectory(at: caskApp, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: manualApp, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(
    at: symlinkApp.deletingLastPathComponent(), withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(at: symlinkApp, withDestinationURL: caskApp)

  let prefixes = [prefix.path, otherPrefix.path]
  #expect(HomebrewInstall.brewPath(appURL: caskApp, prefixes: prefixes) == prefix.appending(path: "bin/brew").path)
  #expect(HomebrewInstall.brewPath(appURL: symlinkApp, prefixes: prefixes) == prefix.appending(path: "bin/brew").path)
  #expect(HomebrewInstall.brewPath(appURL: manualApp, prefixes: prefixes) == nil)

  // What a cask really leaves behind: the app in Applications, the Caskroom only linking to it.
  let linked = otherPrefix.appending(path: "Caskroom/runon/0.1.1/Runon.app")
  try FileManager.default.createDirectory(
    at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: manualApp)
  #expect(
    HomebrewInstall.brewPath(appURL: manualApp, prefixes: prefixes)
      == otherPrefix.appending(path: "bin/brew").path)
}

@MainActor @Test func aWordOnItsOwnIsNotOfferedAsItsOwnFix() throws {
  let root = try tempDir()
  defer { try? FileManager.default.removeItem(at: root) }
  let dict = try UserDictionary(url: root.appending(path: "dictionary.json"))
  try dict.replaceGroup(canonical: " Kubernetes ", variants: [])
  let result = try TextPipeline(dict).process("on kubernetes now")
  #expect(result.text == "on Kubernetes now")
  #expect(result.suggestions.isEmpty)
}

private func writeExecutable(_ content: String, to url: URL) throws {
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(content.utf8).write(to: url)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}

private func runScript(_ url: URL) throws -> Int32 {
  let process = Process()
  process.executableURL = URL(filePath: "/bin/zsh")
  process.arguments = [url.path]
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  try process.run()
  process.waitUntilExit()
  return process.terminationStatus
}

@Test func homebrewUpdateScriptHandlesSpacesAndQuotes() throws {
  let root = try tempDir()
  defer { try? FileManager.default.removeItem(at: root) }

  let tricky = root.appending(path: "path with spaces & 'quotes'")
  let brew = tricky.appending(path: "fake brew")
  let open = tricky.appending(path: "fake open")
  let check = tricky.appending(path: "fake check")
  let app = tricky.appending(path: "Runon's Copy.app")
  let brewLog = tricky.appending(path: "brew.log")
  let openLog = tricky.appending(path: "open.log")
  let scriptURL = tricky.appending(path: "update.command")

  try writeExecutable(
    """
    #!/bin/zsh
    echo "$*" >> \(HomebrewInstall.shellQuote(brewLog.path))
    exit "${FAKE_BREW_EXIT:-0}"
    """,
    to: brew
  )
  try writeExecutable(
    """
    #!/bin/zsh
    echo "$*" >> \(HomebrewInstall.shellQuote(openLog.path))
    """,
    to: open
  )
  let script = HomebrewInstall.updateScript(
    brew: brew.path,
    appPath: app.path,
    openCommand: open.path,
    isRunningCommand: check.path,
    isRunningArgs: []
  )
  try writeExecutable(script, to: scriptURL)

  // 1. Success & not running -> reopens original app, exits 0.
  try writeExecutable("#!/bin/zsh\nexit 1\n", to: check)
  try? FileManager.default.removeItem(at: brewLog)
  try? FileManager.default.removeItem(at: openLog)
  #expect(try runScript(scriptURL) == 0)
  let loggedBrew = try String(contentsOf: brewLog, encoding: .utf8)
  #expect(loggedBrew == "update\nupgrade --cask operonlab/tap/runon\n")
  let loggedOpen = try String(contentsOf: openLog, encoding: .utf8)
  #expect(loggedOpen.trimmingCharacters(in: .newlines) == app.path)

  // 2. Failure & not running -> still reopens original app, preserves brew's exit code.
  try writeExecutable(
    """
    #!/bin/zsh
    echo "$*" >> \(HomebrewInstall.shellQuote(brewLog.path))
    if [[ "$1" == "upgrade" ]]; then exit 42; fi
    exit 1
    """,
    to: brew
  )
  try? FileManager.default.removeItem(at: brewLog)
  try? FileManager.default.removeItem(at: openLog)
  #expect(try runScript(scriptURL) == 42)
  #expect(try String(contentsOf: openLog, encoding: .utf8).trimmingCharacters(in: .newlines) == app.path)

  // 3. Success & already running -> does NOT call open, exits 0.
  try writeExecutable(
    """
    #!/bin/zsh
    echo "$*" >> \(HomebrewInstall.shellQuote(brewLog.path))
    exit 0
    """,
    to: brew
  )
  try writeExecutable("#!/bin/zsh\nexit 0\n", to: check)
  try? FileManager.default.removeItem(at: brewLog)
  try? FileManager.default.removeItem(at: openLog)
  #expect(try runScript(scriptURL) == 0)
  #expect(!FileManager.default.fileExists(atPath: openLog.path))
}

// MARK: - UserDictionary & DictionaryGroup

@MainActor @Test func editDoesNotOverwriteExternallyAddedWords() throws {
  let root = try tempDir()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appending(path: "dictionary.json")

  let dict = try UserDictionary(url: url)
  try dict.replaceGroup(canonical: "Codex", variants: [("call dex", .auto)])
  let originalCreatedAt = dict.entries[0].createdAt

  // Simulate another process adding a word directly to dictionary.json.
  var diskRows = try JSONDecoder().decode([DictionaryEntry].self, from: Data(contentsOf: url))
  diskRows[0].useCount = 7
  diskRows[0].source = .llm
  diskRows.append(DictionaryEntry("many bar", "menu bar", mode: .auto, source: .spoken))
  try JSONEncoder().encode(diskRows).write(to: url)

  // Edit Codex without calling refresh() manually first.
  try dict.replaceGroup(
    canonical: "Codex",
    variants: [("call dex", .suggest), ("code x", .auto)],
    replacing: ["call dex"]
  )

  let loaded = try UserDictionary(url: url).entries
  #expect(loaded.contains { $0.variant == "many bar" && $0.canonical == "menu bar" })
  let kept = try #require(loaded.first { $0.variant == "call dex" })
  #expect(kept.mode == .suggest)
  #expect(kept.useCount == 7)
  #expect(kept.source == .llm)
  #expect(kept.createdAt == originalCreatedAt)
  #expect(loaded.contains { $0.variant == "code x" && $0.canonical == "Codex" && $0.mode == .auto })
}

@MainActor @Test func deleteAndRestoreOnlyBringsBackDeletedEntries() throws {
  let root = try tempDir()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appending(path: "dictionary.json")

  let dict = try UserDictionary(url: url)
  try dict.upsert(DictionaryEntry("a", "A", mode: .auto, source: .llm))
  try dict.upsert(DictionaryEntry("b", "B", mode: .suggest, source: .spoken))
  try dict.upsert(DictionaryEntry("c", "A", mode: .suggest, source: .user))

  let removed = try dict.remove(variants: ["a", "c"])
  #expect(Set(removed.map(\.variant)) == ["a", "c"])
  #expect(dict.entries.map(\.variant) == ["b"])

  // External process adds "d" after the deletion.
  var diskRows = try JSONDecoder().decode([DictionaryEntry].self, from: Data(contentsOf: url))
  diskRows.append(DictionaryEntry("d", "D", mode: .auto, source: .user))
  try JSONEncoder().encode(diskRows).write(to: url)

  try dict.restore(removed)
  let reloaded = try UserDictionary(url: url).entries
  #expect(Set(reloaded.map(\.variant)) == ["a", "b", "c", "d"])
  #expect(reloaded.first { $0.variant == "a" }?.source == .llm)
}

@MainActor @Test func replaceGroupReportsConflictingCanonical() throws {
  let root = try tempDir()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appending(path: "dictionary.json")

  let dict = try UserDictionary(url: url)
  try dict.replaceGroup(canonical: "Codex", variants: [("call dex", .auto)])
  do {
    try dict.replaceGroup(canonical: "Claude", variants: [("call dex", .suggest)])
    Issue.record("Expected conflict error")
  } catch {
    #expect(error.localizedDescription.contains("Codex"))
    #expect(error.localizedDescription.contains("call dex"))
  }
}

@Test func dictionaryGroupSummarizesCanonicalOnlyAndMixedModes() {
  let entries = [
    DictionaryEntry("Runon", "Runon", mode: .suggest),
    DictionaryEntry("call dex", "Codex", mode: .auto),
    DictionaryEntry("code x", "Codex", mode: .suggest),
    DictionaryEntry("many bar", "menu bar", mode: .auto),
    DictionaryEntry("cloude", "Claude", mode: .suggest),
  ]
  let groups = DictionaryGroup.group(entries)
  #expect(groups.map(\.canonical) == ["Runon", "Codex", "menu bar", "Claude"])
  #expect(groups[0].isCanonicalOnly)
  #expect(groups[0].modeSummary == .canonicalOnly)
  #expect(groups[1].modeSummary == .mixed(auto: 1, suggest: 1))
  #expect(groups[2].modeSummary == .autoOnly)
  #expect(groups[3].modeSummary == .suggestOnly)
}

// MARK: - SoundFixIgnoreStore.remove

@Test func soundFixIgnoreStoreRemove() throws {
  let root = try tempDir()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = SoundFixIgnoreStore(url: root.appending(path: "ignore.json"))

  try store.add("alpha")
  try store.add("beta")
  try store.remove(" alpha ")
  #expect(store.load() == ["beta"])
  // Removing an absent word is a safe no-op.
  try store.remove("gamma")
  #expect(store.load() == ["beta"])
}

// MARK: - SettingsRules

@Test func speechRoutingRespectsOwnWindowAndTextInput() {
  #expect(SpeechRouting.route(draftIsKey: true, ownWindowIsKey: true, editingText: true) == .draft)
  #expect(SpeechRouting.route(draftIsKey: false, ownWindowIsKey: true, editingText: true) == .insert)
  #expect(SpeechRouting.route(draftIsKey: false, ownWindowIsKey: true, editingText: false) == .draft)
  #expect(SpeechRouting.route(draftIsKey: false, ownWindowIsKey: false, editingText: false) == .paste)
}

@Test func runonStatusFromLampMapsEveryState() {
  #expect(RunonStatusKind.fromLamp("● 中　收音中 0:12") == .listening)
  #expect(RunonStatusKind.fromLamp("● 收音中 !") == .listening)
  #expect(RunonStatusKind.fromLamp("○ 中　待命，直接講就好") == .resting)
  #expect(RunonStatusKind.fromLamp("◌ 準備") == .preparing)
  #expect(RunonStatusKind.fromLamp("◌ 下載日文 42%") == .downloading)
  #expect(RunonStatusKind.fromLamp("⚠ 中斷") == .interrupted)
  #expect(RunonStatusKind.fromLamp("■ 已停止") == .stopped)
}

@Test func dictionaryEditorPrefillHandlesThreeCases() {
  let groups = DictionaryGroup.group([
    DictionaryEntry("read is", "Redis", mode: .auto),
    DictionaryEntry("Kubernetes", "Kubernetes", mode: .auto),
  ])
  #expect(DictionaryEditorRules.prefillAction(word: "read is", groups: groups) == .edit(groups[0]))
  #expect(DictionaryEditorRules.prefillAction(word: "Kubernetes", groups: groups) == .edit(groups[1]))
  #expect(DictionaryEditorRules.prefillAction(word: "post grass", groups: groups) == .addNew(misheardVariant: "post grass"))
  #expect(DictionaryEditorRules.prefillAction(word: "   ", groups: groups) == .addEmpty)
}

@Test func dictionaryEditorSavePreservesSelfEntryAndMergesExistingGroup() {
  let existing = DictionaryGroup.group([
    DictionaryEntry("Redis", "Redis", mode: .auto),
    DictionaryEntry("read is", "Redis", mode: .auto),
    DictionaryEntry("red is", "Redis", mode: .suggest),
  ])

  // Editing and renaming keeps the self-entry following the new canonical.
  let renamed = DictionaryEditorRules.savePlan(
    isNew: false,
    canonical: "Redis DB",
    variants: [("read is", .auto)],
    originalCanonical: "Redis",
    originalVariants: ["Redis", "read is", "red is"],
    existingGroups: existing
  )
  #expect(renamed.canonical == "Redis DB")
  #expect(renamed.variants.first?.variant == "Redis DB")
  #expect(renamed.variants.first?.mode == .auto)
  #expect(renamed.variants.contains { $0.variant == "read is" && $0.mode == .auto })

  // Adding a word whose canonical already exists merges new variants while keeping old ones.
  let merged = DictionaryEditorRules.savePlan(
    isNew: true,
    canonical: "Redis",
    variants: [("read is", .suggest), ("ray dis", .auto)],
    originalCanonical: nil,
    originalVariants: [],
    existingGroups: existing
  )
  #expect(merged.replacing == ["Redis", "read is", "red is"])
  #expect(merged.variants.count == 4)
  #expect(merged.variants.contains { $0.variant == "read is" && $0.mode == .auto })
  #expect(merged.variants.contains { $0.variant == "ray dis" && $0.mode == .auto })
}

@MainActor @Test func undoRedoCyclesThreeTimesSymmetrically() throws {
  let root = try tempDir()
  defer { try? FileManager.default.removeItem(at: root) }
  let dict = try UserDictionary(url: root.appending(path: "dictionary.json"))
  try dict.upsert(DictionaryEntry("a", "A", mode: .auto, source: .llm))
  try dict.upsert(DictionaryEntry("b", "B", mode: .suggest, source: .user))

  let undoManager = UndoManager()
  undoManager.groupsByEvent = false

  @MainActor final class Helper {
    let dict: UserDictionary
    let undoManager: UndoManager
    init(_ dict: UserDictionary, _ undoManager: UndoManager) {
      self.dict = dict
      self.undoManager = undoManager
    }
    func remove(_ variants: [String]) throws {
      let removed = try dict.remove(variants: variants)
      guard !removed.isEmpty else { return }
      undoManager.beginUndoGrouping()
      undoManager.registerUndo(withTarget: self) { target in
        MainActor.assumeIsolated { target.restore(removed) }
      }
      undoManager.endUndoGrouping()
    }
    func restore(_ entries: [DictionaryEntry]) {
      try! dict.restore(entries)
      let variants = entries.map(\.variant)
      undoManager.registerUndo(withTarget: self) { target in
        MainActor.assumeIsolated {
          let deleted = try! target.dict.remove(variants: variants)
          target.undoManager.registerUndo(withTarget: target) { t in
            MainActor.assumeIsolated { t.restore(deleted) }
          }
        }
      }
    }
  }

  let helper = Helper(dict, undoManager)
  try helper.remove(["a"])
  #expect(dict.entries.map(\.variant) == ["b"])

  // Cycle 1: Undo -> restored
  undoManager.undo()
  #expect(Set(dict.entries.map(\.variant)) == ["a", "b"])
  // Cycle 2: Redo -> deleted again
  undoManager.redo()
  #expect(dict.entries.map(\.variant) == ["b"])
  // Cycle 3: Undo -> restored again
  undoManager.undo()
  #expect(Set(dict.entries.map(\.variant)) == ["a", "b"])
}

@Test func hotKeyPolicyPreventsCollisionAndFormatsLabels() {
  #expect(HotKeyPolicy.resolve(toggle: "z", flip: "z") == (toggle: "z", flip: "x"))
  #expect(HotKeyPolicy.resolve(toggle: "x", flip: "x") == (toggle: "x", flip: "z"))
  #expect(HotKeyPolicy.resolve(toggle: "invalid", flip: nil) == (toggle: "z", flip: "x"))
  #expect(HotKeyPolicy.resolve(toggle: "d", flip: "r") == (toggle: "d", flip: "r"))
  #expect(!HotKeyPolicy.canPick("z", other: "Z"))
  #expect(HotKeyPolicy.canPick("x", other: "z"))
  #expect(HotKeyPolicy.formatLabel("z") == "⌥Z")
}

@Test func languageSectionRulesSplitsThreeBuckets() {
  let sections = LanguageSectionRules.split(
    supportedIDs: ["en-US", "zh-TW", "ja-JP", "ko-KR", "it-IT", "fr-FR", "nl-NL"],
    installedIDs: ["zh-TW", "en-US"],
    automaticID: "zh-TW",
    chosenID: "it-IT",
    excluding: "en-US"
  )
  #expect(sections.installed == ["zh-TW"])
  #expect(sections.suggested == ["fr-FR", "it-IT", "ja-JP", "ko-KR"])
  #expect(sections.others == ["nl-NL"])
}

@Test func updatePanelStateHandlesSelfBuiltHomebrewAndManual() {
  let selfBuilt = UpdatePanelState.make(
    currentVersion: "0.0.0",
    isChecking: false,
    result: .newer("0.2.1"),
    lastSuccess: .newer("0.2.1"),
    latestPublicVersion: "0.2.1",
    announced: nil,
    homebrewPath: "/opt/homebrew/bin/brew"
  )
  #expect(selfBuilt.isSelfBuilt)
  #expect(selfBuilt.headline == .selfBuilt(latestPublic: "0.2.1"))
  #expect(!selfBuilt.showsHomebrewUpdate)
  #expect(!selfBuilt.showsManualInstallCommand)
  #expect(!selfBuilt.showsSkipButton)

  let selfBuiltFailed = UpdatePanelState.make(
    currentVersion: "0.0.0",
    isChecking: false,
    result: .failed("timeout"),
    lastSuccess: nil,
    latestPublicVersion: nil,
    announced: nil,
    homebrewPath: nil
  )
  #expect(selfBuiltFailed.headline == .failed("timeout"))

  let brew = UpdatePanelState.make(
    currentVersion: "0.2.0",
    isChecking: false,
    result: .newer("0.2.1"),
    lastSuccess: .newer("0.2.1"),
    latestPublicVersion: "0.2.1",
    announced: "0.2.1",
    homebrewPath: "/opt/homebrew/bin/brew"
  )
  #expect(!brew.isSelfBuilt)
  #expect(brew.headline == .newer("0.2.1"))
  #expect(brew.showsHomebrewUpdate)
  #expect(!brew.showsManualInstallCommand)
  #expect(brew.showsSkipButton)

  let brewUpToDate = UpdatePanelState.make(
    currentVersion: "0.2.0",
    isChecking: false,
    result: .upToDate,
    lastSuccess: .upToDate,
    latestPublicVersion: "0.2.0",
    announced: nil,
    homebrewPath: "/opt/homebrew/bin/brew"
  )
  #expect(!brewUpToDate.showsHomebrewUpdate)
  #expect(!brewUpToDate.showsManualInstallCommand)

  let manual = UpdatePanelState.make(
    currentVersion: "0.2.0",
    isChecking: false,
    result: .upToDate,
    lastSuccess: .upToDate,
    latestPublicVersion: "0.2.0",
    announced: nil,
    homebrewPath: nil
  )
  #expect(manual.headline == .upToDate)
  #expect(!manual.showsHomebrewUpdate)
  #expect(!manual.showsManualInstallCommand)
  #expect(!manual.showsSkipButton)
}
