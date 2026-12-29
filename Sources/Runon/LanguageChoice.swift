import Foundation
import Observation
import RunonCore

// Which language to listen in: the usual one, and a second one a shortcut away.
@MainActor @Observable final class LanguageChoice {
  private let store: UserDefaults
  private let isPreview: Bool
  private(set) var supported: [Locale] = []
  private(set) var installed: Set<String> = []
  private(set) var automatic = Locale(identifier: "en-US")
  private var loading: Task<Void, Never>?
  private(set) var selectedPrimaryID: String?
  private(set) var second: Locale?
  // For the next start; while recording, the microphone has its own.
  var current = Locale(identifier: "en-US")
  // The user picked a second language, or dropped it.
  var onSecond: ((Locale?) -> Void)?

  init(store: UserDefaults = .standard, isPreview: Bool = false) {
    self.store = store
    self.isPreview = isPreview
    if !isPreview {
      selectedPrimaryID = store.string(forKey: "language")
    }
  }

  func load() async {
    guard !isPreview else { return }
    if loading == nil {
      loading = Task {
        supported = await Languages.supported()
        automatic = await Languages.automatic()
        await refresh()
        selectedPrimaryID = store.string(forKey: "language")
        second = find("secondLanguage")
        if let other = second, same(other, primary) { second = nil }
        current = primary
      }
    }
    await loading?.value
  }

  func refresh() async {
    guard !isPreview else { return }
    installed = await Languages.installed()
  }

  var primary: Locale {
    if let id = selectedPrimaryID, let match = locale(for: id) { return match }
    return automatic
  }

  var chosenPrimary: Locale? {
    guard let id = selectedPrimaryID else { return nil }
    return locale(for: id)
  }

  func locale(for id: String) -> Locale? {
    supported.first { Languages.id($0) == id }
  }

  func name(_ locale: Locale) -> String { Languages.name(locale, among: supported) }
  func isInstalled(_ locale: Locale) -> Bool { installed.contains(Languages.id(locale)) }
  func same(_ a: Locale, _ b: Locale) -> Bool { Languages.id(a) == Languages.id(b) }

  // What the shortcut changes to.
  func other(than active: Locale) -> Locale? {
    guard let second else { return nil }
    return same(active, second) ? primary : second
  }
  // Empty unless there are two languages to tell apart.
  func tag(_ active: Locale) -> String {
    second == nil ? "" : Languages.tag(active, against: other(than: active))
  }

  func sections(chosen: Locale?, except excluded: Locale? = nil) -> (
    installed: [Locale], suggested: [Locale], others: [Locale]
  ) {
    let byID = Dictionary(uniqueKeysWithValues: supported.map { (Languages.id($0), $0) })
    let split = LanguageSectionRules.split(
      supportedIDs: Array(byID.keys),
      installedIDs: installed,
      automaticID: Languages.id(automatic),
      chosenID: chosen.map(Languages.id),
      excluding: excluded.map(Languages.id),
      sortKey: { id in byID[id].map(self.name) ?? id }
    )
    return (
      installed: split.installed.compactMap { byID[$0] },
      suggested: split.suggested.compactMap { byID[$0] },
      others: split.others.compactMap { byID[$0] }
    )
  }

  func setPrimary(_ locale: Locale?) {
    let id = locale.map(Languages.id)
    selectedPrimaryID = id
    if !isPreview {
      store.set(id, forKey: "language")
    }
    current = primary
    if let other = second, same(other, primary) {
      setSecond(nil)
    } else {
      onSecond?(second)
    }
  }

  func setSecond(_ locale: Locale?) {
    let id = locale.map(Languages.id)
    if !isPreview {
      store.set(id, forKey: "secondLanguage")
    }
    second = id.flatMap { self.locale(for: $0) }
    if !same(current, primary), second.map({ !same(current, $0) }) ?? true {
      current = primary
    }
    onSecond?(second)
  }

  func seedPreview(
    supported: [Locale],
    installed: Set<String>,
    automatic: Locale,
    primary: Locale?,
    second: Locale?
  ) {
    self.supported = supported
    self.installed = installed
    self.automatic = automatic
    self.selectedPrimaryID = primary.map(Languages.id)
    self.second = second
    self.current = self.primary
  }

  private func find(_ key: String) -> Locale? {
    guard let id = store.string(forKey: key) else { return nil }
    return locale(for: id)
  }
}
