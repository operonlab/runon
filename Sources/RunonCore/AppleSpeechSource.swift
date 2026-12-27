import AVFoundation
import AppKit

@MainActor public final class AppleSpeechSource: InputSource {
  private let channel = AsyncStream<InputEvent>.makeStream()
  public var events: AsyncStream<InputEvent> { channel.stream }
  public var onVoice: (() -> Void)?
  // Whether recent speech still has to become delivered text; decides what audio is kept.
  public var undelivered: () -> Bool = { false }
  private var engine: AVAudioEngine?
  private var input: AsyncStream<AVReadOnlyAudioPCMBuffer>.Continuation?
  private var writer: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  private var config: NSObjectProtocol?
  private var wake: NSObjectProtocol?
  private let relay: Relay
  private var started = false
  private var active = false
  private var stalled = false
  private var ready = false
  private var last = ContinuousClock.now
  private let folder = voiceHome.appending(path: "Audio/" + UUID().uuidString)
  public init(_ language: Locale, vocabulary: @escaping () -> [String] = { [] }) {
    relay = Relay(language, vocabulary: vocabulary) { [channel] in channel.continuation.yield($0) }
    relay.onVoice = { [weak self] in self?.onVoice?() }
    relay.onReady = { [weak self] in
      guard let self, active, engine == nil else { return }
      rebuild()
    }
    relay.onTrouble = { [weak self] _ in self?.markStalled() }
    relay.onGivingUp = { [weak self] error in
      Task { await self?.end(error.localizedDescription) }
    }
  }
  // What is said from now on is in this language. Recording goes on.
  public func change(to language: Locale) { relay.change(to: language) }
  public var language: Locale { relay.language }
  private func status(_ value: InputStatus) { channel.continuation.yield(.status(value)) }

  public func start() async {
    guard !started else { return }
    started = true
    active = true
    let allowed = await AVCaptureDevice.requestAccess(for: .audio)
    guard active else { return }
    guard allowed else {
      await end(String(localized: "未取得麥克風權限"))
      return
    }
    let blocks = AsyncStream<AVReadOnlyAudioPCMBuffer>.makeStream()
    input = blocks.continuation
    writer = Task.detached(priority: .userInitiated) { [weak self, folder] in
      let archive = Archive(folder)
      do {
        for await block in blocks.stream {
          let (needed, language) = await self?.accept(block) ?? (true, "")
          try archive.append(block, needed: needed, language: language)
        }
        archive.close()
      } catch {
        let message = String(localized: "錄音存檔失敗") + " " + error.localizedDescription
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
        if engine != nil || relay.isOpen,
          CapturePolicy.needsRebuild(bufferGap: last.duration(to: .now))
        {
          rebuild()
        }
      }
    }
    // Prepare before enabling capture so the beginning is transcribed.
    relay.prepare()
  }

  private func markStalled() {
    if !stalled {
      stalled = true
      status(.stalled)
    }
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
      guard format.channelCount > 0 && format.sampleRate > 0 else { throw VoiceError(String(localized: "無可用的麥克風")) }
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
  private func accept(_ block: AVReadOnlyAudioPCMBuffer) -> (needed: Bool, language: String) {
    last = .now
    relay.feed(AVAudioPCMBuffer(copying: block))
    if active && (!ready || stalled) && !relay.isRecovering {
      status(stalled ? .recovered : .listening)
      ready = true
      stalled = false
    }
    return (relay.isWaiting || undelivered(), Languages.id(relay.language))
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
    do { try await relay.finish() } catch {
      reason = reason ?? error.localizedDescription
      await relay.cancel()
    }
    // Only now does the last sentence exist as text. A failure keeps the audio for recovery.
    if reason == nil && FileManager.default.fileExists(atPath: folder.path) {
      do { try FileManager.default.removeItem(at: folder) } catch {
        reason = String(localized: "錄音刪不掉") + " " + error.localizedDescription
      }
    }
    status(reason.map(InputStatus.failed) ?? .stopped)
    channel.continuation.finish()
  }
}
