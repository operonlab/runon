import Foundation
@testable import RunonCore
import Testing

private func makeTempDir() throws -> URL {
  let dir = FileManager.default.temporaryDirectory
    .appending(path: "runon-eventlog-test-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

@Test func mixedLegacyAndNewFormatsReadAcrossRotatedFiles() throws {
  let dir = try makeTempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let logURL = dir.appending(path: "events.log")
  let rotated1 = EventLog.rotatedURL(for: logURL, index: 1)

  let legacy = "1798577920.5\tstart\t-\n1798577925.0\tapp\tcom.apple.Finder\n"
  try Data(legacy.utf8).write(to: rotated1)

  let modern = """
    2026-12-30T14:02:11.204+08:00\tstalled\treason=mic-changed:_MacBook_->AirPods
    2026-12-30T14:02:12.000+08:00\tstop\treason=manual sec=10 typed=2 chars=12 stalls=1 fixed=0
    """
  try Data((modern + "\n").utf8).write(to: logURL)

  let entries = EventLog.readEntries(from: logURL)
  #expect(entries.count == 4)
  #expect(entries[0].isLegacy == true)
  #expect(entries[0].kind == "start")
  #expect(entries[1].kind == "app")
  #expect(entries[2].isLegacy == false)
  #expect(entries[2].kind == "stalled")
  #expect(entries[3].kind == "stop")
  #expect(entries[3].isLegacy == false)
  try EventLog.report(logURL)
}

@Test func rotationKeepsFiveFilesAndDropsSixth() throws {
  let dir = try makeTempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let logURL = dir.appending(path: "events.log")
  let fixed = Date(timeIntervalSince1970: 1_800_000_000)
  let log = EventLog(url: logURL, maxBytes: 120, maxFiles: 5, clock: { fixed })

  for i in 0..<25 {
    log.write("event", "index=\(i) padding=abcdefghijklmnopqrstuvwxyz0123456789")
  }
  log.flush()

  let files = EventLog.allFiles(for: logURL, maxFiles: 5)
  #expect(files.count == 5)
  #expect(FileManager.default.fileExists(atPath: EventLog.rotatedURL(for: logURL, index: 4).path))
  #expect(!FileManager.default.fileExists(atPath: EventLog.rotatedURL(for: logURL, index: 5).path))

  let dirPerms = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
  let filePerms = try FileManager.default.attributesOfItem(atPath: logURL.path)[.posixPermissions] as? Int
  #expect(dirPerms == 0o700)
  #expect(filePerms == 0o600)

  let entries = EventLog.readEntries(from: logURL, maxFiles: 5)
  #expect(!entries.contains { $0.detail.contains("index=0 ") })
  #expect(entries.contains { $0.detail.contains("index=24 ") })
}

@Test func previousExitDetectionHandlesCleanCrashLegacyAndEmptyAfterRotation() throws {
  let dir = try makeTempDir()
  let diagDir = dir.appending(path: "DiagnosticReports")
  defer { try? FileManager.default.removeItem(at: dir) }
  try FileManager.default.createDirectory(at: diagDir, withIntermediateDirectories: true)

  let logURL = dir.appending(path: "events.log")

  // Clean exit
  try Data("2026-12-30T14:00:00.000+08:00\tquit\treason=normal\n".utf8).write(to: logURL)
  #expect(EventLog.previousExit(from: logURL, diagnosticReportsDir: diagDir) == .clean)

  // Legacy last line is treated as clean
  try Data("1798577920.5\tstart\t-\n".utf8).write(to: logURL)
  #expect(EventLog.previousExit(from: logURL, diagnosticReportsDir: diagDir) == .clean)

  // Crash with matching .ips filename (and an older one that must be ignored)
  let crashTime = ISO8601DateFormatter().date(from: "2026-12-30T14:05:00+08:00")!
  try Data("2026-12-30T14:05:00.000+08:00\tstart\tlang=zh-TW\n".utf8).write(to: logURL)
  let oldIPS = diagDir.appending(path: "Runon-old.ips")
  let newIPS = diagDir.appending(path: "Runon-new.ips")
  let otherIPS = diagDir.appending(path: "OtherApp.ips")
  try Data("old".utf8).write(to: oldIPS)
  try Data("new".utf8).write(to: newIPS)
  try Data("other".utf8).write(to: otherIPS)
  try FileManager.default.setAttributes([.modificationDate: crashTime.addingTimeInterval(-60)], ofItemAtPath: oldIPS.path)
  try FileManager.default.setAttributes([.modificationDate: crashTime.addingTimeInterval(60)], ofItemAtPath: newIPS.path)
  try FileManager.default.setAttributes([.modificationDate: crashTime.addingTimeInterval(60)], ofItemAtPath: otherIPS.path)

  let crashed = EventLog.previousExit(from: logURL, diagnosticReportsDir: diagDir)
  #expect(crashed == .unclean(lastKind: "start", lastTime: crashTime, crashReports: ["Runon-new.ips"]))

  // Rotation just happened: current events.log is empty, previous file holds the last non-quit line
  try Data().write(to: logURL)
  try Data("2026-12-30T14:05:00.000+08:00\tstalled\treason=unknown\n".utf8)
    .write(to: EventLog.rotatedURL(for: logURL, index: 1))
  let rotatedCrash = EventLog.previousExit(from: logURL, diagnosticReportsDir: diagDir)
  #expect(rotatedCrash == .unclean(lastKind: "stalled", lastTime: crashTime, crashReports: ["Runon-new.ips"]))
}

@Test func writeFailureDoesNotThrowAndReportsOnlyOnce() throws {
  let dir = try makeTempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  // Make the target path a directory so opening it as a file fails.
  let badLog = dir.appending(path: "events.log")
  try FileManager.default.createDirectory(at: badLog, withIntermediateDirectories: true)

  final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    var count = 0
    func inc() {
      lock.lock()
      count += 1
      lock.unlock()
    }
  }
  let counter = Counter()
  let log = EventLog(url: badLog, onWriteError: { _ in counter.inc() })
  log.write("start", "lang=en-US")
  log.write("stalled", "reason=unknown")
  log.write("stop", "reason=manual")
  log.flush()
  #expect(counter.count == 1)
}

@Test func aFlappingPhonofixIsWrittenOnceAndCounted() {
  let coalescer = EventCoalescer()
  var lines: [String] = []
  for _ in 0..<40 {
    for key in ["event=timeout ms=50", "event=restarted", "event=started version=0.2.1"] {
      lines += coalescer.ingest(key: key, detail: key).map(\.detail)
    }
  }
  #expect(lines == ["event=timeout ms=50", "event=restarted", "event=started version=0.2.1"])
  #expect(coalescer.flush().map(\.detail).first == "event=timeout ms=50 total=40")
  #expect(coalescer.flush().isEmpty)
  // The next recording starts over.
  #expect(coalescer.ingest(key: "a", detail: "a").count == 1)
}

@Test func latencyIsTheLastWordsBeforeAPauseNotTheOnesInMidSentence() {
  var stats = SessionStats()
  let t = ContinuousClock.now
  stats.recordVoice(at: t)
  stats.recordDelivered(chars: 2, at: t + .milliseconds(10))
  stats.recordVoice(at: t + .milliseconds(300))
  stats.recordDelivered(chars: 2, at: t + .milliseconds(1100))
  stats.recordVoice(at: t + .seconds(5))
  stats.recordDelivered(chars: 2, at: t + .milliseconds(5400))
  #expect(stats.latenciesMS == [800])
  let summary = stats.formatSummary(reason: "manual", seconds: 6)
  #expect(summary.contains("typed=3 chars=6"))
  #expect(summary.contains("lat_max_ms=800"))
}

@MainActor @Test func secretPhraseNeverAppearsInLogsOrDiagnostics() throws {
  let dir = try makeTempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let secret = "AMBER_FALCON_SECRET_9472"
  let dictURL = dir.appending(path: "dictionary.json")
  let transcriptURL = dir.appending(path: "transcript.json")
  let logURL = dir.appending(path: "events.log")

  let dict = try UserDictionary(url: dictURL)
  try dict.replaceGroup(canonical: "Kubernetes", variants: [("kubernet", .auto)], replacing: [])
  let transcript = try Transcript(TextPipeline(dict), url: transcriptURL)
  let segment = try transcript.consume(.final("testing \(secret) with kubernet", segmentID: "s1"))
  #expect(segment != nil)

  var stats = SessionStats()
  let log = EventLog(url: logURL)
  log.write("start", "lang=en-US mic=Built-in phonofix=off")
  stats.recordCorrections(transcript.lastChanges.count)
  if let segment {
    stats.recordDelivered(chars: segment.processed.count)
    log.write("draft", "chars=\(segment.processed.count)")
    log.write("final", String(segment.raw.count))
  }
  log.write("stop", stats.formatSummary(reason: "manual", seconds: 5))
  log.flush()

  let rawLog = try String(contentsOf: logURL, encoding: .utf8)
  #expect(!rawLog.contains(secret))
  #expect(!rawLog.contains("kubernet"))
  #expect(!rawLog.contains("Kubernetes"))

  let diagnostics = EventLog.formatDiagnostics(
    DiagnosticInfo(
      version: "0.2.1",
      macOS: "27.3",
      model: "MacBookPro",
      architecture: "arm64",
      micPermission: "authorized",
      accessibilityPermission: "trusted",
      phonofixStatus: "off",
      primaryLanguage: "en-US",
      secondLanguage: "none",
      currentLanguage: "en-US",
      toggleKey: "⌥Z",
      flipKey: "⌥X",
      soundFixEnabled: false,
      autoUpdateEnabled: false,
      loginItemStatus: "disabled",
      dictionaryCount: dict.entries.count,
      installKind: "self-built",
      recentLogLines: EventLog.recentLines(from: logURL)
    )
  )
  #expect(!diagnostics.contains(secret))
  #expect(!diagnostics.contains("kubernet"))
  #expect(!diagnostics.contains("Kubernetes"))
}

@Test func sanitizeReplacesHomeWithTildeStripsControlCharsAndTruncates() {
  let home = "/Users/example"
  let raw = "cannot open \(home)/secret\nline2\tcol2 " + String(repeating: "x", count: 400)
  let cleaned = EventLog.sanitizeFreeText(raw, homePath: home)
  #expect(!cleaned.contains(home))
  #expect(cleaned.contains("~/secret"))
  #expect(!cleaned.contains("\n"))
  #expect(!cleaned.contains("\t"))
  #expect(cleaned.count <= EventLog.maxNoteLength)
}

@MainActor @Test func stallReasonIncludesPreviousAndNextMicrophoneOnChange() {
  let changed = AppleSpeechSource.stallReasonForDeviceChange(previous: "MacBook", next: "AirPods")
  #expect(changed.contains("MacBook"))
  #expect(changed.contains("AirPods"))
  let same = AppleSpeechSource.stallReasonForDeviceChange(previous: "MacBook", next: "MacBook")
  #expect(same == "audio-config-changed")
}

@Test func anOlderLogIsNoLongerReadableByOthers() throws {
  let dir = try makeTempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let url = dir.appending(path: "events.log")
  try Data("1798577927.43\tstop\tmanual\n".utf8).write(to: url)
  try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
  let log = EventLog(url: url)
  log.write("launch")
  log.flush()
  let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
  #expect(mode == 0o600)
}
