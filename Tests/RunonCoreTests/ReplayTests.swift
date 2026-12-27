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
