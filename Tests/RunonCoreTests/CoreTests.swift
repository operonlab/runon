import AVFAudio
import Foundation
import Testing

@testable import RunonCore

private func fixture() throws -> URL {
  let dir = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appending(path: ".build/" + UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

@MainActor @Test func dictionary() throws {
  let url = try fixture().appending(path: "dictionary.json")
  let dict = try UserDictionary(url: url)
  try dict.upsert(.init("測試", "test", mode: .auto, source: .spoken))
  try dict.upsert(.init("正常", "候選", mode: .suggest, source: .llm))
  let pipeline = TextPipeline(dict)
  let result = try pipeline.process("软件测试正常")
  #expect(result.text == "軟件test正常")
  #expect(result.suggestions.map(\.canonical) == ["候選"])
  #expect(try UserDictionary(url: url).entries.map(\.useCount) == [1, 0])
  try dict.setEnabled(false, for: "測試")
  #expect(try pipeline.process("测试").text == "測試")
  try dict.setEnabled(true, for: "測試")
  #expect(try pipeline.process("测试").text == "test")
  try dict.upsert(.init("測試", "新版", mode: .auto))
  #expect(try pipeline.process("测试").text == "新版")
}

@MainActor @Test func wordsAddedWhileRunning() throws {
  let url = try fixture().appending(path: "dictionary.json")
  let dict = try UserDictionary(url: url)
  let pipe = TextPipeline(dict)
  #expect(try pipe.process("用 Call dex 做").text == "用 Call dex 做")
  let rows = [
    DictionaryEntry("call Dex", "Codex", mode: .auto, source: .llm),
    DictionaryEntry("many bar", "menu bar", mode: .auto, source: .llm),
  ]
  try JSONEncoder().encode(rows).write(to: url)
  #expect(try pipe.process("用 Call dex 做").text == "用 Codex 做")
  #expect(try pipe.process("上面的many bar顯示").text == "上面的menu bar顯示")
  #expect(try pipe.process("Germany bar 跟 many bars").text == "Germany bar 跟 many bars")
  #expect(dict.vocabulary == ["Codex", "menu bar"])
  try Data("[{".utf8).write(to: url)
  #expect(try pipe.preview("call dex") == "Codex")
}

@MainActor @Test func brokenDictionary() throws {
  let url = try fixture().appending(path: "dictionary.json")
  let dict = try UserDictionary(url: url)
  let bad = Data("[{".utf8)
  try bad.write(to: url)
  #expect(throws: (any Error).self) { try UserDictionary(url: url) }
  #expect(throws: (any Error).self) { try dict.upsert(.init("甲", "乙", mode: .auto)) }
  #expect(try Data(contentsOf: url) == bad)
}

@MainActor @Test func scriptAndJournal() async throws {
  let dir = try fixture()
  let url = dir.appending(path: "journal.jsonl")
  let dict = try UserDictionary(url: dir.appending(path: "dict"))
  try dict.upsert(.init("測試", "test", mode: .auto))
  let pipeline = TextPipeline(dict)
  let transcript = try Transcript(pipeline, url: url)
  let source: any InputSource = ScriptedSource([
    .status(.listening), .final("软件", segmentID: "a"),
    .partial("测", segmentID: "b"), .partial("测试", segmentID: "b"),
    .final("测试", segmentID: "b"), .status(.stopped),
  ])
  await source.start()
  for await event in source.events {
    try transcript.consume(event)
    if case .final(_, "a") = event { try transcript.edit("手改") }
    if case .partial = event { #expect(transcript.draft == "手改") }
  }
  #expect(transcript.draft == "手改test")
  #expect(transcript.partials.isEmpty)
  let handle = try FileHandle(forWritingTo: url)
  try handle.seekToEnd()
  try handle.write(contentsOf: Data("{".utf8))
  try handle.close()
  let restored = try Transcript(pipeline, url: url)
  #expect(restored.segments == transcript.segments)
  #expect(restored.segments.map(\.raw) == ["软件", "测试"])
  #expect(restored.draft == "手改test")
  try restored.consume(.final("三", segmentID: "c"))
  #expect(try Transcript(pipeline, url: url).draft == "手改test三")
}

@Test func audioWindowSlides() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let folder = home.appending(path: "run")
  defer { try? FileManager.default.removeItem(at: home) }
  let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
  let block = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
  block.frameLength = 8000
  func count() throws -> Int {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).count
  }
  let archive = Archive(folder)
  for _ in 0..<300 {
    try archive.append(AVReadOnlyAudioPCMBuffer(copying: block), needed: false)
  }
  // Five minutes with nothing pending leave ten seconds and the open file.
  #expect(try count() <= Archive.kept + 1)
  for _ in 0..<60 {
    try archive.append(AVReadOnlyAudioPCMBuffer(copying: block), needed: true)
  }
  #expect(try count() >= 12)
  let joined = try #require(try Leftover.join(folder))
  #expect(try AVAudioFile(forReading: joined).length >= 60 * 8000)
  #expect(try Leftover.folders(in: home).map(\.lastPathComponent) == ["run"])
  try archive.append(AVReadOnlyAudioPCMBuffer(copying: block), needed: false)
  #expect(try count() <= Archive.kept + 2)
  archive.close()
}

@MainActor @Test func tmuxRoundTrip() async throws {
  #expect(throws: VoiceError.self) { try TmuxPaneTarget(pane: "%0", path: "/missing/tmux") }
  // Darwin limits UNIX socket paths to 103 bytes. Reserve a private short directory.
  let root = try fixture().deletingLastPathComponent()
  var dir: URL
  repeat {
    dir = root.appending(path: String(UUID().uuidString.prefix(3)))
  } while FileManager.default.fileExists(atPath: dir.path)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  let dest = dir.appending(path: "capture").path
  var pane = try TmuxPaneTarget(pane: "%0", socket: "voicetest")
  pane.socketDirectory = dir.path
  let receiver = #"stty raw -echo && printf '\033[?2004h' && exec cat > "$TMUX_TMPDIR/capture""#
  _ = try pane.run(["new-session", "-d", "-s", "voice", receiver])
  defer {
    do { _ = try pane.run(["kill-server"]) } catch { Issue.record("清理測試伺服器失敗 \(error)") }
  }
  for _ in 0..<100 {
    if FileManager.default.fileExists(atPath: dest),
      try pane.run(["display-message", "-p", "#{bracket_paste_flag}"]) == "1\n"
    {
      break
    }
    try await Task.sleep(for: .milliseconds(20))
  }
  let expected = (0..<40).map { String(repeating: "繁", count: 98) + String(format: "%02d", $0) }
    .joined(separator: "\n")
  try pane.send(expected + "\r\n\n")
  let packet = Data(("\u{1b}[200~" + expected + "\u{1b}[201~").utf8)
  let file = URL(filePath: dest)
  for _ in 0..<100 {
    if try Data(contentsOf: file).count >= packet.count { break }
    try await Task.sleep(for: .milliseconds(20))
  }
  try await Task.sleep(for: .milliseconds(100))
  let bytes = try Data(contentsOf: file)
  #expect(bytes.count == packet.count)
  #expect(bytes.elementsEqual(packet))
  #expect(try pane.run(["list-buffers"]) == "")
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["VOICE_AUDIO_FILE"] != nil))
func appleAudioFile() async throws {
  let path = try #require(ProcessInfo.processInfo.environment["VOICE_AUDIO_FILE"])
  let words = try ProcessInfo.processInfo.environment["VOICE_DICTIONARY"].map {
    try UserDictionary(url: URL(filePath: $0)).vocabulary
  }
  let source = AudioFileSource(url: URL(filePath: path), realtime: true, vocabulary: words ?? [])
  let began = ContinuousClock.now
  let feeding = Task { await source.start() }
  var states = [InputStatus]()
  var finals = [String]()
  var partials = 0
  for await event in source.events {
    if case .status(let state) = event { states.append(state) }
    if case .partial = event { partials += 1 }
    if case .final(let text, _) = event, !text.isEmpty {
      finals.append(text)
      print("FINAL at", began.duration(to: .now), text)
    }
  }
  await feeding.value
  print("PARTIALS", partials)
  #expect(states == [.listening, .stopped])
  // The clip has a long pause: text before it must settle on its own.
  #expect(finals.count >= 2)
}

@MainActor @Test func outboxKeepsOrderAndLosesNothing() async throws {
  var typed = ""
  var calls = 0
  var lost = ""
  let box = Outbox(
    deliver: { text in
      calls += 1
      // Every third attempt fails, as when a modifier key is held.
      if calls % 3 == 0 { throw VoiceError("held") }
      try await Task.sleep(for: .milliseconds(20))
      typed += text
    }, gaveUp: { text, _ in lost += text })
  let pieces = (0..<200).map { "\($0)，" }
  for piece in pieces {
    box.add(piece)
    try await Task.sleep(for: .milliseconds(2))
  }
  await box.drain()
  #expect(typed == pieces.joined())
  #expect(lost == "")
  #expect(calls < 100)

  let stuck = Outbox(
    patience: .milliseconds(150), deliver: { _ in throw VoiceError("no") },
    gaveUp: { text, _ in lost += text })
  stuck.add("甲")
  stuck.add("乙")
  await stuck.drain()
  #expect(lost == "甲乙")
}

@Test func stableTextOnlyAppends() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant { t0.advanced(by: .milliseconds(ms)) }
  var s = StableText()
  s.update("你聽得到我的嗎？", at: at(0))
  #expect(s.take(at: at(300)) == "")
  s.update("你聽得到我的聲音嗎？", at: at(300))
  // Only the part both guesses agree on is old enough.
  #expect(s.take(at: at(500)) == "你聽得到我的")
  #expect(s.take(at: at(900)) == "聲音嗎")
  s.update("你聽得到我的聲音嗎？打開 men", at: at(900))
  s.update("你聽得到我的聲音嗎？打開 menu bar", at: at(1000))
  #expect(s.take(at: at(1450)) == "？打開 ")
  #expect(s.finish("你聽得到我的聲音嗎？打開 menu bar。") == "menu bar。")
  s.update("下一段", at: at(3000))
  #expect(s.take(at: at(3500)) == "下一段")
  #expect(s.finish("下一段") == "")
}

@Test func englishWaitsForTheFinalWord() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant { t0.advanced(by: .milliseconds(ms)) }
  var s = StableText()
  s.update("Uber", at: at(0))
  #expect(s.take(at: at(900)) == "")
  #expect(s.finish("Opus") == "Opus")
  s.update("這個交給 Uber。", at: at(1000))
  #expect(s.take(at: at(1900)) == "這個交給 ")
  s.update("這個交給 Opus 負責", at: at(2000))
  #expect(s.take(at: at(2500)) == "Opus 負責")
  #expect(s.finish("這個交給 Opus 負責") == "")
  // A long English sentence still flows; only its tail waits.
  s.update("please open the menu bar now", at: at(3000))
  #expect(s.take(at: at(3500)) == "please open the ")
}

@Test func pauseIsNotAnAudioOutage() {
  for second in 0...65 {
    #expect(!CapturePolicy.needsRebuild(bufferGap: .milliseconds(100)))
    #expect(!CapturePolicy.shouldStop(voiceGap: .seconds(second)))
  }
  #expect(!CapturePolicy.needsRebuild(bufferGap: .milliseconds(4999)))
  #expect(CapturePolicy.needsRebuild(bufferGap: .seconds(5)))
  #expect(!CapturePolicy.shouldStop(voiceGap: .seconds(1799)))
  #expect(CapturePolicy.shouldStop(voiceGap: .seconds(1800)))
  #expect(!CapturePolicy.shouldSettle(pending: "", quiet: .seconds(9)))
  #expect(!CapturePolicy.shouldSettle(pending: "字", quiet: .milliseconds(1100)))
  #expect(CapturePolicy.shouldSettle(pending: "字", quiet: .milliseconds(1200)))
}
