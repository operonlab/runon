// Text waiting to be typed. While one delivery is busy the rest gathers into the next one,
// so a slow target cannot build up a queue; a failed delivery is retried, never skipped.
@MainActor public final class Outbox {
  private let deliver: (String) async throws -> Void
  private let gaveUp: (String, Error) -> Void
  private let patience: Duration
  private var waiting = ""
  private var pump: Task<Void, Never>?
  public var isEmpty: Bool { pump == nil }
  public init(
    patience: Duration = .seconds(5), deliver: @escaping (String) async throws -> Void,
    gaveUp: @escaping (String, Error) -> Void
  ) {
    self.patience = patience
    self.deliver = deliver
    self.gaveUp = gaveUp
  }
  public func add(_ text: String) {
    waiting += text
    guard pump == nil else { return }
    pump = Task {
      var failing: ContinuousClock.Instant?
      while !waiting.isEmpty {
        let batch = waiting
        waiting = ""
        do {
          try await deliver(batch)
          failing = nil
        } catch {
          waiting = batch + waiting
          let since = failing ?? .now
          failing = since
          if since.duration(to: .now) >= patience {
            let lost = waiting
            waiting = ""
            failing = nil
            gaveUp(lost, error)
          } else {
            try? await Task.sleep(for: .milliseconds(100))
          }
        }
      }
      pump = nil
    }
  }
  public func drain() async { await pump?.value }
}
