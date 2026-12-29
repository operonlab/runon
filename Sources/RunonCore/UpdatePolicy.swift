import Foundation

public enum UpdateCheckResult: Equatable, Sendable {
  case newer(String)
  case upToDate
  case failed(String)
}

/// When the optional update check may ask GitHub, and what its answer means.
public enum UpdatePolicy {
  /// At most once a day after a successful check.
  public static let interval: TimeInterval = 86_400
  /// After a failure, at most once an hour.
  public static let retryAfterFailure: TimeInterval = 3_600

  /// checkedAt: last successful check (persisted). failedAt: last failure (in memory only).
  /// A time ahead of `now` (clock was wrong when stored) counts as never checked / never failed.
  public static func isDue(now: Date, checkedAt: Date?, failedAt: Date?, running: Bool) -> Bool {
    guard !running else { return false }
    if let checkedAt, checkedAt <= now, now.timeIntervalSince(checkedAt) < interval { return false }
    if let failedAt, failedAt <= now, now.timeIntervalSince(failedAt) < retryAfterFailure {
      return false
    }
    return true
  }

  /// Numeric comparison of dot-separated version strings, treating missing trailing parts as 0.
  public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
    func parts(_ version: String) -> [UInt64] {
      version.components(separatedBy: ".").map { UInt64($0) ?? 0 }
    }
    let left = parts(lhs)
    let right = parts(rhs)
    let count = max(left.count, right.count)
    for i in 0..<count {
      let a = i < left.count ? left[i] : 0
      let b = i < right.count ? right[i] : 0
      if a < b { return .orderedAscending }
      if a > b { return .orderedDescending }
    }
    return .orderedSame
  }

  /// GitHub `releases/latest` JSON. Reads `tag_name`, strips one leading "v". Every dot-separated
  /// part must be ASCII decimal digits that fit a UInt64; anything else is `.failed` with a reason.
  public static func parseLatestRelease(_ data: Data, current: String) -> UpdateCheckResult {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      return .failed("invalid JSON")
    }
    guard let release = object as? [String: Any] else {
      return .failed("invalid JSON: not an object")
    }
    guard let tag = release["tag_name"] as? String else { return .failed("no tag_name") }
    let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    // components(separatedBy:) keeps empty parts so "" and "1..2" are rejected; split would drop them.
    let parts = version.components(separatedBy: ".")
    let valid = parts.allSatisfy { part in
      !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } && UInt64(part) != nil
    }
    guard valid else { return .failed("tag_name \"\(tag)\" is not a version") }
    return compare(version, current) == .orderedDescending ? .newer(version) : .upToDate
  }

  /// The version to tell the user about, or nil. Only `.newer(v)`; nil when v is the skipped
  /// version or not newer than it. A version newer than the skipped one is announced again.
  public static func versionToAnnounce(_ result: UpdateCheckResult?, skipped: String?) -> String? {
    guard case .newer(let version)? = result else { return nil }
    if let skipped, compare(version, skipped) != .orderedDescending { return nil }
    return version
  }
}

/// Detects whether the running app bundle is managed by Homebrew Cask and builds the upgrade script.
public enum HomebrewInstall {
  public static let defaultPrefixes = ["/opt/homebrew", "/usr/local"]
  public static let cask = "operonlab/tap/runon"
  public static let caskName = "runon"

  /// Returns `<prefix>/bin/brew` when `appURL` resolves (after symlinks) to
  /// `<prefix>/Caskroom/runon/<version>/Runon.app`; otherwise nil.
  public static func brewPath(
    appURL: URL = Bundle.main.bundleURL,
    prefixes: [String] = defaultPrefixes
  ) -> String? {
    let resolvedApp = appURL.resolvingSymlinksInPath().standardizedFileURL.path
    let fm = FileManager.default
    for prefix in prefixes {
      let caskroom = URL(filePath: prefix).appending(path: "Caskroom/\(caskName)")
      guard
        let versions = try? fm.contentsOfDirectory(
          at: caskroom,
          includingPropertiesForKeys: nil,
          options: [.skipsHiddenFiles]
        )
      else { continue }
      for versionDir in versions {
        let candidate = versionDir.appending(path: "Runon.app")
        guard fm.fileExists(atPath: candidate.path) else { continue }
        if candidate.resolvingSymlinksInPath().standardizedFileURL.path == resolvedApp {
          return URL(filePath: prefix).appending(path: "bin/brew").path
        }
      }
    }
    return nil
  }

  /// Wraps a value in single quotes for zsh, escaping embedded single quotes.
  public static func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  /// Builds a zsh script that updates Homebrew and upgrades the Runon cask, reopens `appPath`
  /// if Runon is not running afterwards (cask upgrades quit the app), and exits with brew's code.
  public static func updateScript(
    brew: String,
    appPath: String,
    openCommand: String = "/usr/bin/open",
    isRunningCommand: String = "/usr/bin/pgrep",
    isRunningArgs: [String] = ["-x", "Runon"]
  ) -> String {
    let quotedBrew = shellQuote(brew)
    let quotedApp = shellQuote(appPath)
    let quotedOpen = shellQuote(openCommand)
    let checkInvocation = ([isRunningCommand] + isRunningArgs).map(shellQuote).joined(separator: " ")
    return """
      #!/bin/zsh
      # Written by Runon: upgrades the app with the Homebrew that installed it.
      # One broken tap fails the update without mattering to this upgrade.
      \(quotedBrew) update
      \(quotedBrew) upgrade --cask \(cask)
      rc=$?
      if ! \(checkInvocation) >/dev/null 2>&1; then
        \(quotedOpen) \(quotedApp)
      fi
      exit $rc
      """
  }
}
