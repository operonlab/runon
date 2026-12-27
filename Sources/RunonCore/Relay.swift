import AVFAudio
import Foundation

// Passes the audio to one recognizer at a time and keeps the order when that recognizer changes,
// for another language, after a failure, or to close a finished stretch of text. Audio that arrives in between waits; nothing of it is
// skipped, and the old recognizer's last words always come out before the new one's first.
@MainActor final class Relay {
  private let vocabulary: () -> [String]
  private let emit: (InputEvent) -> Void
  private var run: Recognition?
  private var held: [(audio: AVAudioPCMBuffer, language: Locale)] = []
  // Audio the current recognizer has not turned into final text; played again if it fails.
  private var unsettled: [AVAudioPCMBuffer] = []
  private var unsettledSeconds = 0.0
  static let patience = 5
  var pause = Duration.seconds(1)
  private var worker: Task<Void, Never>?
  private var failures = 0
  private var closing = false
  private var dead = false
  private var lastError: Error?
  private var spent = false
  private var level = Level()
  // Applies to audio fed from now on.
  private(set) var language: Locale
  var onVoice: (() -> Void)?
  var onReady: (() -> Void)?
  var onTrouble: ((Error) -> Void)?
  // Several tries in a row failed.
  var onGivingUp: ((Error) -> Void)?
  var isOpen: Bool { run != nil }
  var isRecovering: Bool { run == nil && lastError != nil }
  var isWaiting: Bool { !held.isEmpty || worker != nil }

  init(
    _ language: Locale, vocabulary: @escaping () -> [String], emit: @escaping (InputEvent) -> Void
  ) {
    self.language = language
    self.vocabulary = vocabulary
    self.emit = emit
  }
  func prepare() { work() }
  func change(to next: Locale) {
    guard Languages.id(next) != Languages.id(language) else { return }
    language = next
    work()
  }
  func feed(_ audio: AVAudioPCMBuffer) {
    let quiet = level.silence
    level.hear(audio)
    if quiet >= .milliseconds(500) && level.silence == .zero { emit(.breath) }
    // A new recognizer takes over in silence. Asking the old one to close its text and go on
    // drops words when speech resumes at that moment.
    if worker == nil, let run,
      CapturePolicy.shouldSettle(
        pending: run.pending.count, silence: level.silence,
        unchanged: run.changed.duration(to: .now))
    {
      spent = true
      work()
    }
    if worker == nil, let run, run.language == language {
      pass(audio, to: run)
      return
    }
    held.append((audio, language))
    work()
  }
  func finish() async throws {
    closing = true
    while let worker { await worker.value }
    if let lastError, run == nil { throw lastError }
    try await run?.finish()
    run = nil
  }
  func cancel() async {
    dead = true
    worker?.cancel()
    held = []
    await run?.cancel()
    run = nil
  }
  func breakForTesting() { if let run { failed(run, VoiceError("test")) } }
  private func failed(_ which: Recognition, _ error: Error) {
    guard run === which else { return }
    run = nil
    retake(which)
    failures += 1
    lastError = error
    onTrouble?(error)
    Task { await which.cancel() }
    work()
  }
  private func pass(_ audio: AVAudioPCMBuffer, to run: Recognition) {
    unsettled.append(audio)
    unsettledSeconds += Double(audio.frameLength) / audio.format.sampleRate
    while unsettledSeconds > 180, let first = unsettled.first {
      unsettledSeconds -= Double(first.frameLength) / first.format.sampleRate
      unsettled.removeFirst()
    }
    do { try run.feed(audio) } catch { failed(run, error) }
  }
  // The next recognizer hears this stretch again from its beginning. What was typed of it is
  // matched with the new text, so it does not appear twice.
  private func retake(_ failed: Recognition) {
    held = unsettled.map { ($0, failed.language) } + held
    settle()
    emit(.partial("", segmentID: failed.segment))
  }
  private func settle() {
    unsettled = []
    unsettledSeconds = 0
  }
  private func work() {
    guard worker == nil, !dead, failures < Self.patience else { return }
    worker = Task { await turn() }
  }
  private func turn() async {
    // Every return below must clear the worker without another suspension in between.
    defer { worker = nil }
    while !dead {
      let wanted = held.first?.language ?? language
      if run?.language != wanted || spent {
        if closing && held.isEmpty { return }
        if failures > 0 { try? await Task.sleep(for: pause * min(failures, 5)) }
        if dead { return }
        let old = run
        run = nil
        spent = false
        // Two recognizers of one language share an engine, and the old one closing disturbs the new
        // one. Only another language can be made ready meanwhile.
        let early = old.map { $0.language != wanted } ?? false
        let opening = early ? Task { try await open(wanted) } : nil
        if let old {
          do {
            try await old.finish()
            settle()
          } catch {
            retake(old)
            failures += 1
          }
        }
        do {
          let next = if let opening { try await opening.value } else { try await open(wanted) }
          // It may have failed while the old one was finishing, or the old one's audio came back
          // and is in another language.
          if let error = next.failure { throw error }
          if let first = held.first, first.language != next.language {
            await next.cancel()
            continue
          }
          run = next
        } catch {
          failures += 1
          lastError = error
          onTrouble?(error)
          if failures >= Self.patience {
            onGivingUp?(error)
            return
          }
          continue
        }
        if dead {
          await run?.cancel()
          run = nil
          return
        }
        lastError = nil
        onReady?()
      }
      while let run, let first = held.first, first.language == run.language {
        held.removeFirst()
        pass(first.audio, to: run)
      }
      if held.isEmpty, let run, run.language == language { return }
    }
  }
  private func open(_ language: Locale) async throws -> Recognition {
    let next = try await Recognition.open(
      language, preferSpeech: failures > 0, vocabulary: vocabulary()
    ) { [weak self] event in
      // Not on partial text: audio that breaks the recognizer each time would be tried forever.
      if case .final = event {
        self?.failures = 0
        self?.settle()
      }
      self?.emit(event)
    }
    next.onVoice = { [weak self] in self?.onVoice?() }
    next.onError = { [weak self, weak next] error in
      if let next { self?.failed(next, error) }
    }
    return next
  }
}
