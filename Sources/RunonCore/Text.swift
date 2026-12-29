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

public struct DictionaryGroup: Equatable, Identifiable, Sendable {
  public enum ModeSummary: Equatable, Sendable {
    case canonicalOnly
    case autoOnly
    case suggestOnly
    case mixed(auto: Int, suggest: Int)
  }

  public let canonical: String
  public let entries: [DictionaryEntry]
  public var id: String { canonical }

  public var isCanonicalOnly: Bool {
    entries.count == 1 && entries[0].variant == canonical
  }

  public var variants: [DictionaryEntry] {
    entries.filter { $0.variant != canonical }
  }

  public var autoVariants: [DictionaryEntry] {
    variants.filter { $0.mode == .auto }
  }

  public var suggestVariants: [DictionaryEntry] {
    variants.filter { $0.mode == .suggest }
  }

  public var modeSummary: ModeSummary {
    if isCanonicalOnly { return .canonicalOnly }
    let autoCount = autoVariants.count
    let suggestCount = suggestVariants.count
    if autoCount > 0 && suggestCount > 0 {
      return .mixed(auto: autoCount, suggest: suggestCount)
    }
    return autoCount > 0 ? .autoOnly : .suggestOnly
  }

  public var isEnabled: Bool {
    entries.contains(where: \.enabled)
  }

  public var totalUseCount: Int {
    entries.reduce(0) { $0 + $1.useCount }
  }

  public var allVariants: [String] {
    entries.map(\.variant)
  }

  public static func group(_ entries: [DictionaryEntry]) -> [DictionaryGroup] {
    var buckets: [String: [DictionaryEntry]] = [:]
    var order: [String] = []
    for entry in entries {
      if buckets[entry.canonical] == nil {
        order.append(entry.canonical)
      }
      buckets[entry.canonical, default: []].append(entry)
    }
    return order.map { DictionaryGroup(canonical: $0, entries: buckets[$0]!) }
  }
}

/// Pure rules for opening and saving the dictionary group editor.
public enum DictionaryEditorRules {
  public enum PrefillAction: Equatable, Sendable {
    case edit(DictionaryGroup)
    case addNew(misheardVariant: String)
    case addEmpty
  }

  public struct SavePlan: Equatable, Sendable {
    public let canonical: String
    public let variants: [(variant: String, mode: DictionaryEntry.Mode)]
    public let replacing: [String]
    public static func == (lhs: SavePlan, rhs: SavePlan) -> Bool {
      lhs.canonical == rhs.canonical
        && lhs.replacing == rhs.replacing
        && lhs.variants.count == rhs.variants.count
        && zip(lhs.variants, rhs.variants).allSatisfy {
          $0.variant == $1.variant && $0.mode == $1.mode
        }
    }
  }

  /// Resolves what happens when "Add to dictionary..." is invoked with a word selected from the draft.
  public static func prefillAction(word: String, groups: [DictionaryGroup]) -> PrefillAction {
    let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .addEmpty }
    if let existing = groups.first(where: {
      $0.canonical == trimmed || $0.entries.contains { $0.variant == trimmed }
    }) {
      return .edit(existing)
    }
    return .addNew(misheardVariant: trimmed)
  }

  /// Builds the `replaceGroup` arguments while keeping an existing self-entry (`variant == canonical`)
  /// across renames and merging into an existing group when adding a duplicate canonical.
  public static func savePlan(
    isNew: Bool,
    canonical: String,
    variants: [(variant: String, mode: DictionaryEntry.Mode)],
    originalCanonical: String?,
    originalVariants: [String],
    existingGroups: [DictionaryGroup]
  ) -> SavePlan {
    let trimmedCanonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleaned = variants
      .map { (variant: $0.variant.trimmingCharacters(in: .whitespacesAndNewlines), mode: $0.mode) }
      .filter { !$0.variant.isEmpty }

    if isNew, let existing = existingGroups.first(where: { $0.canonical == trimmedCanonical }) {
      var merged = existing.entries.map { (variant: $0.variant, mode: $0.mode) }
      var seen = Set(merged.map(\.variant))
      for item in cleaned where seen.insert(item.variant).inserted {
        merged.append(item)
      }
      return SavePlan(
        canonical: trimmedCanonical,
        variants: merged,
        replacing: existing.allVariants
      )
    }

    var finalVariants = cleaned
    if !isNew, let originalCanonical, originalVariants.contains(originalCanonical) {
      if !finalVariants.contains(where: { $0.variant == trimmedCanonical }) {
        finalVariants.insert((variant: trimmedCanonical, mode: .auto), at: 0)
      }
    }
    return SavePlan(
      canonical: trimmedCanonical,
      variants: finalVariants,
      replacing: originalVariants
    )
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
    reload()
    var rows = entries
    if let i = rows.firstIndex(where: { $0.variant == (original ?? entry.variant) }) {
      var new = entry
      new.createdAt = rows[i].createdAt
      new.useCount = rows[i].useCount
      new.source = rows[i].source
      rows[i] = new
    } else if original == nil {
      rows.append(entry)
    } else {
      throw VoiceError(String(localized: "找不到原詞"))
    }
    try save(rows)
  }
  public func setEnabled(_ enabled: Bool, for variant: String) throws {
    reload()
    guard var row = entries.first(where: { $0.variant == variant }) else {
      throw VoiceError(String(localized: "找不到詞條"))
    }
    row.enabled = enabled
    try upsert(row)
  }
  public func setEnabled(_ enabled: Bool, for variants: [String]) throws {
    guard !variants.isEmpty else { return }
    reload()
    let targets = Set(variants)
    var rows = entries
    var changed = false
    for i in rows.indices where targets.contains(rows[i].variant) {
      if rows[i].enabled != enabled {
        rows[i].enabled = enabled
        changed = true
      }
    }
    if changed { try save(rows) }
  }
  /// Replaces `originalVariants` with a new set of `(variant, mode)` pairs for `canonical` in one
  /// atomic save. Reads external changes first so words added outside the app are kept.
  public func replaceGroup(
    canonical: String,
    variants: [(variant: String, mode: DictionaryEntry.Mode)],
    replacing originalVariants: [String] = []
  ) throws {
    func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    let canonical = trim(canonical)
    guard !canonical.isEmpty else {
      throw VoiceError(String(localized: "字典有重複、空白詞條或無效計數"))
    }
    // A word on its own is .auto: as a suggestion it would be offered as a fix for itself.
    let effective: [(variant: String, mode: DictionaryEntry.Mode)] =
      variants.isEmpty
      ? [(variant: canonical, mode: .auto)] : variants.map { (trim($0.variant), $0.mode) }
    var seen = Set<String>()
    for item in effective {
      guard !item.variant.isEmpty else {
        throw VoiceError(String(localized: "字典有重複、空白詞條或無效計數"))
      }
      if !seen.insert(item.variant).inserted {
        throw VoiceError(String(localized: "寫法「\(item.variant)」重複了"))
      }
    }

    reload()
    let replacingSet = Set(originalVariants)
    let existingByVariant = Dictionary(
      entries.filter { replacingSet.contains($0.variant) }.map { ($0.variant, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    let remaining = entries.filter { !replacingSet.contains($0.variant) }
    for item in effective {
      if let conflict = remaining.first(where: { $0.variant == item.variant }) {
        throw VoiceError(String(localized: "寫法「\(item.variant)」已與「\(conflict.canonical)」重複"))
      }
    }
    let updated = effective.map { item -> DictionaryEntry in
      if let old = existingByVariant[item.variant] {
        var entry = DictionaryEntry(item.variant, canonical, mode: item.mode, source: old.source)
        entry.createdAt = old.createdAt
        entry.useCount = old.useCount
        entry.enabled = old.enabled
        return entry
      }
      return DictionaryEntry(item.variant, canonical, mode: item.mode, source: .user)
    }
    try save(remaining + updated)
  }
  /// Removes entries matching `variants` in one atomic save and returns the removed snapshots.
  @discardableResult
  public func remove(variants: [String]) throws -> [DictionaryEntry] {
    guard !variants.isEmpty else { return [] }
    reload()
    let targets = Set(variants)
    let removed = entries.filter { targets.contains($0.variant) }
    guard !removed.isEmpty else { return [] }
    let kept = entries.filter { !targets.contains($0.variant) }
    try save(kept)
    return removed
  }
  /// Adds back previously removed entries in one atomic save without touching current entries.
  public func restore(_ deleted: [DictionaryEntry]) throws {
    guard !deleted.isEmpty else { return }
    try Self.validate(deleted)
    reload()
    for entry in deleted {
      if let conflict = entries.first(where: { $0.variant == entry.variant }) {
        throw VoiceError(String(localized: "寫法「\(entry.variant)」已與「\(conflict.canonical)」重複"))
      }
    }
    try save(entries + deleted)
  }
  public func refresh() {
    reload()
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
