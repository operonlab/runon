import AVFAudio
import Foundation
import Speech

@MainActor final class Recognition {
  private let analyzer: SpeechAnalyzer
  private let converter: AnalyzerInputConverter
  private let stream = AsyncStream<AnalyzerInput>.makeStream()
  private var readers: [Task<Void, Error>] = []
  private let emit: (InputEvent) -> Void
  private var segment = UUID().uuidString
  private var ending = false
  private var pending = ""
  private var changed = ContinuousClock.now
  private var settling: Task<Void, Never>?
  var onError: ((Error) -> Void)?
  var onVoice: (() -> Void)?

  private init(
    modules: [any SpeechModule], format: AVAudioFormat, emit: @escaping (InputEvent) -> Void
  ) {
    analyzer = SpeechAnalyzer(modules: modules)
    converter = AnalyzerInputConverter(analyzerFormat: format)
    self.emit = emit
  }

  static func open(
    preferSpeech: Bool = false, vocabulary: [String] = [],
    emit: @escaping (InputEvent) -> Void
  ) async throws -> Recognition
  {
    func taiwan(_ locale: Locale) -> Bool {
      locale.language.languageCode?.identifier == "zh" && locale.region?.identifier == "TW"
    }
    let detector = SpeechDetector(
      detectionOptions: .init(sensitivityLevel: .medium), reportResults: true)
    let module: any SpeechModule
    if !preferSpeech, let locale = await DictationTranscriber.installedLocales.first(where: taiwan)
    {
      module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
    } else if let locale = await SpeechTranscriber.installedLocales.first(where: taiwan) {
      module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
    } else if let locale = await DictationTranscriber.installedLocales.first(where: taiwan) {
      module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
    } else {
      throw VoiceError("找不到已安裝的 zh-TW 辨識模型")
    }
    let modules = [module, detector]
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
      throw VoiceError("無相容的辨識音訊格式")
    }
    let run = Recognition(modules: modules, format: format, emit: emit)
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
    run.read { [weak run] in
      for try await result in detector.results where result.speechDetected { run?.onVoice?() }
    }
    do { try await run.analyzer.start(inputSequence: run.stream.stream) } catch {
      await run.cancel()
      throw error
    }
    run.settleOnPause()
    return run
  }
  private func read(_ body: @escaping @MainActor () async throws -> Void) {
    readers.append(
      Task { [weak self] in
        do {
          try await body()
          if self?.ending == false { throw VoiceError("辨識串流提前結束") }
        } catch {
          if self?.ending == false { self?.onError?(error) }
          throw error
        }
      })
  }
  // Long dictation keeps everything volatile until the end of input, so a pause has to
  // close the segment; otherwise nothing is editable or journaled before the user stops.
  private func settleOnPause() {
    settling = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(200))
        guard let self, !self.ending else { return }
        guard CapturePolicy.shouldSettle(pending: pending, quiet: changed.duration(to: .now))
        else { continue }
        changed = .now
        do { try await analyzer.finalize(through: nil) } catch {
          if !ending { onError?(error) }
          return
        }
      }
    }
  }
  private func receive(_ text: String, final: Bool) {
    guard !Task.isCancelled else { return }
    if !text.isEmpty { onVoice?() }
    if final { pending = "" } else if text != pending {
      pending = text
      changed = .now
    }
    emit(final ? .final(text, segmentID: segment) : .partial(text, segmentID: segment))
    if final { segment = UUID().uuidString }
  }
  func feed(_ buffer: AVAudioPCMBuffer) throws {
    for chunk in try converter.convert(buffer, at: nil) { stream.continuation.yield(chunk) }
  }
  func finish() async throws {
    ending = true
    settling?.cancel()
    await settling?.value
    do {
      for chunk in try converter.flush() { stream.continuation.yield(chunk) }
      stream.continuation.finish()
      try await analyzer.finalizeAndFinishThroughEndOfInput()
      for reader in readers { try await reader.value }
    } catch {
      await cancel()
      throw error
    }
  }
  func cancel() async {
    ending = true
    settling?.cancel()
    stream.continuation.finish()
    readers.forEach { $0.cancel() }
    await analyzer.cancelAndFinishNow()
  }
}

@MainActor public final class AudioFileSource: InputSource {
  private let url: URL
  private let channel = AsyncStream<InputEvent>.makeStream()
  public var events: AsyncStream<InputEvent> { channel.stream }
  private var stopped = false
  private let realtime: Bool
  private let vocabulary: [String]
  public init(url: URL, realtime: Bool = false, vocabulary: [String] = []) {
    self.vocabulary = vocabulary
    self.url = url
    self.realtime = realtime
  }
  public func start() async {
    defer { channel.continuation.finish() }
    var run: Recognition?
    do {
      let file = try AVAudioFile(forReading: url)
      let session = try await Recognition.open(vocabulary: vocabulary) { [channel] in
        channel.continuation.yield($0)
      }
      run = session
      channel.continuation.yield(.status(.listening))
      while !stopped && file.framePosition < file.length {
        guard let block = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)
        else {
          throw VoiceError("音訊緩衝區配置失敗")
        }
        try file.read(into: block)
        if block.frameLength == 0 { break }
        try session.feed(block)
        if realtime {
          try await Task.sleep(for: .seconds(Double(block.frameLength) / block.format.sampleRate))
        } else {
          await Task.yield()
        }
      }
      try await session.finish()
      channel.continuation.yield(.status(.stopped))
    } catch {
      await run?.cancel()
      channel.continuation.yield(.status(.failed(error.localizedDescription)))
    }
  }
  public func stop() async { stopped = true }
}
