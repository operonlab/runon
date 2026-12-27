public enum InputStatus: Sendable, Equatable {
  case listening, stalled, recovered, stopped
  case failed(String)
}

public enum InputEvent: Sendable, Equatable {
  case partial(String, segmentID: String)
  case final(String, segmentID: String)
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
  public static func shouldSettle(pending: String, quiet: Duration) -> Bool {
    !pending.isEmpty && quiet >= .milliseconds(1200)
  }
  public static func isResting(voiceGap: Duration) -> Bool { voiceGap >= .seconds(30) }
  public static func shouldStop(voiceGap: Duration) -> Bool { voiceGap >= .seconds(1800) }
}
