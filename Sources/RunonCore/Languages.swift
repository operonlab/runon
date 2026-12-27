import Foundation
import Speech

// The languages Apple's dictation knows, and which one to listen in.
public enum Languages {
  public static func id(_ locale: Locale) -> String { locale.identifier(.bcp47) }

  // The first of the Mac's own languages that Apple can dictate.
  public static func automatic(_ preferred: [String] = Locale.preferredLanguages) async -> Locale {
    for language in preferred {
      if let match = await DictationTranscriber.supportedLocale(
        equivalentTo: Locale(identifier: full(language)))
      {
        return match
      }
    }
    return Locale(identifier: "en-US")
  }
  // "fr" alone would match any region; its usual one is France.
  private static func full(_ id: String) -> String {
    let language = Locale(identifier: id)
    return language.region == nil ? language.language.maximalIdentifier : id
  }
  public static func supported() async -> [Locale] {
    await DictationTranscriber.supportedLocales.sorted { id($0) < id($1) }
  }
  public static func installed() async -> Set<String> {
    Set(await DictationTranscriber.installedLocales.map(id))
  }

  // Written in its own language, with the region only where the language has several.
  public static func name(_ locale: Locale, among all: [Locale]) -> String {
    let code = locale.language.languageCode
    let several = all.filter { $0.language.languageCode == code }.count > 1
    let name =
      several
      ? locale.localizedString(forIdentifier: locale.identifier)
      : code.flatMap { locale.localizedString(forLanguageCode: $0.identifier) }
    return (name ?? id(locale)).capitalizedFirst(locale)
  }
  // Written in the language of the interface.
  public static func localName(_ locale: Locale) -> String {
    let code = locale.language.languageCode?.identifier
    let interface = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
    return code.flatMap(interface.localizedString(forLanguageCode:)) ?? id(locale)
  }
  // One or two letters for the lamp. Two regions of one language are told apart by region.
  public static func tag(_ locale: Locale, against other: Locale?) -> String {
    let code = locale.language.languageCode
    if let other, other.language.languageCode == code, let region = locale.region {
      return region.identifier
    }
    switch code?.identifier {
    case "zh": return "中"
    case "yue": return "粵"
    case "ja": return "日"
    case "ko": return "한"
    default: return code?.identifier.uppercased() ?? "?"
    }
  }
  // Apple writes simplified characters now and then in these two; nowhere else may they change.
  static func traditional(_ text: String, in locale: Locale) throws -> String {
    guard locale.language.languageCode?.identifier == "zh",
      ["TW", "HK"].contains(locale.region?.identifier)
    else { return text }
    guard let converted = text.applyingTransform(.init("Hans-Hant"), reverse: false) else {
      throw VoiceError(String(localized: "簡轉繁失敗"))
    }
    return converted
  }

  // Gets Apple's model for a language onto this Mac. Returns at once when it is already here.
  @MainActor public static func download(
    _ locale: Locale, keeping others: [Locale] = [], progress: @escaping (Double) -> Void
  ) async throws {
    let module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
    guard
      let request = try await AssetInventory.assetInstallationRequest(
        supporting: [module])
    else { return }
    // An app may hold only a few languages; make room by letting go of one not in use.
    let held = await AssetInventory.reservedLocales
    if held.count >= AssetInventory.maximumReservedLocales, !held.map(id).contains(id(locale)) {
      let keep = Set((others + [locale]).map(id))
      if let spare = held.first(where: { !keep.contains(id($0)) }) {
        await AssetInventory.release(reservedLocale: spare)
      }
    }
    let watching = Task {
      while !Task.isCancelled {
        progress(request.progress.fractionCompleted)
        try? await Task.sleep(for: .milliseconds(200))
      }
    }
    defer { watching.cancel() }
    try await withTaskCancellationHandler {
      try await request.downloadAndInstall()
    } onCancel: {
      watching.cancel()
      request.progress.cancel()
    }
    try Task.checkCancellation()
  }
}

extension String {
  fileprivate func capitalizedFirst(_ locale: Locale) -> String {
    prefix(1).uppercased(with: locale) + dropFirst()
  }
}
extension Character {
  // Letters of scripts that put spaces between words.
  var isSpaced: Bool {
    guard isLetter || isNumber, let c = unicodeScalars.first else { return false }
    switch c.value {
    // Thai, Lao, Myanmar, Khmer; kana, bopomofo, Han; full-width forms
    case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3000...0x312F, 0x31A0...0x9FFF,
      0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF:
      return false
    default: return true
    }
  }
  var isKana: Bool {
    unicodeScalars.first.map { (0x3041...0x30FF).contains($0.value) } ?? false
  }
  var isHangul: Bool {
    guard let c = unicodeScalars.first?.value else { return false }
    return (0xAC00...0xD7FF).contains(c) || (0x1100...0x11FF).contains(c)
  }
}
