import AVFoundation
import AppKit

@MainActor public final class AppleSpeechSource: InputSource {
  private let channel = AsyncStream<InputEvent>.makeStream()
  public var events: AsyncStream<InputEvent> { channel.stream }
  public var onVoice: (() -> Void)?
  // Whether recent speech still has to become delivered text; decides what audio is kept.
  public var undelivered: () -> Bool = { false }
  // Read each time a recognizer opens, so new words count from the next start.
  public var vocabulary: () -> [String] = { [] }
  private var engine: AVAudioEngine?
  private var input: AsyncStream<AVReadOnlyAudioPCMBuffer>.Continuation?
  private var writer: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  private var config: NSObjectProtocol?
  private var wake: NSObjectProtocol?
  private var run: Recognition?
  private var opening = false
  private var started = false
  private var active = false
  private var stalled = false
  private var ready = false
  private var last = ContinuousClock.now
  private var retry = ContinuousClock.now
  private var attempts = 0
  private let folder = voiceHome.appending(path: "Audio/" + UUID().uuidString)
  public init() {}
  private func status(_ value: InputStatus) { channel.continuation.yield(.status(value)) }

  public func start() async {
    guard !started else { return }
    started = true
    active = true
    let allowed = await AVCaptureDevice.requestAccess(for: .audio)
    guard active else { return }
    guard allowed else {
      await end("未取得麥克風權限")
      return
    }
    let blocks = AsyncStream<AVReadOnlyAudioPCMBuffer>.makeStream()
    input = blocks.continuation
    writer = Task.detached(priority: .userInitiated) { [weak self, folder] in
      let archive = Archive(folder)
      do {
        for await block in blocks.stream {
          let needed = await self?.accept(block) ?? true
          try archive.append(block, needed: needed)
        }
        archive.close()
      } catch {
        let message = "錄音存檔失敗 " + error.localizedDescription
        Task { @MainActor [weak self] in await self?.end(message) }
      }
    }
    wake = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.rebuild() }
    }
    watchdog = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(250))
        guard let self, self.active else { return }
        if (engine != nil || run != nil)
          && CapturePolicy.needsRebuild(bufferGap: last.duration(to: .now))
        {
          rebuild()
        }
        if run == nil && !opening && ContinuousClock.now >= retry { openAnalyzer() }
      }
    }
    // Prepare before enabling capture so the beginning is transcribed.
    openAnalyzer()
  }

  private func openAnalyzer() {
    opening = true
    Task { [self] in
      defer { opening = false }
      do {
        let candidate = try await Recognition.open(
          preferSpeech: attempts > 0, vocabulary: vocabulary()
        ) { [weak self] event in
          self?.channel.continuation.yield(event)
        }
        guard active else {
          await candidate.cancel()
          return
        }
        candidate.onVoice = { [weak self] in self?.onVoice?() }
        candidate.onError = { [weak self, weak candidate] error in
          guard let self, let candidate, run === candidate else { return }
          restartRecognition(error)
        }
        run = candidate
        if engine == nil { rebuild() }
      } catch { restartRecognition(error) }
    }
  }
  private func markStalled() {
    if !stalled {
      stalled = true
      status(.stalled)
    }
  }
  private func restartRecognition(_ error: Error) {
    guard active else { return }
    let old = run
    run = nil
    Task { await old?.cancel() }
    markStalled()
    attempts += 1
    if attempts >= 3 && engine == nil {
      Task { await end(error.localizedDescription) }
    }
    retry = .now.advanced(by: .seconds(min(attempts, 5)))
  }
  private func removeEngine() {
    if let config {
      NotificationCenter.default.removeObserver(config)
      self.config = nil
    }
    engine?.stop()
    engine?.inputNode.removeTap(onBus: 0)
    engine = nil
  }
  private func rebuild() {
    guard active, let input else { return }
    if engine != nil || ready { markStalled() }
    removeEngine()
    last = .now
    let next = AVAudioEngine()
    let node = next.inputNode
    let format = node.outputFormat(forBus: 0)
    do {
      guard format.channelCount > 0 && format.sampleRate > 0 else { throw VoiceError("無可用的麥克風") }
      try node.installAudioTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
        input.yield(buffer)
      }
      engine = next
      config = NotificationCenter.default.addObserver(
        forName: .AVAudioEngineConfigurationChange,
        object: next, queue: nil
      ) { [weak self, weak next] _ in
        Task { @MainActor in
          guard let self, let next, self.engine === next else { return }
          self.rebuild()
        }
      }
      try next.start()
    } catch {
      removeEngine()
      markStalled()
    }
  }
  private func accept(_ block: AVReadOnlyAudioPCMBuffer) -> Bool {
    last = .now
    // No recognizer right now: this audio is the only copy.
    guard let run else { return true }
    do {
      try run.feed(AVAudioPCMBuffer(copying: block))
      if active && (!ready || stalled) {
        status(stalled ? .recovered : .listening)
        ready = true
        stalled = false
        attempts = 0
      }
    } catch { restartRecognition(error) }
    return undelivered()
  }
  public func stop() async {
    if !started {
      started = true
      status(.stopped)
      channel.continuation.finish()
      return
    }
    await end(nil)
  }
  private func end(_ failure: String?) async {
    guard active else { return }
    active = false
    watchdog?.cancel()
    if let wake {
      NSWorkspace.shared.notificationCenter.removeObserver(wake)
      self.wake = nil
    }
    removeEngine()
    input?.finish()
    await writer?.value
    var reason = failure
    do { try await run?.finish() } catch { reason = reason ?? error.localizedDescription }
    run = nil
    // Only now does the last sentence exist as text. A failure keeps the audio for recovery.
    if reason == nil && FileManager.default.fileExists(atPath: folder.path) {
      do { try FileManager.default.removeItem(at: folder) } catch {
        reason = "錄音刪不掉 " + error.localizedDescription
      }
    }
    status(reason.map(InputStatus.failed) ?? .stopped)
    channel.continuation.finish()
  }
}
