import Foundation

public struct VoiceError: LocalizedError {
  public let errorDescription: String?
  public init(_ message: String) { errorDescription = message }
}

public let voiceHome = URL.applicationSupportDirectory.appending(path: "Runon")

func ensureParent(_ url: URL) throws {
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(),
    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}

public struct DictionaryEntry: Codable, Equatable, Sendable {
  public enum Mode: String, Codable, Sendable { case auto, suggest }
  public enum Source: String, Codable, Sendable { case user, llm, spoken }
  public var variant: String
  public var canonical: String
  public var mode: Mode
  public var source: Source
  public var useCount = 0
  public var createdAt = Date()
  public var enabled = true
  public init(_ variant: String, _ canonical: String, mode: Mode, source: Source = .user) {
    self.variant = variant
    self.canonical = canonical
    self.mode = mode
    self.source = source
  }
}

@MainActor public final class UserDictionary {
  private let url: URL
  private var snapshot: Data?
  public private(set) var entries: [DictionaryEntry]
  public init(url: URL = voiceHome.appending(path: "dictionary.json")) throws {
    self.url = url
    snapshot = try Self.read(url)
    entries = try snapshot.map { try JSONDecoder().decode([DictionaryEntry].self, from: $0) } ?? []
    try Self.validate(entries)
  }
  private static func read(_ url: URL) throws -> Data? {
    do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
  }
  private static func validate(_ rows: [DictionaryEntry]) throws {
    guard Set(rows.map(\.variant)).count == rows.count,
      rows.allSatisfy({ !$0.variant.isEmpty && !$0.canonical.isEmpty && $0.useCount >= 0 })
    else {
      throw VoiceError(String(localized: "字典有重複、空白詞條或無效計數"))
    }
  }
  private func save(_ rows: [DictionaryEntry]) throws {
    try Self.validate(rows)
    guard try Self.read(url) == snapshot else { throw VoiceError(String(localized: "字典已被外部修改，請重新載入")) }
    let bytes = try JSONEncoder().encode(rows)
    try ensureParent(url)
    try bytes.write(to: url, options: .atomic)
    snapshot = bytes
    entries = rows
  }
  public func upsert(_ entry: DictionaryEntry, replacing original: String? = nil) throws {
    var rows = entries
    if let i = rows.firstIndex(where: { $0.variant == (original ?? entry.variant) }) {
      var new = entry
      new.createdAt = rows[i].createdAt
      new.useCount = rows[i].useCount
      rows[i] = new
    } else if original == nil {
      rows.append(entry)
    } else {
      throw VoiceError(String(localized: "找不到原詞"))
    }
    try save(rows)
  }
  public func setEnabled(_ enabled: Bool, for variant: String) throws {
    guard var row = entries.first(where: { $0.variant == variant }) else {
      throw VoiceError(String(localized: "找不到詞條"))
    }
    row.enabled = enabled
    try upsert(row)
  }
  // Someone else (an agent, an editor) may add words while the app runs. A file that does not
  // parse is ignored until it does; the words already loaded keep working.
  private func reload() {
    guard let data = try? Self.read(url), data != snapshot,
      let rows = try? JSONDecoder().decode([DictionaryEntry].self, from: data),
      (try? Self.validate(rows)) != nil
    else { return }
    snapshot = data
    entries = rows
  }
  // Words the recognizer should expect. A word that only needs to be heard right is an entry
  // whose variant is itself.
  public var vocabulary: [String] {
    reload()
    return Array(Set(entries.filter(\.enabled).map(\.canonical))).sorted()
  }
  // Words of spaced scripts match in any case, but only as whole words.
  private static func match(_ variant: String, _ rest: Substring, after last: Character?) -> Bool {
    let head = rest.prefix(variant.count)
    guard head.count == variant.count, head.lowercased() == variant.lowercased() else { return false }
    // Korean puts its particles right after the word, so there a word may be followed by a letter.
    func latin(_ c: Character?) -> Bool { c.map { $0.isSpaced && !$0.isHangul } ?? false }
    if latin(variant.first) && latin(last) { return false }
    return !(latin(variant.last) && latin(rest.dropFirst(variant.count).first))
  }
  fileprivate func apply(_ text: String, counting: Bool = true) throws -> (
    String, [DictionaryEntry]
  ) {
    reload()
    var rows = entries
    let active = rows.indices.filter { rows[$0].enabled }
    let suggestions = active.map { rows[$0] }.filter {
      $0.mode == .suggest && text.contains($0.variant)
    }
    let auto = active.filter { rows[$0].mode == .auto }.sorted {
      rows[$0].variant.count > rows[$1].variant.count
    }
    var rest = text[...]
    var output = ""
    var last: Character?
    while !rest.isEmpty {
      if let i = auto.first(where: { Self.match(rows[$0].variant, rest, after: last) }) {
        output += rows[i].canonical
        last = rows[i].variant.last
        rest.removeFirst(rows[i].variant.count)
        guard rows[i].useCount < Int.max else { throw VoiceError(String(localized: "字典計數溢位")) }
        rows[i].useCount += 1
      } else {
        let next = rest.removeFirst()
        output.append(next)
        last = next
      }
    }
    if counting && rows != entries { try save(rows) }
    return (output, suggestions)
  }
}

@MainActor public struct TextPipeline {
  private let dictionary: UserDictionary
  private let soundFix: SoundFix?
  private let ignoreStore: SoundFixIgnoreStore?
  public init(
    _ dictionary: UserDictionary,
    soundFix: SoundFix? = nil,
    ignoreStore: SoundFixIgnoreStore? = nil
  ) {
    self.dictionary = dictionary
    self.soundFix = soundFix
    self.ignoreStore = ignoreStore
  }
  private func refine(_ text: String) -> (text: String, changes: [SoundFixChange]) {
    guard let soundFix else { return (text, []) }
    soundFix.updateConfiguration(
      entries: dictionary.entries, ignored: ignoreStore?.load() ?? [])
    return soundFix.correct(text)
  }
  public func process(_ text: String) throws -> (
    text: String, suggestions: [DictionaryEntry], changes: [SoundFixChange]
  ) {
    let (literal, suggestions) = try dictionary.apply(text)
    let (fixed, changes) = refine(literal)
    return (fixed, suggestions, changes)
  }
  public func processWithInput(_ text: String) throws -> (
    input: String, text: String, suggestions: [DictionaryEntry], changes: [SoundFixChange]
  ) {
    let (literal, suggestions) = try dictionary.apply(text)
    let (fixed, changes) = refine(literal)
    return (literal, fixed, suggestions, changes)
  }
  // Same text as process(), without counting a use on every live update.
  public func preview(_ text: String) throws -> String {
    let literal = try dictionary.apply(text, counting: false).0
    return refine(literal).text
  }
}

@MainActor public final class Transcript {
  public struct Segment: Codable, Equatable {
    public let id, raw, processed: String
  }
  public private(set) var segments: [Segment] = []
  public private(set) var partials: [String: String] = [:]
  public private(set) var suggestions: [DictionaryEntry] = []
  public private(set) var lastChanges: [SoundFixChange] = []
  public private(set) var lastSoundFixInput = ""
  public private(set) var draft = ""
  private struct Edit: Codable {
    let through: String?
    let text: String
  }
  private let edits: URL
  public func edit(_ text: String) throws {
    let snapshot = Edit(through: segments.last?.id, text: text)
    try JSONEncoder().encode(snapshot).write(to: edits, options: .atomic)
    draft = text
  }
  private let file: FileHandle
  private let pipeline: TextPipeline
  public init(_ pipeline: TextPipeline, url: URL = voiceHome.appending(path: "journal.jsonl"))
    throws
  {
    self.pipeline = pipeline
    try ensureParent(url)
    if !FileManager.default.fileExists(atPath: url.path) {
      try Data().write(to: url, options: .withoutOverwriting)
    }
    let data = try Data(contentsOf: url)
    let end = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
    segments = try data.prefix(end).split(separator: 10).map {
      try JSONDecoder().decode(Segment.self, from: $0)
    }
    edits = url.appendingPathExtension("draft")
    if FileManager.default.fileExists(atPath: edits.path) {
      let saved = try JSONDecoder().decode(Edit.self, from: Data(contentsOf: edits))
      var offset = 0
      if let id = saved.through {
        guard let i = segments.lastIndex(where: { $0.id == id }) else {
          throw VoiceError(String(localized: "草稿與 journal 不一致"))
        }
        offset = i + 1
      }
      draft = saved.text + segments.dropFirst(offset).map(\.processed).joined()
    } else {
      draft = segments.map(\.processed).joined()
    }
    file = try FileHandle(forWritingTo: url)
    if end < data.count {
      try data.suffix(from: end).write(
        to: url.appendingPathExtension(UUID().uuidString + ".partial"))
      try file.truncate(atOffset: UInt64(end))
    }
    try file.seekToEnd()
  }
  public func preview(_ text: String) throws -> String { try pipeline.preview(text) }
  @discardableResult public func consume(_ event: InputEvent) throws -> Segment? {
    switch event {
    case .partial(let text, let id): partials[id] = text
    case .final(let text, let id):
      let result = try pipeline.processWithInput(text)
      let segment = Segment(id: id, raw: text, processed: result.text)
      try file.write(contentsOf: JSONEncoder().encode(segment) + Data([10]))
      try file.synchronize()
      segments.append(segment)
      draft += segment.processed
      suggestions = result.suggestions
      lastChanges = result.changes
      lastSoundFixInput = result.input
      partials[id] = nil
      return segment
    case .status(.stopped), .status(.failed): partials.removeAll()
    default: break
    }
    return nil
  }
}
