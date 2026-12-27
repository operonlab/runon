// Live recognition keeps rewriting its last few words. Text that has stood unchanged for a
// moment is handed out once, append-only, so nothing already typed ever has to be deleted.
public struct StableText {
  private let hold: Duration
  private var text: [Character] = []
  private var since: [ContinuousClock.Instant] = []
  private var given = 0
  public init(hold: Duration = .milliseconds(500)) { self.hold = hold }

  public mutating func update(_ new: String, at now: ContinuousClock.Instant) {
    let next = Array(new)
    let same = zip(text, next).prefix { $0 == $1 }.count
    since = Array(since.prefix(same)) + Array(repeating: now, count: next.count - same)
    text = next
  }
  public mutating func take(at now: ContinuousClock.Instant) -> String {
    var end = given
    while end < text.count, since[end].duration(to: now) >= hold { end += 1 }
    end = max(given, min(end, unsettled()))
    // Punctuation at the end moves as the sentence grows; a word half said may still change.
    while end > given, end == text.count, text[end - 1].isPunctuation { end -= 1 }
    while end > given, end < text.count, Self.latin(text[end - 1]), Self.latin(text[end]) {
      end -= 1
    }
    guard end > given else { return "" }
    defer { given = end }
    return String(text[given..<end])
  }
  // The segment is closed: everything not handed out yet.
  public mutating func finish(_ final: String) -> String {
    let rest = String(Array(final).dropFirst(given))
    text = []
    since = []
    given = 0
    return rest
  }
  // English at the end of a sentence is often replaced when the segment closes (Uber becomes
  // Opus), however long it stood still. Its last three words wait for what comes next.
  private func unsettled() -> Int {
    var start = text.count
    var i = text.count
    for _ in 0..<3 {
      while i > 0, text[i - 1].isWhitespace || text[i - 1].isPunctuation { i -= 1 }
      guard i > 0, Self.latin(text[i - 1]) else { break }
      while i > 0, Self.latin(text[i - 1]) { i -= 1 }
      start = i
    }
    return start
  }
  private static func latin(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }
}
