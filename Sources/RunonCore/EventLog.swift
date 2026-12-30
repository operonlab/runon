import Foundation

public struct EventLogEntry: Equatable, Sendable {
  public let date: Date
  public let kind: String
  public let detail: String
  public let isLegacy: Bool
  public let rawLine: String

  public init(date: Date, kind: String, detail: String, isLegacy: Bool, rawLine: String) {
    self.date = date
    self.kind = kind
    self.detail = detail
    self.isLegacy = isLegacy
    self.rawLine = rawLine
  }
}

public enum PreviousExit: Equatable, Sendable {
  case clean
  case unclean(lastKind: String, lastTime: Date, crashReports: [String])
}

public struct DiagnosticInfo: Sendable {
  public var version: String
  public var macOS: String
  public var model: String
  public var architecture: String
  public var micPermission: String
  public var accessibilityPermission: String
  public var phonofixStatus: String
  public var primaryLanguage: String
  public var secondLanguage: String
  public var currentLanguage: String
  public var toggleKey: String
  public var flipKey: String
  public var soundFixEnabled: Bool
  public var autoUpdateEnabled: Bool
  public var loginItemStatus: String
  public var dictionaryCount: Int
  public var installKind: String
  public var recentLogLines: [String]

  public init(
    version: String,
    macOS: String,
    model: String,
    architecture: String,
    micPermission: String,
    accessibilityPermission: String,
    phonofixStatus: String,
    primaryLanguage: String,
    secondLanguage: String,
    currentLanguage: String,
    toggleKey: String,
    flipKey: String,
    soundFixEnabled: Bool,
    autoUpdateEnabled: Bool,
    loginItemStatus: String,
    dictionaryCount: Int,
    installKind: String,
    recentLogLines: [String]
  ) {
    self.version = version
    self.macOS = macOS
    self.model = model
    self.architecture = architecture
    self.micPermission = micPermission
    self.accessibilityPermission = accessibilityPermission
    self.phonofixStatus = phonofixStatus
    self.primaryLanguage = primaryLanguage
    self.secondLanguage = secondLanguage
    self.currentLanguage = currentLanguage
    self.toggleKey = toggleKey
    self.flipKey = flipKey
    self.soundFixEnabled = soundFixEnabled
    self.autoUpdateEnabled = autoUpdateEnabled
    self.loginItemStatus = loginItemStatus
    self.dictionaryCount = dictionaryCount
    self.installKind = installKind
    self.recentLogLines = recentLogLines
  }
}

/// Aggregates per-session counters so `typed` and latency summaries are written once on `stop`.
public struct SessionStats: Sendable {
  public private(set) var typedCount = 0
  public private(set) var typedChars = 0
  public private(set) var stalls = 0
  public private(set) var corrections = 0
  public private(set) var latenciesMS: [Int] = []
  private var lastVoice: ContinuousClock.Instant?
  private var tail: Int?

  public init() {}

  // Words come out while the user is still talking, so only a pause shows how long the last ones
  // took: from the last time something was heard to the last delivery before the next word.
  public static let pause = Duration.milliseconds(1500)

  public mutating func recordVoice(at now: ContinuousClock.Instant = .now) {
    if let lastVoice, lastVoice.duration(to: now) >= Self.pause, let tail { latenciesMS.append(tail) }
    tail = nil
    lastVoice = now
  }

  public mutating func recordCorrections(_ count: Int) {
    if count > 0 { corrections += count }
  }

  public mutating func recordStall() {
    stalls += 1
  }

  public mutating func recordDelivered(chars: Int, at now: ContinuousClock.Instant = .now) {
    guard chars > 0 else { return }
    typedCount += 1
    typedChars += chars
    if let d = lastVoice?.duration(to: now).components {
      tail = Int(max(0, d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000))
    }
  }

  public func formatSummary(reason: String, seconds: Int) -> String {
    var parts = [
      "reason=\(EventLog.fieldValue(reason))",
      "sec=\(max(0, seconds))",
      "typed=\(typedCount)",
      "chars=\(typedChars)",
      "stalls=\(stalls)",
      "fixed=\(corrections)",
    ]
    let sorted = (latenciesMS + [tail].compactMap { $0 }).sorted()
    if !sorted.isEmpty {
      let median = sorted[sorted.count / 2]
      let worst = sorted[sorted.count - 1]
      parts.append("lat_med_ms=\(median)")
      parts.append("lat_max_ms=\(worst)")
    }
    return parts.joined(separator: " ")
  }
}

/// Writes a SoundFix event the first time and only counts it after that, until the recording ends.
/// A phonofix that keeps failing goes round timeout, restart and start, so counting only repeats in a
/// row would still fill the log.
public final class EventCoalescer: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [(key: String, detail: String, count: Int)] = []

  public init() {}

  public func ingest(key: String, detail: String) -> [(kind: String, detail: String)] {
    lock.lock()
    defer { lock.unlock() }
    if let i = seen.firstIndex(where: { $0.key == key }) {
      seen[i].count += 1
      return []
    }
    seen.append((key, detail, 1))
    return [("soundfix", detail)]
  }

  public func flush() -> [(kind: String, detail: String)] {
    lock.lock()
    defer { lock.unlock() }
    defer { seen = [] }
    return seen.filter { $0.count > 1 }.map { ("soundfix", "\($0.detail) total=\($0.count)") }
  }
}

public final class EventLog: @unchecked Sendable {
  public static let defaultURL = URL.homeDirectory.appending(path: "Library/Logs/Runon/events.log")
  public static let defaultMaxBytes = 1_048_576
  public static let defaultMaxFiles = 5
  public static let maxNoteLength = 300

  public let url: URL
  public let maxBytes: Int
  public let maxFiles: Int
  public let homePath: String
  private let clock: @Sendable () -> Date
  private let queue = DispatchQueue(label: "com.operonlab.runon.eventlog", qos: .utility)
  private let errorLock = NSLock()
  private var didReportError = false
  private var onWriteError: (@Sendable (Error) -> Void)?
  private var handle: FileHandle?

  public init(
    url: URL = EventLog.defaultURL,
    maxBytes: Int = EventLog.defaultMaxBytes,
    maxFiles: Int = EventLog.defaultMaxFiles,
    homePath: String = URL.homeDirectory.path,
    clock: @escaping @Sendable () -> Date = { Date() },
    onWriteError: (@Sendable (Error) -> Void)? = nil
  ) {
    self.url = url
    self.maxBytes = max(1, maxBytes)
    self.maxFiles = max(1, maxFiles)
    self.homePath = homePath
    self.clock = clock
    self.onWriteError = onWriteError
  }

  public func setOnWriteError(_ handler: (@Sendable (Error) -> Void)?) {
    errorLock.lock()
    onWriteError = handler
    errorLock.unlock()
  }

  public func write(_ kind: String, _ detail: String = "-") {
    let now = clock()
    let line = Self.formatLine(date: now, kind: kind, detail: detail, homePath: homePath)
    queue.async { [weak self] in
      self?.appendLocked(line)
    }
  }

  /// Blocks until all queued writes have reached the file handle.
  public func flush() {
    queue.sync {
      try? handle?.synchronize()
    }
  }

  public static func formatLine(date: Date, kind: String, detail: String, homePath: String = URL.homeDirectory.path) -> String {
    let stamp = formatTimestamp(date)
    let cleanKind = sanitizeToken(kind)
    let cleanDetail = detail.isEmpty ? "-" : sanitizeFreeText(detail, homePath: homePath)
    return "\(stamp)\t\(cleanKind)\t\(cleanDetail)\n"
  }

  public static func formatTimestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXX"
    return formatter.string(from: date)
  }

  public static func fieldValue(_ raw: String, homePath: String = URL.homeDirectory.path) -> String {
    let cleaned = sanitizeFreeText(raw, homePath: homePath)
    return cleaned.replacingOccurrences(of: " ", with: "_")
  }

  public static func noteField(_ raw: String, homePath: String = URL.homeDirectory.path) -> String {
    let cleaned = sanitizeFreeText(raw, homePath: homePath)
    return "note=\(cleaned)"
  }

  /// Removes newlines and tabs, replaces the home directory path with `~`, and caps length.
  public static func sanitizeFreeText(_ text: String, homePath: String = URL.homeDirectory.path) -> String {
    var s = text
    if !homePath.isEmpty && homePath != "/" {
      let trimmed = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
      s = s.replacingOccurrences(of: trimmed, with: "~")
    }
    s = s.replacingOccurrences(of: "\r\n", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\t", with: " ")
      .trimmingCharacters(in: .whitespaces)
    if s.count > maxNoteLength {
      s = String(s.prefix(maxNoteLength))
    }
    return s
  }

  private static func sanitizeToken(_ text: String) -> String {
    text.replacingOccurrences(of: "\r", with: "")
      .replacingOccurrences(of: "\n", with: "")
      .replacingOccurrences(of: "\t", with: " ")
  }

  private func appendLocked(_ line: String) {
    do {
      let fm = FileManager.default
      let dir = url.deletingLastPathComponent()
      try fm.createDirectory(
        at: dir, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      if let attrs = try? fm.attributesOfItem(atPath: dir.path),
        let perms = attrs[.posixPermissions] as? Int, perms != 0o700
      {
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
      }

      if !fm.fileExists(atPath: url.path) {
        closeHandleLocked()
        try Data().write(to: url, options: .withoutOverwriting)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      }

      let currentSize = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
      let incoming = line.utf8.count
      if currentSize >= maxBytes || (currentSize > 0 && currentSize + incoming > maxBytes) {
        try rotateLocked()
      }

      if handle == nil {
        // Logs from before 0.2.1 were readable by everyone on the Mac.
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let opened = try FileHandle(forWritingTo: url)
        try opened.seekToEnd()
        handle = opened
      }
      try handle?.write(contentsOf: Data(line.utf8))
    } catch {
      closeHandleLocked()
      reportErrorOnce(error)
    }
  }

  private func rotateLocked() throws {
    closeHandleLocked()
    let fm = FileManager.default
    if maxFiles <= 1 {
      try? fm.removeItem(at: url)
    } else {
      let oldest = Self.rotatedURL(for: url, index: maxFiles - 1)
      if fm.fileExists(atPath: oldest.path) {
        try? fm.removeItem(at: oldest)
      }
      if maxFiles >= 3 {
        for index in stride(from: maxFiles - 2, through: 1, by: -1) {
          let src = Self.rotatedURL(for: url, index: index)
          let dst = Self.rotatedURL(for: url, index: index + 1)
          if fm.fileExists(atPath: src.path) {
            if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
            try fm.moveItem(at: src, to: dst)
          }
        }
      }
      let first = Self.rotatedURL(for: url, index: 1)
      if fm.fileExists(atPath: url.path) {
        if fm.fileExists(atPath: first.path) { try? fm.removeItem(at: first) }
        try fm.moveItem(at: url, to: first)
      }
    }
    try Data().write(to: url, options: .withoutOverwriting)
    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  private func closeHandleLocked() {
    try? handle?.close()
    handle = nil
  }

  private func reportErrorOnce(_ error: Error) {
    errorLock.lock()
    if didReportError {
      errorLock.unlock()
      return
    }
    didReportError = true
    let handler = onWriteError
    errorLock.unlock()
    handler?(error)
  }

  deinit {
    try? handle?.close()
  }

  public static func rotatedURL(for url: URL, index: Int) -> URL {
    URL(filePath: "\(url.path).\(index)")
  }

  /// Existing log files ordered oldest to newest (`.4`, `.3`, `.2`, `.1`, `events.log`).
  public static func allFiles(for url: URL, maxFiles: Int = defaultMaxFiles) -> [URL] {
    let fm = FileManager.default
    var files: [URL] = []
    if maxFiles >= 2 {
      for index in stride(from: maxFiles - 1, through: 1, by: -1) {
        let candidate = rotatedURL(for: url, index: index)
        if fm.fileExists(atPath: candidate.path) {
          files.append(candidate)
        }
      }
    }
    if fm.fileExists(atPath: url.path) {
      files.append(url)
    }
    return files
  }

  public static func parseLine(_ raw: Substring) -> EventLogEntry? {
    let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
    guard !line.isEmpty else { return nil }
    let columns = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
    guard columns.count == 3 else { return nil }
    let stamp = String(columns[0])
    let kind = String(columns[1])
    let detail = String(columns[2])
    if let epoch = Double(stamp) {
      return EventLogEntry(
        date: Date(timeIntervalSince1970: epoch),
        kind: kind,
        detail: detail,
        isLegacy: true,
        rawLine: String(line)
      )
    }
    if let date = parseISO8601(stamp) {
      return EventLogEntry(
        date: date,
        kind: kind,
        detail: detail,
        isLegacy: false,
        rawLine: String(line)
      )
    }
    return nil
  }

  private static func parseISO8601(_ value: String) -> Date? {
    let frac = ISO8601DateFormatter()
    frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = frac.date(from: value) { return date }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: value)
  }

  public static func readEntries(from url: URL, maxFiles: Int = defaultMaxFiles) -> [EventLogEntry] {
    var entries: [EventLogEntry] = []
    for file in allFiles(for: url, maxFiles: maxFiles) {
      guard let content = try? String(contentsOf: file, encoding: .utf8) else { continue }
      for line in content.split(separator: "\n") {
        if let entry = parseLine(line) {
          entries.append(entry)
        }
      }
    }
    return entries
  }

  public static func recentLines(
    from url: URL, maxFiles: Int = defaultMaxFiles, limit: Int = 200
  ) -> [String] {
    var lines: [String] = []
    for file in allFiles(for: url, maxFiles: maxFiles) {
      guard let content = try? String(contentsOf: file, encoding: .utf8) else { continue }
      for line in content.split(separator: "\n") where !line.isEmpty {
        lines.append(String(line))
      }
    }
    if lines.count > limit {
      return Array(lines.suffix(limit))
    }
    return lines
  }

  public static func previousExit(
    from url: URL,
    maxFiles: Int = defaultMaxFiles,
    diagnosticReportsDir: URL? = URL.homeDirectory.appending(path: "Library/Logs/DiagnosticReports")
  ) -> PreviousExit {
    let files = allFiles(for: url, maxFiles: maxFiles)
    var lastEntry: EventLogEntry?
    for file in files.reversed() {
      guard let content = try? String(contentsOf: file, encoding: .utf8) else { continue }
      for line in content.split(separator: "\n").reversed() {
        if let entry = parseLine(line) {
          lastEntry = entry
          break
        }
      }
      if lastEntry != nil { break }
    }
    guard let last = lastEntry else { return .clean }
    // Legacy lines predate the `quit` marker, so they are not treated as crashes.
    if last.isLegacy || last.kind == "quit" { return .clean }
    var reports: [String] = []
    if let dir = diagnosticReportsDir,
      let urls = try? FileManager.default.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
        options: [.skipsHiddenFiles])
    {
      for item in urls {
        let name = item.lastPathComponent
        guard name.hasPrefix("Runon"), name.hasSuffix(".ips") else { continue }
        let values = try? item.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let fileDate = values?.contentModificationDate ?? values?.creationDate
        if let fileDate, fileDate >= last.date {
          reports.append(name)
        }
      }
      reports.sort()
    }
    return .unclean(lastKind: last.kind, lastTime: last.date, crashReports: reports)
  }

  public static func report(_ file: URL, maxFiles: Int = defaultMaxFiles) throws {
    let entries = readEntries(from: file, maxFiles: maxFiles)
    var start: Date?
    var requested: Date?
    var last = Date(timeIntervalSince1970: 0)
    var switches = 0
    var gaps = 0
    func printSession(_ end: Date, _ reason: String) {
      guard let start else { return }
      let date = start.ISO8601Format()
      let secs = Int(max(0, (requested ?? end).timeIntervalSince(start)))
      print(
        "\(date)  \(secs)s  app switches \(switches)  outages \(gaps)  stopped: \(reason)"
      )
    }
    for entry in entries {
      switch entry.kind {
      case "start":
        printSession(last, "no end recorded (at least this long)")
        requested = nil
        start = entry.date
        switches = 0
        gaps = 0
      case "app": switches += 1
      case "stalled": gaps += 1
      case "stopRequested": requested = entry.date
      case "stop":
        printSession(entry.date, entry.detail)
        start = nil
      default: break
      }
      last = entry.date
    }
    printSession(last, "still running or crashed (at least this long)")
  }

  public static func formatDiagnostics(_ info: DiagnosticInfo, homePath: String = URL.homeDirectory.path) -> String {
    var lines: [String] = [
      "Runon Diagnostics",
      "version: \(sanitizeFreeText(info.version, homePath: homePath))",
      "macOS: \(sanitizeFreeText(info.macOS, homePath: homePath))",
      "hardware: \(sanitizeFreeText(info.model, homePath: homePath)) (\(sanitizeFreeText(info.architecture, homePath: homePath)))",
      "install: \(sanitizeFreeText(info.installKind, homePath: homePath))",
      "permissions: microphone=\(info.micPermission) accessibility=\(info.accessibilityPermission)",
      "phonofix: \(sanitizeFreeText(info.phonofixStatus, homePath: homePath))",
      "settings: primary=\(info.primaryLanguage) second=\(info.secondLanguage) current=\(info.currentLanguage) toggle=\(info.toggleKey) flip=\(info.flipKey) soundFix=\(info.soundFixEnabled ? "on" : "off") autoUpdate=\(info.autoUpdateEnabled ? "on" : "off") loginItem=\(info.loginItemStatus) dictionaryCount=\(info.dictionaryCount)",
      "--- recent events (\(info.recentLogLines.count)) ---",
    ]
    for line in info.recentLogLines {
      lines.append(sanitizeFreeText(line, homePath: homePath))
    }
    return lines.joined(separator: "\n") + "\n"
  }
}
