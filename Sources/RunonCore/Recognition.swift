import AVFAudio
import Foundation
import Speech

@MainActor final class Recognition {
  private let analyzer: SpeechAnalyzer
  private let converter: AnalyzerInputConverter
  private let stream = AsyncStream<AnalyzerInput>.makeStream()
  private var readers: [Task<Void, Error>] = []
  private let emit: (InputEvent) -> Void
  private(set) var segment = UUID().uuidString
  private var ending = false
  private var started = false
  private(set) var pending = ""
  let language: Locale
  private(set) var failure: Error?
  private(set) var changed = ContinuousClock.now
  var onError: ((Error) -> Void)?
  var onVoice: (() -> Void)?

  private init(
    _ language: Locale, modules: [any SpeechModule], format: AVAudioFormat,
    emit: @escaping (InputEvent) -> Void
  ) {
    self.language = language
    analyzer = SpeechAnalyzer(modules: modules)
    converter = AnalyzerInputConverter(analyzerFormat: format)
    self.emit = emit
  }

  // SpeechTranscriber is only the second try after a failure, and only where its model is already
  // here. A missing model is an error; another language never stands in for it.
  static func open(
    _ language: Locale, preferSpeech: Bool = false, vocabulary: [String] = [],
    emit: @escaping (InputEvent) -> Void
  ) async throws -> Recognition
  {
    func same(_ locale: Locale) -> Bool { Languages.id(locale) == Languages.id(language) }
    // No SpeechDetector: it holds back audio until it is sure of speech, and that costs the
    // beginning of sentences.
    let module: any SpeechModule
    if preferSpeech, let locale = await SpeechTranscriber.installedLocales.first(where: same) {
      module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
    } else if let locale = await DictationTranscriber.installedLocales.first(where: same) {
      module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
    } else {
      throw VoiceError(String(localized: "這個語言的辨識模型還沒下載"))
    }
    let modules = [module]
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
      throw VoiceError(String(localized: "無相容的辨識音訊格式"))
    }
    let run = Recognition(language, modules: modules, format: format, emit: emit)
    if !vocabulary.isEmpty {
      let context = AnalysisContext()
      context.contextualStrings[.general] = vocabulary
      try await run.analyzer.setContext(context)
    }
    try await run.analyzer.prepareToAnalyze(in: format)
    run.read { [weak run] in
      if let dictation = module as? DictationTranscriber {
        for try await result in dictation.results {
          run?.receive(String(result.text.characters), final: result.isFinal)
        }
      } else if let speech = module as? SpeechTranscriber {
        for try await result in speech.results {
          run?.receive(String(result.text.characters), final: result.isFinal)
        }
      }
    }
    do { try await run.analyzer.start(inputSequence: run.stream.stream) } catch {
      await run.cancel()
      throw error
    }
    return run
  }
  private func read(_ body: @escaping @MainActor () async throws -> Void) {
    readers.append(
      Task { [weak self] in
        do {
          try await body()
          if self?.ending == false { throw VoiceError(String(localized: "辨識串流提前結束")) }
        } catch {
          if self?.ending == false {
            self?.failure = error
            self?.onError?(error)
          }
          throw error
        }
      })
  }
  private func receive(_ heard: String, final: Bool) {
    guard !Task.isCancelled else { return }
    var text = (try? Languages.traditional(heard, in: language)) ?? heard
    for mark in "，。、？！" { text = text.replacingOccurrences(of: " \(mark)", with: "\(mark)") }
    if !text.isEmpty { onVoice?() }
    if final { pending = "" } else if text != pending {
      pending = text
      changed = .now
    }
    emit(final ? .final(text, segmentID: segment) : .partial(text, segmentID: segment))
    if final { segment = UUID().uuidString }
  }
  func feed(_ buffer: AVAudioPCMBuffer) throws {
    // A recognizer that hears speech in its first second can lose the whole sentence, or most of
    // it. Silence in front prevents that, and takes no time to pass.
    if !started {
      started = true
      let format = buffer.format
      if let quiet = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * 2))
      {
        quiet.frameLength = quiet.frameCapacity
        for part in UnsafeMutableAudioBufferListPointer(quiet.mutableAudioBufferList) {
          if let data = part.mData { memset(data, 0, Int(part.mDataByteSize)) }
        }
        try pass(quiet)
      }
    }
    try pass(buffer)
  }
  private func pass(_ buffer: AVAudioPCMBuffer) throws {
    for chunk in try converter.convert(buffer, at: nil) { stream.continuation.yield(chunk) }
  }
  func finish() async throws {
    ending = true
    // It has no deadline of its own, and stopping or quitting waits for it.
    var late = false
    let deadline = Task { [analyzer] in
      try await Task.sleep(for: .seconds(10))
      late = true
      await analyzer.cancelAndFinishNow()
    }
    defer { deadline.cancel() }
    do {
      for chunk in try converter.flush() { stream.continuation.yield(chunk) }
      stream.continuation.finish()
      try await analyzer.finalizeAndFinishThroughEndOfInput()
      for reader in readers { try await reader.value }
      if late { throw VoiceError(String(localized: "辨識串流提前結束")) }
    } catch {
      await cancel()
      throw error
    }
  }
  func cancel() async {
    ending = true
    stream.continuation.finish()
    readers.forEach { $0.cancel() }
    await analyzer.cancelAndFinishNow()
  }
}

// Plays a recording through the same relay as the microphone.
@MainActor public final class AudioFileSource: InputSource {
  private let url: URL
  private let channel = AsyncStream<InputEvent>.makeStream()
  public var events: AsyncStream<InputEvent> { channel.stream }
  private var stopped = false
  private let language: Locale
  private let switches: [(second: Double, language: Locale)]
  private let realtime: Bool
  private let vocabulary: [String]
  // switches: when to change the language, as the shortcut does.
  public init(
    url: URL, language: Locale, switches: [(second: Double, language: Locale)] = [],
    realtime: Bool = false, vocabulary: [String] = []
  ) {
    self.vocabulary = vocabulary
    self.url = url
    self.language = language
    self.switches = switches
    self.realtime = realtime
  }
  public func start() async {
    defer { channel.continuation.finish() }
    var failure: Error?
    let relay = Relay(language, vocabulary: { [vocabulary] in vocabulary }) { [channel] in
      channel.continuation.yield($0)
    }
    relay.onGivingUp = { failure = $0 }
    do {
      let file = try AVAudioFile(forReading: url)
      relay.prepare()
      channel.continuation.yield(.status(.listening))
      var due = switches[...]
      while !stopped && file.framePosition < file.length {
        if let failure { throw failure }
        guard let block = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)
        else {
          throw VoiceError(String(localized: "音訊緩衝區配置失敗"))
        }
        let time = Double(file.framePosition) / file.processingFormat.sampleRate
        while let next = due.first, next.second <= time {
          relay.change(to: next.language)
          due.removeFirst()
        }
        try file.read(into: block)
        if block.frameLength == 0 { break }
        relay.feed(block)
        if realtime {
          try await Task.sleep(for: .seconds(Double(block.frameLength) / block.format.sampleRate))
        } else {
          await Task.yield()
        }
      }
      try await relay.finish()
      channel.continuation.yield(.status(.stopped))
    } catch {
      await relay.cancel()
      channel.continuation.yield(.status(.failed(error.localizedDescription)))
    }
  }
  public func stop() async { stopped = true }
}
