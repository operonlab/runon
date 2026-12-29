import Foundation

/// Where dictated text should go when a window of the app may be key.
public enum SpeechRoute: Equatable, Sendable {
  case paste
  case insert
  case draft
}

public enum SpeechRouting {
  /// Never pastes into our own window via Accessibility. Editable text views in our own windows
  /// receive `insertText`; non-editable focus or the draft window appends to the draft.
  public static func route(
    draftIsKey: Bool,
    ownWindowIsKey: Bool,
    editingText: Bool
  ) -> SpeechRoute {
    if draftIsKey { return .draft }
    if ownWindowIsKey { return editingText ? .insert : .draft }
    return .paste
  }
}

/// Pure rules for choosing the two global Option-key shortcuts.
public enum HotKeyPolicy {
  public static let allowedLetters = ["a", "c", "d", "g", "q", "r", "s", "v", "w", "x", "z"]
  public static let defaultToggle = "z"
  public static let defaultFlip = "x"

  public static func sanitize(_ letter: String?, fallback: String) -> String {
    guard let normalized = letter?.lowercased(), allowedLetters.contains(normalized) else {
      return fallback
    }
    return normalized
  }

  /// Resolves both shortcut letters while guaranteeing they never share the same key.
  public static func resolve(toggle: String?, flip: String?) -> (toggle: String, flip: String) {
    let main = sanitize(toggle, fallback: defaultToggle)
    let other = sanitize(flip, fallback: defaultFlip)
    let resolvedFlip = other != main ? other : (main == defaultFlip ? defaultToggle : defaultFlip)
    return (toggle: main, flip: resolvedFlip)
  }

  public static func canPick(_ letter: String, other: String) -> Bool {
    letter.lowercased() != other.lowercased()
  }

  public static func formatLabel(_ letter: String) -> String {
    "⌥" + letter.uppercased()
  }
}

/// High-level status derived in one place from the menu bar lamp text.
public enum RunonStatusKind: Equatable, Sendable {
  case preparing
  case listening
  case resting
  case downloading
  case stopped
  case interrupted

  public static func fromLamp(_ label: String) -> RunonStatusKind {
    if label.hasPrefix("●") { return .listening }
    if label.hasPrefix("○") { return .resting }
    if label.hasPrefix("◌") { return label.contains("%") ? .downloading : .preparing }
    if label.hasPrefix("⚠") { return .interrupted }
    return .stopped
  }

  public var shortLabel: String {
    switch self {
    case .preparing: return String(localized: "準備")
    case .listening: return String(localized: "收音中")
    case .resting: return String(localized: "待命")
    case .downloading: return String(localized: "下載中")
    case .stopped: return String(localized: "已停止")
    case .interrupted: return String(localized: "中斷")
    }
  }

  public var detailLabel: String {
    switch self {
    case .preparing: return String(localized: "準備中，請等選單列顯示收音")
    case .listening: return String(localized: "說的話會打在游標的位置")
    case .resting: return String(localized: "待命，直接講就好")
    case .downloading: return String(localized: "正在下載語言模型")
    case .stopped: return String(localized: "按快捷鍵或打開開關開始收音")
    case .interrupted: return String(localized: "收音或辨識中斷，正在重試")
    }
  }
}

/// Splits supported dictation locales into installed, suggested downloads, and remaining downloads.
public struct LanguageSections: Equatable, Sendable {
  public let installed: [String]
  public let suggested: [String]
  public let others: [String]
}

public enum LanguageSectionRules {
  public static let nearOrder = ["ja-JP", "ko-KR", "en-US", "zh-TW", "de-DE", "fr-FR", "es-ES"]

  public static func split(
    supportedIDs: [String],
    installedIDs: Set<String>,
    automaticID: String,
    chosenID: String?,
    excluding excludedID: String? = nil,
    sortKey: (String) -> String = { $0 }
  ) -> LanguageSections {
    let available = supportedIDs.filter { $0 != excludedID }
    let installed = available.filter { installedIDs.contains($0) }.sorted {
      sortKey($0) < sortKey($1)
    }
    let missing = available.filter { !installedIDs.contains($0) }
    var suggested: [String] = []
    for candidate in [automaticID, chosenID].compactMap({ $0 }) + nearOrder {
      if missing.contains(candidate) && !suggested.contains(candidate) {
        suggested.append(candidate)
      }
    }
    let suggestedSorted = suggested.sorted { sortKey($0) < sortKey($1) }
    let suggestedSet = Set(suggestedSorted)
    let others = missing.filter { !suggestedSet.contains($0) }.sorted {
      sortKey($0) < sortKey($1)
    }
    return LanguageSections(installed: installed, suggested: suggestedSorted, others: others)
  }
}

/// Display decisions for the update sheet, isolated for unit testing.
public struct UpdatePanelState: Equatable, Sendable {
  public enum Headline: Equatable, Sendable {
    case checking
    case selfBuilt(latestPublic: String?)
    case newer(String)
    case upToDate
    case failed(String)
    case idle
  }

  public let isSelfBuilt: Bool
  public let headline: Headline
  public let showsHomebrewUpdate: Bool
  public let showsManualInstallCommand: Bool
  public let showsSkipButton: Bool

  public static let selfBuiltVersion = "0.0.0"

  public static func make(
    currentVersion: String,
    isChecking: Bool,
    result: UpdateCheckResult?,
    lastSuccess: UpdateCheckResult?,
    latestPublicVersion: String?,
    announced: String?,
    homebrewPath: String?
  ) -> UpdatePanelState {
    let selfBuilt = currentVersion == selfBuiltVersion
    let hasNewer: Bool
    if !selfBuilt, case .newer? = lastSuccess {
      hasNewer = true
    } else if !selfBuilt, case .newer? = result {
      hasNewer = true
    } else {
      hasNewer = false
    }
    let headline: Headline
    if isChecking {
      headline = .checking
    } else if selfBuilt {
      if case .failed(let reason)? = result {
        headline = .failed(reason)
      } else {
        headline = .selfBuilt(latestPublic: latestPublicVersion)
      }
    } else if let result {
      switch result {
      case .newer(let version): headline = .newer(version)
      case .upToDate: headline = .upToDate
      case .failed(let reason):
        if case .newer(let version)? = lastSuccess {
          headline = .newer(version)
        } else {
          headline = .failed(reason)
        }
      }
    } else {
      headline = .idle
    }
    let showsHomebrew = !selfBuilt && homebrewPath != nil && hasNewer
    let showsManual = !selfBuilt && homebrewPath == nil && hasNewer
    let showsSkip = !selfBuilt && announced != nil
    return UpdatePanelState(
      isSelfBuilt: selfBuilt,
      headline: headline,
      showsHomebrewUpdate: showsHomebrew,
      showsManualInstallCommand: showsManual,
      showsSkipButton: showsSkip
    )
  }
}
