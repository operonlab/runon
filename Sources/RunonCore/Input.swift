public enum InputStatus: Sendable, Equatable {
  case listening, recovered, stopped
  case stalled(String)
  case failed(String)
}

public enum InputEvent: Sendable, Equatable {
  case partial(String, segmentID: String)
  case final(String, segmentID: String)
  // Speech goes on after a moment of silence.
  case breath
  case status(InputStatus)
}

// One instance represents one recording, including any internal reconnects.
@MainActor public protocol InputSource: AnyObject {
  var events: AsyncStream<InputEvent> { get }
  func start() async
  func stop() async
}

@MainActor public final class ScriptedSource: InputSource {
  private let channel = AsyncStream<InputEvent>.makeStream()
  public var events: AsyncStream<InputEvent> { channel.stream }
  private let script: [InputEvent]
  public init(_ script: [InputEvent]) { self.script = script }
  public func start() async {
    for event in script { channel.continuation.yield(event) }
    await stop()
  }
  public func stop() async { channel.continuation.finish() }
}

// Audio delivery and speech activity have independent deadlines.
public enum CapturePolicy {
  public static func needsRebuild(bufferGap: Duration) -> Bool { bufferGap >= .seconds(5) }
  // Long dictation keeps its text open, and with it the choice of punctuation, until it is told to
  // close. Closing costs the context, so a pause for thought must not do it; a very long stretch
  // closes at the next breath.
  public static func shouldSettle(pending: Int, silence: Duration, unchanged: Duration) -> Bool {
    pending > 0 && unchanged >= .milliseconds(1200)
      && silence >= (pending > 400 ? .milliseconds(1200) : .seconds(4))
  }
  public static func isResting(voiceGap: Duration) -> Bool { voiceGap >= .seconds(30) }
  public static func shouldStop(voiceGap: Duration) -> Bool { voiceGap >= .seconds(1800) }
}
