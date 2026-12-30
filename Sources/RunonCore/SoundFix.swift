import Darwin
import Foundation

public struct SoundFixChange: Codable, Equatable, Sendable {
  public let start: Int
  public let end: Int
  public let original: String
  public let replacement: String
  public let score: Double?
  public init(start: Int, end: Int, original: String, replacement: String, score: Double? = nil) {
    self.start = start
    self.end = end
    self.original = original
    self.replacement = replacement
    self.score = score
  }
}

public enum SoundFixStatus: Equatable, Sendable {
  case available(path: String, version: String)
  case missing
  case outdated(path: String, version: String)

  public var path: String? {
    if case .available(let path, _) = self { return path }
    return nil
  }
}

public enum SoundFixEvent: Equatable, Sendable {
  case started(version: String)
  case warmupFailed(reason: String)
  case timeout(ms: Int)
  case workerDied
  case restarted
  case disabled
  case missing
  case outdated(version: String)
}

public struct SoundFixIgnoreStore: Sendable {
  public let url: URL
  public init(url: URL = voiceHome.appending(path: "phonofix-ignore.json")) {
    self.url = url
  }
  public func load() -> [String] {
    guard let data = try? Data(contentsOf: url),
      let words = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return Array(
      Set(words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    ).sorted()
  }
  public func add(_ word: String) throws {
    let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    var set = Set(load())
    set.insert(trimmed)
    let data = try JSONEncoder().encode(set.sorted())
    try ensureParent(url)
    try data.write(to: url, options: .atomic)
  }
  public func remove(_ word: String) throws {
    let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    var set = Set(load())
    guard set.remove(trimmed) != nil else { return }
    let data = try JSONEncoder().encode(set.sorted())
    try ensureParent(url)
    try data.write(to: url, options: .atomic)
  }
}

public final class SoundFix: @unchecked Sendable {
  public static let minimumVersion = "0.2.1"
  public static let maxConsecutiveFailures = 3

  public static var defaultCandidates: [String] {
    [
      "/opt/homebrew/bin/phonofix",
      "/usr/local/bin/phonofix",
      FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/phonofix").path,
    ]
  }

  private struct Config: Equatable {
    let terms: [String]
    let protect: [String]
  }

  private struct WireResponse: Decodable {
    let text: String
    let changes: [SoundFixChange]?
  }

  private final class Worker: @unchecked Sendable {
    let process: Process
    let stdinFD: Int32
    let stdoutFD: Int32
    let tempDir: URL
    let config: Config
    let pid: Int32

    private let stateLock = NSLock()
    private let ioLock = NSLock()
    private var buffer = Data()
    private var closed = false
    private var fdsClosed = false

    init(executable: String, config: Config) throws {
      self.config = config
      let dir = FileManager.default.temporaryDirectory
        .appending(path: "runon-phonofix-\(UUID().uuidString)")
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let termsURL = dir.appending(path: "terms.json")
      let termsObject = Dictionary(uniqueKeysWithValues: config.terms.map { ($0, [String: String]()) })
      let termsData = try JSONEncoder().encode(termsObject)
      try termsData.write(to: termsURL, options: .atomic)
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: termsURL.path)

      let proc = Process()
      proc.executableURL = URL(filePath: executable)
      var args = ["correct", "--terms", termsURL.path, "--stream", "--json", "--word-guard", "--jobs", "1"]
      for word in config.protect {
        args += ["--protect", word]
      }
      proc.arguments = args

      let stdinPipe = Pipe()
      let stdoutPipe = Pipe()
      proc.standardInput = stdinPipe
      proc.standardOutput = stdoutPipe
      proc.standardError = FileHandle.nullDevice

      do {
        try proc.run()
      } catch {
        try? FileManager.default.removeItem(at: dir)
        throw error
      }

      self.process = proc
      self.pid = proc.processIdentifier
      self.tempDir = dir
      self.stdinFD = dup(stdinPipe.fileHandleForWriting.fileDescriptor)
      self.stdoutFD = dup(stdoutPipe.fileHandleForReading.fileDescriptor)
      try? stdinPipe.fileHandleForWriting.close()
      try? stdoutPipe.fileHandleForReading.close()
      try? stdinPipe.fileHandleForReading.close()
      try? stdoutPipe.fileHandleForWriting.close()

      // Prevent SIGPIPE from killing the host app if phonofix exits while writing.
      _ = fcntl(self.stdinFD, F_SETNOSIGPIPE, 1)
      let outFlags = fcntl(self.stdoutFD, F_GETFL, 0)
      if outFlags >= 0 { _ = fcntl(self.stdoutFD, F_SETFL, outFlags | O_NONBLOCK) }
      let inFlags = fcntl(self.stdinFD, F_GETFL, 0)
      if inFlags >= 0 { _ = fcntl(self.stdinFD, F_SETFL, inFlags | O_NONBLOCK) }
    }

    private func isClosed() -> Bool {
      stateLock.lock()
      defer { stateLock.unlock() }
      return closed
    }

    func exchange(_ line: String, deadline: ContinuousClock.Instant) -> WireResponse? {
      let rem = Self.remainingSeconds(until: deadline)
      guard rem > 0 else { return nil }
      guard ioLock.lock(before: Date(timeIntervalSinceNow: rem)) else { return nil }
      defer { ioLock.unlock() }

      guard !isClosed() else { return nil }
      var payload = Data(line.utf8)
      payload.append(0x0A)

      guard writeAll(payload, deadline: deadline) else { return nil }
      guard let responseLine = readLine(deadline: deadline) else { return nil }
      return try? JSONDecoder().decode(WireResponse.self, from: responseLine)
    }

    private static func remainingSeconds(until deadline: ContinuousClock.Instant) -> TimeInterval {
      let components = ContinuousClock.now.duration(to: deadline).components
      let secs = Double(components.seconds) + Double(components.attoseconds) / 1e18
      return max(0, secs)
    }

    private static func remainingMS(until deadline: ContinuousClock.Instant) -> Int32 {
      let secs = remainingSeconds(until: deadline)
      guard secs > 0 else { return 0 }
      return Int32(max(1, min(secs * 1000.0, Double(Int32.max))))
    }

    private func writeAll(_ data: Data, deadline: ContinuousClock.Instant) -> Bool {
      data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return true }
        var offset = 0
        while offset < raw.count {
          if isClosed() { return false }
          let wait = Self.remainingMS(until: deadline)
          if wait == 0 { return false }
          var pfd = pollfd(fd: stdinFD, events: Int16(POLLOUT), revents: 0)
          let ready = Darwin.poll(&pfd, 1, wait)
          if ready <= 0 {
            if ready < 0 && errno == EINTR { continue }
            return false
          }
          if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 { return false }
          let written = Darwin.write(stdinFD, base.advanced(by: offset), raw.count - offset)
          if written > 0 {
            offset += written
          } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
            continue
          } else {
            return false
          }
        }
        return true
      }
    }

    private func readLine(deadline: ContinuousClock.Instant) -> Data? {
      var chunk = [UInt8](repeating: 0, count: 4096)
      while true {
        if let newline = buffer.firstIndex(of: 0x0A) {
          let line = buffer.prefix(upTo: newline)
          buffer.removeSubrange(...newline)
          return Data(line)
        }
        if isClosed() { return nil }
        let wait = Self.remainingMS(until: deadline)
        if wait == 0 { return nil }
        var pfd = pollfd(fd: stdoutFD, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&pfd, 1, wait)
        if ready <= 0 {
          if ready < 0 && errno == EINTR { continue }
          return nil
        }
        let count = Darwin.read(stdoutFD, &chunk, chunk.count)
        if count > 0 {
          buffer.append(contentsOf: chunk.prefix(count))
        } else if count == 0 {
          return nil
        } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
          continue
        } else {
          return nil
        }
      }
    }

    // Terminate the child first so any in-flight poll/read/write wakes up with EOF/signal;
    // only close file descriptors after ioLock is acquired so fd numbers cannot be reused mid-call.
    func shutdown() {
      stateLock.lock()
      if closed {
        stateLock.unlock()
        return
      }
      closed = true
      stateLock.unlock()

      if process.isRunning {
        kill(pid, SIGTERM)
        let termLimit = ContinuousClock.now.advanced(by: .milliseconds(100))
        while process.isRunning && ContinuousClock.now < termLimit {
          Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
          kill(pid, SIGKILL)
          let killLimit = ContinuousClock.now.advanced(by: .milliseconds(200))
          while process.isRunning && ContinuousClock.now < killLimit {
            Thread.sleep(forTimeInterval: 0.01)
          }
        }
      }

      ioLock.lock()
      stateLock.lock()
      let shouldClose = !fdsClosed
      fdsClosed = true
      stateLock.unlock()
      if shouldClose {
        Darwin.close(stdinFD)
        Darwin.close(stdoutFD)
      }
      ioLock.unlock()

      try? FileManager.default.removeItem(at: tempDir)
    }

    deinit {
      shutdown()
    }
  }

  private let stateLock = NSLock()
  private let lifecycleQueue = DispatchQueue(
    label: "com.operonlab.runon.soundfix.lifecycle", qos: .userInitiated)
  private let candidates: [String]
  private let timeout: Duration
  private let initialTimeout: Duration
  private let checkTimeout: Duration

  private var generation: UInt64 = 0
  private var enabled = false
  private var active = false
  private var executablePath: String?
  private var currentConfig: Config?
  private var worker: Worker?
  private var warming = false
  private var warmedUp = false
  private var consecutiveFailures = 0
  private var disabledForSession = false
  private var lastInput: String?
  private var lastOutput: (text: String, changes: [SoundFixChange])?
  private var onDisabled: (@Sendable () -> Void)?
  private var onEvent: (@Sendable (SoundFixEvent) -> Void)?
  private var executableVersion: String?

  public init(
    candidates: [String] = SoundFix.defaultCandidates,
    timeout: Duration = .milliseconds(50),
    initialTimeout: Duration = .seconds(1),
    checkTimeout: Duration = .seconds(2)
  ) {
    self.candidates = candidates
    self.timeout = timeout
    self.initialTimeout = initialTimeout
    self.checkTimeout = checkTimeout
  }

  public func setOnDisabled(_ handler: (@Sendable () -> Void)?) {
    stateLock.lock()
    defer { stateLock.unlock() }
    self.onDisabled = handler
  }

  public func setOnEvent(_ handler: (@Sendable (SoundFixEvent) -> Void)?) {
    stateLock.lock()
    defer { stateLock.unlock() }
    self.onEvent = handler
  }

  private func emit(_ event: SoundFixEvent) {
    stateLock.lock()
    let handler = onEvent
    stateLock.unlock()
    handler?(event)
  }

  public func checkStatus() -> SoundFixStatus {
    Self.check(candidates: candidates, timeout: checkTimeout)
  }

  public func checkStatusAsync() async -> SoundFixStatus {
    let list = candidates
    let limit = checkTimeout
    return await Task.detached(priority: .utility) {
      Self.check(candidates: list, timeout: limit)
    }.value
  }

  public static func check(
    candidates: [String] = defaultCandidates,
    timeout: Duration = .seconds(2)
  ) -> SoundFixStatus {
    var firstOutdated: (path: String, version: String)?
    for path in candidates {
      guard FileManager.default.isExecutableFile(atPath: path) else { continue }
      guard let version = readVersion(at: path, timeout: timeout) else {
        if firstOutdated == nil { firstOutdated = (path, "0.0.0") }
        continue
      }
      if isVersion(version, atLeast: minimumVersion) {
        return .available(path: path, version: version)
      }
      if firstOutdated == nil {
        firstOutdated = (path, version)
      }
    }
    if let firstOutdated {
      return .outdated(path: firstOutdated.path, version: firstOutdated.version)
    }
    return .missing
  }

  private static func readVersion(at path: String, timeout: Duration) -> String? {
    let proc = Process()
    proc.executableURL = URL(filePath: path)
    proc.arguments = ["--version"]
    let outPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = FileHandle.nullDevice
    proc.standardInput = FileHandle.nullDevice
    do {
      try proc.run()
    } catch {
      return nil
    }
    let fd = outPipe.fileHandleForReading.fileDescriptor
    let flags = fcntl(fd, F_GETFL, 0)
    if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

    let deadline = ContinuousClock.now.advanced(by: timeout)
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 256)
    while true {
      let rem = ContinuousClock.now.duration(to: deadline)
      let ms = Double(rem.components.seconds) * 1000.0 + Double(rem.components.attoseconds) / 1e15
      if ms <= 0 {
        kill(proc.processIdentifier, SIGKILL)
        proc.waitUntilExit()
        return nil
      }
      var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let ready = Darwin.poll(&pfd, 1, Int32(max(1, min(ms, 2000))))
      if ready < 0 {
        if errno == EINTR { continue }
        break
      }
      if ready == 0 {
        kill(proc.processIdentifier, SIGKILL)
        proc.waitUntilExit()
        return nil
      }
      let n = Darwin.read(fd, &chunk, chunk.count)
      if n > 0 {
        data.append(contentsOf: chunk.prefix(n))
        if data.count > 4096 { break }
      } else if n == 0 {
        break
      } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
        continue
      } else {
        break
      }
    }
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else { return nil }
    return parseVersion(String(decoding: data, as: UTF8.self))
  }

  public static func parseVersion(_ text: String) -> String? {
    guard let match = text.firstMatch(of: /(\d+)\.(\d+)(?:\.(\d+))?/) else { return nil }
    let patch = match.3.map(String.init) ?? "0"
    return "\(match.1).\(match.2).\(patch)"
  }

  public static func isVersion(_ version: String, atLeast minimum: String) -> Bool {
    func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0) ?? 0 } }
    let lhs = parts(version)
    let rhs = parts(minimum)
    for i in 0..<max(lhs.count, rhs.count) {
      let a = i < lhs.count ? lhs[i] : 0
      let b = i < rhs.count ? rhs[i] : 0
      if a != b { return a > b }
    }
    return true
  }

  // Only clean canonical terms belong in --terms; mixed-script entries (e.g. "哪一些 tool")
  // cause phonetic matching to misfire on unrelated words.
  public static func terms(from entries: [DictionaryEntry]) -> [String] {
    let clean = entries.filter { entry in
      guard entry.enabled, !entry.canonical.isEmpty else { return false }
      return !isMixedScript(entry.canonical)
    }.map(\.canonical)
    return Array(Set(clean)).sorted()
  }

  public static func protect(entries: [DictionaryEntry], ignored: [String]) -> [String] {
    let suggested = entries.filter { $0.enabled && $0.mode == .suggest && !$0.variant.isEmpty }
      .map(\.variant)
    let extra = ignored.filter { !$0.isEmpty }
    return Array(Set(suggested + extra)).sorted()
  }

  // Map UTF-8 byte offsets from phonofix's input to UTF-16 NSRanges within deliveredTail.
  // Returns an empty array whenever offsets do not verify cleanly instead of guessing.
  public static func highlightRanges(
    input: String,
    processed: String,
    deliveredTail: String,
    changes: [SoundFixChange]
  ) -> [NSRange] {
    guard !deliveredTail.isEmpty, !changes.isEmpty else { return [] }
    let inputBytes = Array(input.utf8)
    let processedBytes = Array(processed.utf8)
    let tailBytes = Array(deliveredTail.utf8)
    guard processedBytes.count >= tailBytes.count,
      processedBytes.suffix(tailBytes.count).elementsEqual(tailBytes)
    else { return [] }

    let tailStart = processedBytes.count - tailBytes.count
    let sorted = changes.sorted { $0.start < $1.start }
    var delta = 0
    var previousEnd = 0
    var ranges: [NSRange] = []

    for change in sorted {
      guard change.start >= previousEnd,
        change.start <= change.end,
        change.end <= inputBytes.count
      else { return [] }
      let originalBytes = Array(change.original.utf8)
      let replacementBytes = Array(change.replacement.utf8)
      guard inputBytes[change.start..<change.end].elementsEqual(originalBytes) else { return [] }

      let newStart = change.start + delta
      let newEnd = newStart + replacementBytes.count
      guard newStart >= 0, newEnd <= processedBytes.count,
        processedBytes[newStart..<newEnd].elementsEqual(replacementBytes)
      else { return [] }

      delta += replacementBytes.count - (change.end - change.start)
      previousEnd = change.end

      guard newStart >= tailStart, newEnd <= processedBytes.count, newEnd > newStart else { continue }
      let localStart = newStart - tailStart
      let localEnd = newEnd - tailStart
      guard let utf16Start = utf16Offset(forUTF8Offset: localStart, in: deliveredTail),
        let utf16End = utf16Offset(forUTF8Offset: localEnd, in: deliveredTail),
        utf16End > utf16Start
      else { continue }
      ranges.append(NSRange(location: utf16Start, length: utf16End - utf16Start))
    }
    return ranges
  }

  private static func utf16Offset(forUTF8Offset target: Int, in string: String) -> Int? {
    guard target >= 0 else { return nil }
    if target == 0 { return 0 }
    var seenUTF8 = 0
    var seenUTF16 = 0
    for scalar in string.unicodeScalars {
      seenUTF8 += scalar.utf8.count
      seenUTF16 += scalar.utf16.count
      if seenUTF8 == target { return seenUTF16 }
      if seenUTF8 > target { return nil }
    }
    return nil
  }

  private static func isMixedScript(_ text: String) -> Bool {
    var hasCJKOrHangul = false
    var hasLatin = false
    for scalar in text.unicodeScalars {
      let v = scalar.value
      if (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v)
        || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v)
        || (0xF900...0xFAFF).contains(v) || (0x1100...0x11FF).contains(v)
        || (0x3130...0x318F).contains(v) || (0xAC00...0xD7AF).contains(v)
        || (0x20000...0x3FFFF).contains(v)
      {
        hasCJKOrHangul = true
      } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
        || (0x00C0...0x024F).contains(v)
      {
        hasLatin = true
      }
      if hasCJKOrHangul && hasLatin { return true }
    }
    return false
  }

  private static func containsLineBreak(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      switch scalar.value {
      case 0x000A, 0x000D, 0x0085, 0x2028, 0x2029: return true
      default: return false
      }
    }
  }

  public func start(
    enabled: Bool,
    entries: [DictionaryEntry],
    ignored: [String],
    executablePath: String? = nil,
    executableVersion: String? = nil,
    warmup: Bool = true
  ) {
    let config = Config(
      terms: Self.terms(from: entries),
      protect: Self.protect(entries: entries, ignored: ignored))

    stateLock.lock()
    generation &+= 1
    let gen = generation
    let old = worker
    worker = nil
    self.enabled = enabled
    self.active = enabled
    self.consecutiveFailures = 0
    self.disabledForSession = false
    self.lastInput = nil
    self.lastOutput = nil
    self.warming = enabled && !config.terms.isEmpty
    self.warmedUp = false
    self.currentConfig = config
    if let executablePath {
      self.executablePath = executablePath
    }
    if let executableVersion {
      self.executableVersion = executableVersion
    }
    let needsCheck = enabled && self.executablePath == nil
    stateLock.unlock()

    lifecycleQueue.async { [weak self] in
      old?.shutdown()
      guard let self, enabled else { return }
      if needsCheck {
        let status = Self.check(candidates: self.candidates, timeout: self.checkTimeout)
        guard case .available(let path, let version) = status else {
          self.stateLock.lock()
          if self.generation == gen {
            self.active = false
            self.warming = false
          }
          self.stateLock.unlock()
          switch status {
          case .missing: self.emit(.missing)
          case .outdated(_, let version): self.emit(.outdated(version: version))
          case .available: break
          }
          return
        }
        self.stateLock.lock()
        if self.generation == gen {
          self.executablePath = path
          self.executableVersion = version
        }
        self.stateLock.unlock()
      }
      if warmup && !config.terms.isEmpty {
        self.warmUpIfNeeded(generation: gen)
      } else {
        self.stateLock.lock()
        if self.generation == gen {
          self.warming = false
        }
        self.stateLock.unlock()
      }
    }
  }

  public func stop() {
    stateLock.lock()
    generation &+= 1
    let old = worker
    worker = nil
    active = false
    enabled = false
    currentConfig = nil
    warming = false
    warmedUp = false
    lastInput = nil
    lastOutput = nil
    consecutiveFailures = 0
    disabledForSession = false
    stateLock.unlock()

    lifecycleQueue.async {
      old?.shutdown()
    }
  }

  // Ensures background shutdowns complete before process exit or test assertions.
  public func stopAndWait() {
    stop()
    lifecycleQueue.sync {}
  }

  public func currentWorkerPID() -> Int32? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return worker?.pid
  }

  public func isReady() -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return active && enabled && !disabledForSession && warmedUp && !warming && worker != nil
  }

  public func updateConfiguration(entries: [DictionaryEntry], ignored: [String]) {
    let config = Config(
      terms: Self.terms(from: entries),
      protect: Self.protect(entries: entries, ignored: ignored))
    stateLock.lock()
    guard active, enabled, !disabledForSession else {
      stateLock.unlock()
      return
    }
    guard currentConfig != config else {
      stateLock.unlock()
      return
    }
    generation &+= 1
    let gen = generation
    let old = worker
    worker = nil
    currentConfig = config
    warming = !config.terms.isEmpty
    warmedUp = false
    lastInput = nil
    lastOutput = nil
    stateLock.unlock()

    lifecycleQueue.async { [weak self] in
      old?.shutdown()
      guard let self, !config.terms.isEmpty else { return }
      self.warmUpIfNeeded(generation: gen)
    }
  }

  private func scheduleWarmup(generation gen: UInt64) {
    lifecycleQueue.async { [weak self] in
      self?.warmUpIfNeeded(generation: gen)
    }
  }

  private func warmUpIfNeeded(generation gen: UInt64) {
    stateLock.lock()
    guard generation == gen, active, enabled, !disabledForSession,
      let config = currentConfig, !config.terms.isEmpty,
      let executable = executablePath
    else {
      if generation == gen { warming = false }
      stateLock.unlock()
      return
    }
    warming = true
    warmedUp = false
    let limit = initialTimeout
    stateLock.unlock()

    let created: Worker
    do {
      created = try Worker(executable: executable, config: config)
    } catch {
      emit(.warmupFailed(reason: error.localizedDescription))
      handleWarmupFailure(generation: gen, worker: nil)
      return
    }

    stateLock.lock()
    guard generation == gen, active, enabled, !disabledForSession else {
      stateLock.unlock()
      created.shutdown()
      return
    }
    stateLock.unlock()

    let deadline = ContinuousClock.now.advanced(by: limit)
    let ok = created.exchange(" ", deadline: deadline) != nil

    stateLock.lock()
    guard generation == gen, active, enabled, !disabledForSession else {
      stateLock.unlock()
      created.shutdown()
      return
    }
    if ok {
      let version = self.executableVersion ?? "unknown"
      self.worker = created
      self.warming = false
      self.warmedUp = true
      stateLock.unlock()
      emit(.started(version: version))
    } else {
      let alive = created.process.isRunning
      stateLock.unlock()
      created.shutdown()
      emit(alive ? .warmupFailed(reason: "timeout") : .workerDied)
      handleWarmupFailure(generation: gen, worker: nil)
    }
  }

  private func handleWarmupFailure(generation gen: UInt64, worker failed: Worker?) {
    stateLock.lock()
    let notify: (@Sendable () -> Void)?
    var retry = false
    if generation == gen, active, enabled, !disabledForSession {
      self.warmedUp = false
      let hitLimit = recordFailureLocked()
      self.warming = !hitLimit
      retry = !hitLimit
      notify = hitLimit ? onDisabled : nil
    } else {
      notify = nil
    }
    stateLock.unlock()
    failed?.shutdown()
    // Without another try the feature would stay off for the whole recording without a word.
    if retry {
      emit(.restarted)
      scheduleWarmup(generation: gen)
    } else if notify != nil {
      emit(.disabled)
    }
    notify?()
  }

  public func correct(_ text: String) -> (text: String, changes: [SoundFixChange]) {
    guard !text.isEmpty, !Self.containsLineBreak(text) else { return (text, []) }

    let deadline = ContinuousClock.now.advanced(by: timeout)
    let lockWait = max(0.001, Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18)
    guard stateLock.lock(before: Date(timeIntervalSinceNow: lockWait)) else {
      return (text, [])
    }

    guard active, enabled, !disabledForSession, warmedUp, !warming,
      let current = worker,
      let config = currentConfig, !config.terms.isEmpty,
      current.config == config
    else {
      stateLock.unlock()
      return (text, [])
    }

    if lastInput == text, let cached = lastOutput {
      stateLock.unlock()
      return cached
    }
    let gen = generation
    stateLock.unlock()

    guard let response = current.exchange(text, deadline: deadline) else {
      let alive = current.process.isRunning
      let ms = Int(
        max(0, timeout.components.seconds * 1000 + timeout.components.attoseconds / 1_000_000_000_000_000))
      emit(alive ? .timeout(ms: ms) : .workerDied)
      var notify: (@Sendable () -> Void)?
      var shouldRestart = false
      var restartGen: UInt64 = 0
      stateLock.lock()
      if self.worker === current {
        self.worker = nil
        self.warmedUp = false
        self.lastInput = nil
        self.lastOutput = nil
        self.generation &+= 1
        restartGen = self.generation
        if recordFailureLocked() {
          notify = onDisabled
        } else {
          self.warming = true
          shouldRestart = true
        }
      }
      stateLock.unlock()

      let shouldScheduleRestart = shouldRestart
      let scheduledGen = restartGen
      if shouldScheduleRestart {
        emit(.restarted)
      } else if notify != nil {
        emit(.disabled)
      }
      lifecycleQueue.async { [weak self] in
        current.shutdown()
        if shouldScheduleRestart {
          self?.warmUpIfNeeded(generation: scheduledGen)
        }
      }
      notify?()
      return (text, [])
    }

    let filtered = (response.changes ?? []).filter { !$0.original.isEmpty && $0.original != $0.replacement }
    let result = (text: response.text, changes: filtered)

    stateLock.lock()
    if self.generation == gen, self.worker === current {
      self.consecutiveFailures = 0
      self.lastInput = text
      self.lastOutput = result
    }
    stateLock.unlock()
    return result
  }

  private func recordFailureLocked() -> Bool {
    consecutiveFailures += 1
    if consecutiveFailures >= Self.maxConsecutiveFailures {
      disabledForSession = true
      return true
    }
    return false
  }
}
