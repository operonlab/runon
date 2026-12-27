import AVFAudio
import Foundation
import Testing

@testable import RunonCore

// Plays a recording in real time and types it the way the app does.
// VOICE_AUDIO_FILE=<file> VOICE_LANGUAGE=zh-TW [VOICE_SWITCHES=5.0:en-US,11.5:zh-TW]
private let env = ProcessInfo.processInfo.environment

@MainActor @Test(.enabled(if: env["VOICE_AUDIO_FILE"] != nil))
func replay() async throws {
  let switches = (env["VOICE_SWITCHES"] ?? "").split(separator: ",").map {
    let part = $0.split(separator: ":")
    return (second: Double(part[0])!, language: Locale(identifier: String(part[1])))
  }
  let source = AudioFileSource(
    url: URL(filePath: env["VOICE_AUDIO_FILE"]!),
    language: Locale(identifier: env["VOICE_LANGUAGE"] ?? "zh-TW"), switches: switches,
    realtime: true)
  let began = ContinuousClock.now
  func stamp() -> String { String(format: "%6.2f", began.duration(to: .now) / .seconds(1)) }
  var stable = StableText()
  var typed = ""
  var finals = StableText()
  var final = ""
  var state: InputStatus?
  func type(_ text: String) {
    guard !text.isEmpty else { return }
    typed += text
    print("TYPED", stamp(), text)
  }
  let ticking = Task {
    while !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(150))
      type(stable.take(at: .now))
    }
  }
  let feeding = Task { await source.start() }
  for await event in source.events {
    switch event {
    case .partial(let text, _):
      stable.update(text, at: .now)
      if env["VOICE_VERBOSE"] != nil { print("HEARD", stamp(), text) }
    case .final(let text, _):
      type(stable.finish(text))
      final += finals.finish(text)
      print("FINAL", stamp(), text)
    case .breath: stable.breathe()
    case .status(let status): state = status
    }
  }
  ticking.cancel()
  await feeding.value
  print("RESULT typed ", typed)
  print("RESULT final ", final)
  #expect(state == .stopped)
  // Commas move until the end and a word may change its spelling; no part may be missing.
  let a = Array(typed.filter { $0.isLetter || $0.isNumber })
  let b = Array(final.filter { $0.isLetter || $0.isNumber })
  let changes = b.difference(from: a).count
  print("RESULT letters", b.count, "changed", changes)
  #expect(changes * 20 <= b.count, "what was typed early differs from the final text")
  #expect(abs(a.count - b.count) <= 2)
}

// VOICE_DOWNLOAD=ko-KR: fetches Apple's model for a language that is not on this Mac yet.
@MainActor @Test(.enabled(if: env["VOICE_DOWNLOAD"] != nil))
func download() async throws {
  let language = Locale(identifier: env["VOICE_DOWNLOAD"]!)
  let id = Languages.id(language)
  print("DOWNLOAD before", await Languages.installed().sorted())
  let began = ContinuousClock.now
  var last = -1
  try await Languages.download(language) {
    let percent = Int($0 * 100)
    if percent != last { print("DOWNLOAD", began.duration(to: .now), percent) }
    last = percent
  }
  print("DOWNLOAD after", began.duration(to: .now), await Languages.installed().sorted())
  #expect(await Languages.installed().contains(id))
}

// VOICE_BREAK=<file>: the recognizer fails in mid-sentence; the text must come out once and whole.
@MainActor @Test(.enabled(if: env["VOICE_BREAK"] != nil))
func recognizerFails() async throws {
  var stable = StableText()
  var typed = ""
  var final = ""
  var troubles = 0
  let relay = Relay(Locale(identifier: "zh-TW"), vocabulary: { [] }) { event in
    switch event {
    case .partial(let text, _): stable.update(text, at: .now)
    case .final(let text, _):
      typed += stable.finish(text)
      final += text
    case .breath: stable.breathe()
    default: break
    }
  }
  relay.onTrouble = { _ in troubles += 1 }
  relay.prepare()
  let file = try AVAudioFile(forReading: URL(filePath: env["VOICE_BREAK"]!))
  var broken = false
  while file.framePosition < file.length {
    let block = try #require(
      AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1600))
    try file.read(into: block)
    relay.feed(block)
    try await Task.sleep(for: .milliseconds(98))
    typed += stable.take(at: .now)
    if !broken, file.framePosition > file.length / 2 {
      broken = true
      print("BREAK after", typed)
      relay.breakForTesting()
    }
  }
  try await relay.finish()
  print("RESULT typed ", typed)
  print("RESULT final ", final)
  #expect(troubles == 1)
  #expect(typed.filter(\.isLetter).count == final.filter(\.isLetter).count)
}

@MainActor @Test func unusableLanguageGivesUp() async throws {
  var reason: Error?
  let relay = Relay(Locale(identifier: "xx-XX"), vocabulary: { [] }) { _ in }
  relay.pause = .milliseconds(1)
  relay.onGivingUp = { reason = $0 }
  relay.prepare()
  for _ in 0..<200 where reason == nil { try await Task.sleep(for: .milliseconds(20)) }
  #expect(reason != nil)
  await #expect(throws: (any Error).self) { try await relay.finish() }
}
