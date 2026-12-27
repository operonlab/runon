// Live recognition keeps rewriting its last few words. Text that has stood unchanged for a
// moment is handed out once, append-only, so nothing already typed ever has to be deleted.
public struct StableText {
  private let hold: Duration
  private var text: [Character] = []
  private var since: [ContinuousClock.Instant] = []
  private var given = 0
  private var typed: [Character] = []
  private var last: Character?
  // How many letters came before the latest pause, and when the last of them did. Letters, not
  // characters: commas come and go in front of it.
  private var pause: Int?
  private var breathed = false
  private var behind = false
  private var spoke: ContinuousClock.Instant?
  public init(hold: Duration = .milliseconds(500)) { self.hold = hold }

  public mutating func update(_ new: String, at now: ContinuousClock.Instant) {
    let next = Self.trimmed(new)
    let same = zip(text, next).prefix { $0 == $1 }.count
    let letters = next.count { $0.isLetter || $0.isNumber }
    let before = text.count { $0.isLetter || $0.isNumber }
    if letters > before {
      if let spoke, before > 0, breathed, spoke.duration(to: now) >= Self.breath {
        pause = before
        breathed = false
      }
      spoke = now
    }
    since = Array(since.prefix(same)) + Array(repeating: now, count: next.count - same)
    text = next
    // Also while less has come back than was already typed: after a failure it all comes again.
    if same < given || behind {
      given = Self.resume(typed, in: next)
      behind = !next[given...].contains { $0.isLetter || $0.isNumber }
    }
  }
  // The speaker was quiet for a moment. Late words alone do not prove it: the recognizer lags at
  // times.
  public mutating func breathe() { breathed = true }
  public mutating func take(at now: ContinuousClock.Instant) -> String {
    var end = given
    while end < text.count, since[end].duration(to: now) >= patience(end) { end += 1 }
    end = max(given, min(end, unsettled()))
    // Punctuation at the end moves as the sentence grows; a word half said may still change.
    while end > given, end == text.count, text[end - 1].isPunctuation { end -= 1 }
    while end > given, end < text.count, text[end - 1].isSpaced, text[end].isSpaced {
      end -= 1
    }
    // The words after a pause make a piece of their own, so that the break can go in front.
    let resumed = resumption()
    if let resumed, given < resumed, end > resumed { end = resumed }
    guard end > given else { return "" }
    defer { given = end }
    let opening = typed.isEmpty
    typed += text[given..<end]
    return joined(text[given..<end], opening: opening, resumed: given == resumed)
  }
  // The recognizer broke off and will not finish this segment: hand out what there is.
  public mutating func abandon() -> String { finish(String(text)) }
  // The segment is closed: everything not handed out yet.
  public mutating func finish(_ final: String) -> String {
    let whole = Self.trimmed(final)
    let done = whole.starts(with: typed) ? typed.count : Self.resume(typed, in: whole)
    text = whole
    let rest = joined(
      whole.dropFirst(done), opening: typed.isEmpty, resumed: done == resumption())
    typed = []
    behind = false
    pause = nil
    spoke = nil
    text = []
    since = []
    given = 0
    return rest
  }
  static let breath = Duration.milliseconds(1100)
  // Segments come with or without a space in front; one goes in where the words need it. So does
  // one where the speaker paused and the recognizer left no punctuation, or the text runs on
  // without a break. Japanese is not written that way.
  private mutating func joined(
    _ piece: ArraySlice<Character>, opening: Bool, resumed: Bool
  ) -> String {
    guard let first = piece.first else { return "" }
    defer { last = piece.last }
    guard opening || resumed, let last, !last.isWhitespace, first.isLetter || first.isNumber
    else { return String(piece) }
    let word = last.isLetter || last.isNumber
    let needed =
      first.isSpaced && last.isSpaced ? opening
      : word ? !first.isKana && !last.isKana : first.isSpaced && ".,!?;:…)\"".contains(last)
    return needed ? " " + String(piece) : String(piece)
  }
  // Where the first letter after the pause stands now.
  private func resumption() -> Int? {
    guard var left = pause else { return nil }
    for (i, c) in text.enumerated() where c.isLetter || c.isNumber {
      if left == 0 { return i }
      left -= 1
    }
    return nil
  }
  // Where to go on in a text whose beginning was rewritten after it had been typed: behind the
  // part that matches what was typed best. Counting characters instead would swallow or repeat
  // some whenever the rewrite changed the length.
  static func resume(_ typed: [Character], in text: [Character]) -> Int {
    var costs = Array(0...text.count)
    for (i, a) in typed.enumerated() {
      var diagonal = costs[0]
      costs[0] = i + 1
      for (j, b) in text.enumerated() {
        // A comma never stands for a letter, nor one kana for another: kana turn into kanji.
        let alike = (a.isLetter || a.isNumber) == (b.isLetter || b.isNumber)
        let swap = a == b ? 0 : alike && !(a.isKana && b.isKana) ? 1 : 2
        let best = min(diagonal + swap, costs[j] + 1, costs[j + 1] + 1)
        diagonal = costs[j + 1]
        costs[j + 1] = best
      }
    }
    var end = 0
    for k in costs.indices where costs[k] <= costs[end] { end = k }
    return end
  }
  private static func trimmed(_ text: String) -> [Character] {
    Array(text.drop(while: \.isWhitespace))
  }
  // Chinese and Japanese guesses often stutter (現在在 for 現在) and take it back a moment later.
  private func patience(_ i: Int) -> Duration {
    guard i > 0, text[i] == text[i - 1], text[i].isLetter, !text[i].isSpaced else { return hold }
    return hold * 5 / 2
  }
  // English at the end of a sentence is often replaced when the segment closes (Uber becomes
  // Opus), however long it stood still. Its last three words wait for what comes next.
  private func unsettled() -> Int {
    var start = text.count
    var i = text.count
    for _ in 0..<3 {
      while i > 0, text[i - 1].isWhitespace || text[i - 1].isPunctuation { i -= 1 }
      guard i > 0, text[i - 1].isSpaced else { break }
      while i > 0, text[i - 1].isSpaced { i -= 1 }
      start = i
    }
    return start
  }
}
