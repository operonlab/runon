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
  private var worker: Task<Void, Never>?
  private var failures = 0
  private var opened = false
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
  // It never worked, not even once.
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
    level.hear(audio)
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
      do { try run.feed(audio) } catch { failed(run, error) }
      return
    }
    held.append((audio, language))
    work()
  }
  func finish() async throws {
    closing = true
    await worker?.value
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
  private func failed(_ which: Recognition, _ error: Error) {
    guard run === which else { return }
    run = nil
    failures += 1
    lastError = error
    onTrouble?(error)
    Task { await which.cancel() }
    work()
  }
  private func work() {
    guard worker == nil, !dead else { return }
    worker = Task { await turn() }
  }
  private func turn() async {
    // Every return below must clear the worker without another suspension in between.
    defer { worker = nil }
    while !dead {
      let wanted = held.first?.language ?? language
      if run?.language != wanted || spent {
        if closing && held.isEmpty { return }
        if failures > 0 { try? await Task.sleep(for: .seconds(min(failures, 5))) }
        if dead { return }
        let old = run
        run = nil
        spent = false
        let opening = Task { try await open(wanted) }
        if let old {
          do { try await old.finish() } catch {
            // Better its last guess than nothing.
            if !old.pending.isEmpty { emit(.final(old.pending, segmentID: old.segment)) }
          }
        }
        do { run = try await opening.value } catch {
          failures += 1
          lastError = error
          onTrouble?(error)
          if failures >= 3 && (!opened || closing) {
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
        opened = true
        onReady?()
      }
      while let run, let first = held.first, first.language == run.language {
        held.removeFirst()
        do { try run.feed(first.audio) } catch { failed(run, error) }
      }
      if held.isEmpty, let run, run.language == language { return }
    }
  }
  private func open(_ language: Locale) async throws -> Recognition {
    let next = try await Recognition.open(
      language, preferSpeech: failures > 0, vocabulary: vocabulary()
    ) { [weak self] event in
      if case .final = event { self?.failures = 0 }
      self?.emit(event)
    }
    next.onVoice = { [weak self] in self?.onVoice?() }
    next.onError = { [weak self, weak next] error in
      if let next { self?.failed(next, error) }
    }
    return next
  }
}
