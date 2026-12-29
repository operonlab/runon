import Foundation
import Testing

@testable import RunonCore

private func tempDir() throws -> URL {
  let dir = FileManager.default.temporaryDirectory
    .appending(path: "runon-soundfix-test-\(UUID().uuidString)")
  try FileManager.default.createDirectory(
    at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  return dir
}

private func writeScript(_ body: String, in dir: URL, name: String = "phonofix") throws -> URL {
  let url = dir.appending(path: name)
  try Data(body.utf8).write(to: url, options: .atomic)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
  return url
}

private func waitUntil(
  timeout: Duration = .seconds(3),
  _ predicate: @Sendable () -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while ContinuousClock.now < deadline {
    if predicate() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return predicate()
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  func increment() {
    lock.lock()
    value += 1
    lock.unlock()
  }
  func get() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

@Test func statusDetectionMissingOutdatedAvailable() throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }

  #expect(SoundFix.check(candidates: [dir.appending(path: "nope").path]) == .missing)

  let old = try writeScript(
    """
    #!/bin/sh
    echo "phonofix 0.2.0"
    """, in: dir, name: "phonofix-old")
  #expect(SoundFix.check(candidates: [old.path]) == .outdated(path: old.path, version: "0.2.0"))

  let good = try writeScript(
    """
    #!/bin/sh
    echo "phonofix 0.2.1"
    """, in: dir, name: "phonofix-good")
  #expect(SoundFix.check(candidates: [old.path, good.path]) == .available(path: good.path, version: "0.2.1"))
}

@Test func termsExcludeMixedScriptAndVariantsAndProtectIncludesSuggestAndIgnored() {
  var entries = [
    DictionaryEntry("錯字甲", "正確甲", mode: .auto),
    DictionaryEntry("提示寫法", "提示目標", mode: .suggest),
    DictionaryEntry("停用錯字", "停用目標", mode: .auto),
    DictionaryEntry("混寫", "哪一些 tool", mode: .auto),
    DictionaryEntry("English typo", "Codex", mode: .auto),
  ]
  entries[2].enabled = false

  let terms = SoundFix.terms(from: entries)
  #expect(terms.contains("正確甲"))
  #expect(terms.contains("提示目標"))
  #expect(terms.contains("Codex"))
  #expect(!terms.contains("停用目標"))
  #expect(!terms.contains("哪一些 tool"))
  #expect(!terms.contains("錯字甲"))
  #expect(!terms.contains("提示寫法"))

  #expect(SoundFix.protect(entries: entries, ignored: ["別改詞", "提示寫法"]) == ["別改詞", "提示寫法"])
}

@Test func normalRewriteAndLineBreakAndDisabledNoSpawn() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let marker = dir.appending(path: "spawned")

  let script = try writeScript(
    """
    #!/bin/sh
    if [ "$1" = "--version" ]; then echo "phonofix 0.2.1"; exit 0; fi
    touch "\(marker.path)"
    while IFS= read -r line; do
      if [ "$line" = "用叩德思做" ]; then
        printf '{"text":"用Codex做","changes":[{"start":3,"end":12,"original":"叩德思","replacement":"Codex","score":0.9}]}\\n'
      else
        printf '{"text":"%s","changes":[]}\\n' "$line"
      fi
    done
    """, in: dir)

  let fixer = SoundFix(candidates: [script.path], timeout: .milliseconds(500), initialTimeout: .seconds(1))
  let entries = [DictionaryEntry("扣得思", "Codex", mode: .auto)]

  fixer.start(enabled: false, entries: entries, ignored: [])
  #expect(fixer.correct("用叩德思做").text == "用叩德思做")
  #expect(!FileManager.default.fileExists(atPath: marker.path))

  fixer.start(enabled: true, entries: entries, ignored: [], executablePath: script.path)
  #expect(await waitUntil { fixer.isReady() })

  let result = fixer.correct("用叩德思做")
  #expect(result.text == "用Codex做")
  #expect(result.changes == [SoundFixChange(start: 3, end: 12, original: "叩德思", replacement: "Codex", score: 0.9)])
  #expect(FileManager.default.fileExists(atPath: marker.path))

  #expect(fixer.correct("").text == "")
  #expect(fixer.correct("甲\n乙").text == "甲\n乙")
  #expect(fixer.correct("甲\u{2028}乙").text == "甲\u{2028}乙")
  fixer.stopAndWait()
}

@Test func hangsMidLineDieGarbageAndThreeFailuresDisable() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }

  let script = try writeScript(
    """
    #!/bin/sh
    if [ "$1" = "--version" ]; then echo "phonofix 0.2.1"; exit 0; fi
    while IFS= read -r line; do
      case "$line" in
        hang) sleep 5 ;;
        die) printf '{"text":"half'; exit 0 ;;
        garbage) printf 'not-json\\n' ;;
        *) printf '{"text":"%s","changes":[]}\\n' "$line" ;;
      esac
    done
    """, in: dir)

  let disabledCount = Counter()
  let fixer = SoundFix(candidates: [script.path], timeout: .milliseconds(80), initialTimeout: .seconds(1))
  fixer.setOnDisabled { disabledCount.increment() }
  let entries = [DictionaryEntry("a", "Codex", mode: .auto)]
  fixer.start(enabled: true, entries: entries, ignored: [], executablePath: script.path)
  #expect(await waitUntil { fixer.isReady() })

  #expect(fixer.correct("hang").text == "hang")
  #expect(await waitUntil { fixer.isReady() })
  #expect(fixer.correct("die").text == "die")
  #expect(await waitUntil { fixer.isReady() })
  #expect(fixer.correct("garbage").text == "garbage")
  #expect(await waitUntil { disabledCount.get() == 1 })

  #expect(fixer.correct("ok").text == "ok")
  #expect(fixer.currentWorkerPID() == nil)
  fixer.stopAndWait()
}

@Test func lateResponseNeverCrossesToNextSentence() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }

  let script = try writeScript(
    """
    #!/bin/sh
    if [ "$1" = "--version" ]; then echo "phonofix 0.2.1"; exit 0; fi
    while IFS= read -r line; do
      if [ "$line" = "slow" ]; then
        sleep 0.25
        printf '{"text":"LATE_FIRST","changes":[]}\\n'
      else
        printf '{"text":"GOOD_%s","changes":[]}\\n' "$line"
      fi
    done
    """, in: dir)

  let fixer = SoundFix(candidates: [script.path], timeout: .milliseconds(100), initialTimeout: .seconds(1))
  let entries = [DictionaryEntry("a", "Codex", mode: .auto)]
  fixer.start(enabled: true, entries: entries, ignored: [], executablePath: script.path)
  #expect(await waitUntil { fixer.isReady() })

  #expect(fixer.correct("slow").text == "slow")
  #expect(await waitUntil { fixer.isReady() })
  #expect(fixer.correct("second").text == "GOOD_second")
  fixer.stopAndWait()
}

@Test func restartsWhenDictionaryOrIgnoreChangesAndPassesArgs() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = dir.appending(path: "args.log")

  let script = try writeScript(
    """
    #!/bin/sh
    if [ "$1" = "--version" ]; then echo "phonofix 0.2.1"; exit 0; fi
    terms=""
    protect=""
    prev=""
    for arg in "$@"; do
      if [ "$prev" = "--terms" ]; then terms="$arg"; fi
      if [ "$prev" = "--protect" ]; then protect="$protect,$arg"; fi
      prev="$arg"
    done
    printf 'PID=%s PROTECT=%s TERMS=%s\\n' "$$" "$protect" "$(cat "$terms")" >> "\(log.path)"
    while IFS= read -r line; do
      printf '{"text":"%s","changes":[]}\\n' "$line"
    done
    """, in: dir)

  let fixer = SoundFix(candidates: [script.path], timeout: .milliseconds(500), initialTimeout: .seconds(1))
  let initial = [
    DictionaryEntry("錯字", "Codex", mode: .auto),
    DictionaryEntry("提示", "目標", mode: .suggest),
    DictionaryEntry("混", "哪一些 tool", mode: .auto),
  ]
  fixer.start(enabled: true, entries: initial, ignored: ["勿改"], executablePath: script.path)
  #expect(await waitUntil { fixer.isReady() })
  let pid1 = fixer.currentWorkerPID()
  #expect(pid1 != nil)

  let updated = initial + [DictionaryEntry("新錯", "Runon", mode: .auto)]
  fixer.updateConfiguration(entries: updated, ignored: ["勿改", "再勿改"])
  #expect(await waitUntil { fixer.isReady() && fixer.currentWorkerPID() != pid1 })
  let pid2 = fixer.currentWorkerPID()
  #expect(pid2 != nil && pid2 != pid1)

  let content = try String(contentsOf: log, encoding: .utf8)
  #expect(content.contains("Codex"))
  #expect(content.contains("Runon"))
  #expect(!content.contains("哪一些 tool"))
  #expect(!content.contains("錯字"))
  #expect(content.contains("提示"))
  #expect(content.contains("勿改"))
  #expect(content.contains("再勿改"))
  fixer.stopAndWait()
}

@MainActor @Test func previewAndProcessAgreeAndIgnoreStorePersists() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let counter = dir.appending(path: "calls")

  let script = try writeScript(
    """
    #!/bin/sh
    if [ "$1" = "--version" ]; then echo "phonofix 0.2.1"; exit 0; fi
    while IFS= read -r line; do
      if [ "$line" != " " ]; then echo x >> "\(counter.path)"; fi
      if [ "$line" = "用叩德思" ]; then
        printf '{"text":"用Codex","changes":[{"start":3,"end":12,"original":"叩德思","replacement":"Codex"}]}\\n'
      else
        printf '{"text":"%s","changes":[]}\\n' "$line"
      fi
    done
    """, in: dir)

  let dict = try UserDictionary(url: dir.appending(path: "dict.json"))
  try dict.upsert(.init("扣得思", "Codex", mode: .auto))
  let ignoreStore = SoundFixIgnoreStore(url: dir.appending(path: "phonofix-ignore.json"))
  let fixer = SoundFix(candidates: [script.path], timeout: .milliseconds(500), initialTimeout: .seconds(1))
  fixer.start(enabled: true, entries: dict.entries, ignored: ignoreStore.load(), executablePath: script.path)
  #expect(await waitUntil { fixer.isReady() })

  let pipeline = TextPipeline(dict, soundFix: fixer, ignoreStore: ignoreStore)
  let preview = try pipeline.preview("用叩德思")
  let final = try pipeline.process("用叩德思")
  #expect(preview == "用Codex")
  #expect(final.text == preview)
  #expect(final.changes.count == 1)
  let calls = try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count
  #expect(calls == 1)

  try ignoreStore.add("叩德思")
  #expect(ignoreStore.load() == ["叩德思"])
  fixer.stopAndWait()
}

@Test func callerNeverBlocksWhenChildStallsOnStartup() throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }

  let script = try writeScript(
    """
    #!/bin/sh
    if [ "$1" = "--version" ]; then sleep 3; echo "phonofix 0.2.1"; exit 0; fi
    sleep 3
    """, in: dir)

  let fixer = SoundFix(
    candidates: [script.path],
    timeout: .milliseconds(50),
    initialTimeout: .seconds(1),
    checkTimeout: .seconds(2))
  let entries = [DictionaryEntry("a", "Codex", mode: .auto)]

  func elapsedMS(_ work: () -> Void) -> Double {
    let start = ContinuousClock.now
    work()
    let c = start.duration(to: ContinuousClock.now).components
    return Double(c.seconds) * 1000.0 + Double(c.attoseconds) / 1e15
  }

  let startMS = elapsedMS { fixer.start(enabled: true, entries: entries, ignored: []) }
  let correctMS = elapsedMS { #expect(fixer.correct("hello").text == "hello") }
  let updateMS = elapsedMS {
    fixer.updateConfiguration(entries: entries + [DictionaryEntry("b", "Runon", mode: .auto)], ignored: ["x"])
  }
  let stopMS = elapsedMS { fixer.stop() }

  #expect(startMS <= 80)
  #expect(correctMS <= 80)
  #expect(updateMS <= 80)
  #expect(stopMS <= 80)
  fixer.stopAndWait()
}

@Test func rapidDictionaryUpdatesDuringWarmupLeaveOnlyLatestAndNoLeaks() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let pidLog = dir.appending(path: "pids.log")

  let script = try writeScript(
    """
    #!/bin/sh
    if [ "$1" = "--version" ]; then echo "phonofix 0.2.1"; exit 0; fi
    terms=""
    prev=""
    for arg in "$@"; do
      if [ "$prev" = "--terms" ]; then terms="$arg"; fi
      prev="$arg"
    done
    echo "$$:$terms" >> "\(pidLog.path)"
    while IFS= read -r line; do
      if grep -q "Term50" "$terms"; then
        printf '{"text":"FINAL_%s","changes":[]}\\n' "$line"
      else
        printf '{"text":"OLD_%s","changes":[]}\\n' "$line"
      fi
    done
    """, in: dir)

  let fixer = SoundFix(candidates: [script.path], timeout: .milliseconds(50), initialTimeout: .seconds(1))
  fixer.start(
    enabled: true,
    entries: [DictionaryEntry("t0", "Term0", mode: .auto)],
    ignored: [],
    executablePath: script.path)

  let reader = Task.detached {
    for i in 0..<80 {
      _ = fixer.correct("msg\(i)")
      try? await Task.sleep(for: .milliseconds(1))
    }
  }
  for i in 1...50 {
    fixer.updateConfiguration(
      entries: [DictionaryEntry("t\(i)", "Term\(i)", mode: .auto)],
      ignored: [])
  }
  await reader.value

  #expect(await waitUntil(timeout: .seconds(3)) { fixer.isReady() })
  #expect(fixer.correct("check").text == "FINAL_check")
  fixer.stopAndWait()

  let lines = try String(contentsOf: pidLog, encoding: .utf8).split(separator: "\n")
  for line in lines {
    let parts = line.split(separator: ":", maxSplits: 1)
    guard parts.count == 2 else { continue }
    if let pid = Int32(parts[0]) {
      #expect(kill(pid, 0) != 0)
    }
    let termsDir = URL(filePath: String(parts[1])).deletingLastPathComponent()
    #expect(!FileManager.default.fileExists(atPath: termsDir.path))
  }
}

@Test func highlightRangesHandlesDuplicateWordsAndTailOffset() {
  // Input: "叩德思說叩德思", only the second occurrence (bytes 12..<21) changes to "Codex".
  let input = "叩德思說叩德思"
  let processed = "叩德思說Codex"
  let change = SoundFixChange(start: 12, end: 21, original: "叩德思", replacement: "Codex")

  // Full segment delivered.
  let fullRanges = SoundFix.highlightRanges(
    input: input, processed: processed, deliveredTail: processed, changes: [change])
  #expect(fullRanges == [NSRange(location: 4, length: 5)])

  // Prefix already typed ("叩德思說"), only tail "Codex" is appended.
  let tailRanges = SoundFix.highlightRanges(
    input: input, processed: processed, deliveredTail: "Codex", changes: [change])
  #expect(tailRanges == [NSRange(location: 0, length: 5)])

  // Change already fell before the delivered tail: nothing to underline.
  let firstChange = SoundFixChange(start: 0, end: 9, original: "叩德思", replacement: "Codex")
  let earlierRanges = SoundFix.highlightRanges(
    input: input, processed: "Codex說叩德思", deliveredTail: "叩德思", changes: [firstChange])
  #expect(earlierRanges.isEmpty)

  // Bad offsets never guess.
  let bad = SoundFixChange(start: 99, end: 105, original: "叩德思", replacement: "Codex")
  #expect(SoundFix.highlightRanges(
    input: input, processed: processed, deliveredTail: processed, changes: [bad]).isEmpty)
}

@Test func startupFailuresAreRetriedThenReported() async throws {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  // Dies on its first start and works on the second.
  let flaky = try writeScript(
    """
    #!/bin/sh
    if [ ! -e "\(dir.path)/seen" ]; then touch "\(dir.path)/seen"; exit 1; fi
    while IFS= read -r line; do printf '{"text":"fixed","changes":[]}\\n'; done
    """, in: dir, name: "flaky")
  let broken = try writeScript("#!/bin/sh\nexit 1\n", in: dir, name: "broken")
  let entries = [DictionaryEntry("a", "Codex", mode: .auto)]
  let reports = Counter()
  let fixer = SoundFix(candidates: [flaky.path])
  fixer.setOnDisabled { reports.increment() }
  fixer.start(enabled: true, entries: entries, ignored: [], executablePath: flaky.path)
  #expect(await waitUntil { fixer.isReady() })
  #expect(fixer.correct("x").text == "fixed")
  #expect(reports.get() == 0)

  fixer.start(enabled: true, entries: entries, ignored: [], executablePath: broken.path)
  #expect(await waitUntil { reports.get() == 1 })
  #expect(fixer.correct("x").text == "x")
  fixer.stopAndWait()
}

@Test func realPhonofixIfInstalled() async {
  let status = SoundFix.check()
  guard case .available(let path, let version) = status else {
    print("SKIP realPhonofixIfInstalled: \(status)")
    return
  }
  let fixer = SoundFix(candidates: [path], timeout: .milliseconds(500), initialTimeout: .seconds(2))
  let entries = [DictionaryEntry("叩德思", "Codex", mode: .auto)]
  fixer.start(enabled: true, entries: entries, ignored: [], executablePath: path)
  #expect(await waitUntil { fixer.isReady() })
  let result = fixer.correct("Codex")
  #expect(result.text == "Codex")
  fixer.stopAndWait()
  print("realPhonofixIfInstalled OK: \(version)")
}
