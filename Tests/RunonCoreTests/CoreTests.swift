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
  let result = try pipeline.process("軟件測試正常")
  #expect(result.text == "軟件test正常")
  #expect(result.suggestions.map(\.canonical) == ["候選"])
  #expect(try UserDictionary(url: url).entries.map(\.useCount) == [1, 0])
  try dict.setEnabled(false, for: "測試")
  #expect(try pipeline.process("測試").text == "測試")
  try dict.setEnabled(true, for: "測試")
  #expect(try pipeline.process("測試").text == "test")
  try dict.upsert(.init("測試", "新版", mode: .auto))
  #expect(try pipeline.process("測試").text == "新版")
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
    .status(.listening), .final("軟件", segmentID: "a"),
    .partial("測", segmentID: "b"), .partial("測試", segmentID: "b"),
    .final("測試", segmentID: "b"), .status(.stopped),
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
  #expect(restored.segments.map(\.raw) == ["軟件", "測試"])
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
    try archive.append(AVReadOnlyAudioPCMBuffer(copying: block), needed: false, language: "zh-TW")
  }
  // Five minutes with nothing pending leave ten seconds and the open file.
  #expect(try count() <= Archive.kept + 1)
  for _ in 0..<60 {
    try archive.append(AVReadOnlyAudioPCMBuffer(copying: block), needed: true, language: "zh-TW")
  }
  #expect(try count() >= 12)
  let joined = try Leftover.join(folder)
  #expect(joined.map(\.language) == ["zh-TW"])
  #expect(try AVAudioFile(forReading: joined[0].audio).length >= 60 * 8000)
  #expect(try Leftover.folders(in: home).map(\.lastPathComponent) == ["run"])
  try archive.append(AVReadOnlyAudioPCMBuffer(copying: block), needed: false, language: "zh-TW")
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
  #expect(s.take(at: at(1900)) == " 這個交給 ")
  s.update("這個交給 Opus 負責", at: at(2000))
  #expect(s.take(at: at(2500)) == "Opus 負責")
  #expect(s.finish("這個交給 Opus 負責") == "")
  // A long English sentence still flows; only its tail waits.
  s.update("please open the menu bar now", at: at(3000))
  #expect(s.take(at: at(3500)) == " please open the ")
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
  func settles(_ pending: Int, _ silence: Double) -> Bool {
    CapturePolicy.shouldSettle(
      pending: pending, silence: .seconds(silence), unchanged: .seconds(silence))
  }
  #expect(!settles(0, 9))
  #expect(!settles(30, 3.9))
  #expect(settles(30, 4))
  #expect(settles(401, 1.3))
  #expect(!CapturePolicy.shouldSettle(pending: 9, silence: .seconds(9), unchanged: .seconds(1)))
}

@Test func leftoverKeepsLanguagesApart() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let folder = home.appending(path: "run")
  defer { try? FileManager.default.removeItem(at: home) }
  let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
  let block = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
  block.frameLength = 8000
  let archive = Archive(folder)
  for language in ["zh-TW", "zh-TW", "en-US", "zh-TW"] {
    try archive.append(AVReadOnlyAudioPCMBuffer(copying: block), needed: true, language: language)
  }
  archive.close()
  let joined = try Leftover.join(folder)
  #expect(joined.map(\.language) == ["zh-TW", "en-US", "zh-TW"])
  let lengths = try joined.map { try AVAudioFile(forReading: $0.audio).length }
  #expect(lengths == [16000, 8000, 8000])
}

@Test func onlyTraditionalChineseIsConverted() throws {
  func out(_ id: String) throws -> String {
    try Languages.traditional("学校体声", in: Locale(identifier: id))
  }
  #expect(try out("zh-TW") == "學校體聲")
  #expect(try out("zh-HK") == "學校體聲")
  for id in ["ja-JP", "zh-CN", "yue-CN", "en-US"] { #expect(try out(id) == "学校体声") }
}

@Test func languageNamesAndTags() {
  let all = ["zh-TW", "zh-CN", "en-US", "en-GB", "ja-JP", "ko-KR", "de-DE"].map(Locale.init(identifier:))
  #expect(Languages.name(all[0], among: all) == "中文（台灣）")
  #expect(Languages.name(all[4], among: all) == "日本語")
  #expect(all.map { Languages.tag($0, against: nil) } == ["中", "中", "EN", "EN", "日", "한", "DE"])
  #expect(Languages.tag(all[2], against: all[3]) == "US")
}

@Test func segmentsJoinWithTheSpacesTheyNeed() {
  func typed(_ finals: [String]) -> String {
    var s = StableText()
    return finals.map { s.finish($0) }.joined()
  }
  #expect(typed([" We are done.", "So go", " home"]) == "We are done. So go home")
  #expect(typed(["說了一句話。", " We need it.", "所以"]) == "說了一句話。We need it.所以")
  #expect(typed(["說了一句話", "We need it", "所以"]) == "說了一句話 We need it 所以")
  #expect(typed(["会議です。", "はい"]) == "会議です。はい")
  #expect(typed(["안녕하세요", "네"]) == "안녕하세요 네")
}

@Test func abandonedSegmentLosesNothing() {
  let t0 = ContinuousClock.now
  var s = StableText()
  s.update("你聽得到我的聲音", at: t0)
  #expect(s.take(at: t0.advanced(by: .milliseconds(600))) == "你聽得到我的聲音")
  s.update("你聽得到我的聲音嗎", at: t0.advanced(by: .milliseconds(700)))
  #expect(s.abandon() == "嗎")
  #expect(s.finish("下一段") == " 下一段")
}

@Test func rewrittenBeginningNeitherSwallowsNorRepeats() {
  func rest(_ typed: String, _ final: String) -> String {
    let done = StableText.resume(Array(typed), in: Array(final))
    return String(Array(final).dropFirst(done))
  }
  #expect(rest("明日の会議は、午後3時から", "明日の会議は午後3時から始まります") == "始まります")
  #expect(rest("明日の会議は午後3時からはじ", "明日の会議は午後3時から始まります") == "まります")
  #expect(rest("我要去", "我要去台北") == "台北")
  #expect(rest("我像去", "我想要去台北") == "台北")
  #expect(rest("你好", "你好") == "")

  // Also while the sentence is still growing.
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant { t0.advanced(by: .milliseconds(ms)) }
  var s = StableText()
  s.update("会議は、午後", at: at(0))
  #expect(s.take(at: at(600)) == "会議は、午後")
  s.update("会議は午後3時", at: at(700))
  #expect(s.take(at: at(1300)) == "3時")
  #expect(s.finish("会議は午後3時です") == "です")
}

@Test func aPauseLeavesABreak() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant { t0.advanced(by: .milliseconds(ms)) }
  func say(_ steps: [(Int, String)], final: String) -> String {
    var s = StableText()
    var out = ""
    var steps = steps[...]
    for ms in stride(from: 0, through: 8000, by: 100) {
      while let step = steps.first, step.0 <= ms {
        if ms >= 1600 { s.breathe() }
        s.update(step.1, at: at(ms))
        steps.removeFirst()
      }
      out += s.take(at: at(ms))
    }
    return out + s.finish(final)
  }
  // The recognizer's own mark arrives in time and is kept.
  #expect(
    say([(0, "看起來會"), (100, "看起來會。"), (1600, "看起來會但"), (1900, "看起來會，但是")], final: "看起來會，但是")
      == "看起來會，但是")
  // It arrives too late, or never.
  #expect(
    say([(0, "時間夠久"), (1600, "時間夠久有時候"), (2600, "時間夠久，有時候又不")], final: "時間夠久，有時候又不")
      == "時間夠久 有時候又不")
  // Commas moving about in front do not move the break.
  #expect(
    say([(0, "今天，天氣很好"), (1600, "今天，天氣很好我們"), (2300, "今天天氣很好我們去")], final: "今天天氣很好我們去玩")
      == "今天，天氣很好 我們去玩")
  // Late words without a silence are only a slow recognizer.
  var slow = StableText()
  slow.update("時間夠久", at: at(0))
  let first = slow.take(at: at(1000))
  slow.update("時間夠久有時候", at: at(2000))
  #expect(first + slow.finish("時間夠久有時候") == "時間夠久有時候")
  // No pause, no space; and none in Japanese.
  #expect(say([(0, "時間夠久"), (700, "時間夠久有時候")], final: "時間夠久有時候") == "時間夠久有時候")
  #expect(say([(0, "行きました"), (1600, "行きました明日")], final: "行きました明日") == "行きました明日")
}

@Test func aStutterIsNotTyped() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant { t0.advanced(by: .milliseconds(ms)) }
  var s = StableText()
  s.update("我現在在", at: at(0))
  #expect(s.take(at: at(800)) == "我現在")
  s.update("我現在這樣", at: at(900))
  #expect(s.take(at: at(1500)) == "這樣")
  // A real doubled word only comes a little later.
  s.update("我現在這樣試試", at: at(1600))
  #expect(s.take(at: at(2200)) == "試")
  #expect(s.take(at: at(2900)) == "試")
}

@Test func automaticLanguageFollowsTheMac() async {
  func pick(_ preferred: String...) async -> String {
    Languages.id(await Languages.automatic(preferred))
  }
  #expect(await pick("zh-Hant-TW", "en-TW") == "zh-TW")
  #expect(await pick("zh-Hans-CN") == "zh-CN")
  #expect(await pick("ja-TW") == "ja-JP")
  #expect(await pick("fr") == "fr-FR")
  #expect(await pick("en") == "en-US")
  #expect(await pick("xx", "ko-KR") == "ko-KR")
  #expect(await pick("xx") == "en-US")
}

@Test func textHeardAgainIsTypedOnce() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant { t0.advanced(by: .milliseconds(ms)) }
  var s = StableText()
  s.update("昨天我把新版本", at: at(0))
  #expect(s.take(at: at(600)) == "昨天我把新版本")
  s.update("", at: at(700))
  s.update("昨天", at: at(900))
  s.update("昨天我把", at: at(1000))
  #expect(s.take(at: at(1700)) == "")
  s.update("昨天我把新版本裝好", at: at(1800))
  #expect(s.take(at: at(2400)) == "裝好")
  #expect(s.finish("昨天我把新版本裝好了") == "了")
}

@Test func onlyTypesWhereTextGoes() {
  func ok(_ role: String?, _ app: String = "com.example.app", editable: Bool = false) -> Bool {
    TypingPlace.accepts(role: role, editable: editable, app: app)
  }
  let finder = "com.apple.finder"
  #expect(!ok("AXList", finder))
  #expect(!ok("AXTable", finder))
  #expect(!ok(nil, finder))
  #expect(ok("AXTextField", finder))
  #expect(!ok("AXButton"))
  #expect(!ok("AXLink"))
  #expect(ok("AXTextArea"))
  // A terminal reports only its window, a spreadsheet its cell, some apps nothing at all.
  #expect(ok("AXWindow"))
  #expect(ok("AXCell"))
  #expect(ok(nil))
}
