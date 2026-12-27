import AppKit
import RunonCore

// Which language to listen in: the usual one, and a second one a shortcut away.
@MainActor final class LanguageChoice: NSObject, NSMenuDelegate {
  private let store = UserDefaults.standard
  private(set) var supported: [Locale] = []
  private(set) var installed: Set<String> = []
  private var automatic = Locale(identifier: "en-US")
  private var loading: Task<Void, Never>?
  private(set) var second: Locale?
  // For the next start; while recording, the microphone has its own.
  var current = Locale(identifier: "en-US")
  // The user picked a second language, or dropped it.
  var onSecond: ((Locale?) -> Void)?
  let menu = NSMenu()

  override init() {
    super.init()
    menu.delegate = self
    menu.autoenablesItems = false
  }
  func load() async {
    if loading == nil {
      loading = Task {
        supported = await Languages.supported()
        automatic = await Languages.automatic()
        await refresh()
        second = find("secondLanguage")
        if let other = second, same(other, primary) { second = nil }
        current = primary
        fill()
      }
    }
    await loading?.value
  }
  func refresh() async {
    installed = await Languages.installed()
    fill()
  }
  var primary: Locale { find("language") ?? automatic }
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
  private func find(_ key: String) -> Locale? {
    guard let id = store.string(forKey: key) else { return nil }
    return supported.first { Languages.id($0) == id }
  }

  func menuWillOpen(_ menu: NSMenu) { Task { await refresh() } }
  private func fill() {
    menu.removeAllItems()
    let chosen = store.string(forKey: "language").flatMap { _ in find("language") }
    add(menu, String(localized: "自動（\(name(automatic))）"), nil, on: chosen == nil, #selector(pick))
    list(in: menu, chosen: chosen, #selector(pick))
    menu.addItem(.separator())
    let title =
      second.map { String(localized: "快速切換的另一種：\(name($0))") }
      ?? String(localized: "快速切換的另一種：無")
    let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
    let seconds = NSMenu()
    seconds.autoenablesItems = false
    add(seconds, String(localized: "無"), nil, on: second == nil, #selector(pickSecond))
    list(in: seconds, chosen: second, except: primary, #selector(pickSecond))
    item.submenu = seconds
  }
  private func list(
    in menu: NSMenu, chosen: Locale?, except: Locale? = nil, _ action: Selector
  ) {
    let all = supported.filter { locale in except.map { !same($0, locale) } ?? true }
    let missing = all.filter { !isInstalled($0) }
    // The ones likely wanted are in reach; the rest sit one level down.
    let near = ["ja-JP", "ko-KR", "en-US", "zh-TW", "de-DE", "fr-FR", "es-ES"]
    var first: [Locale] = [automatic, chosen].compactMap { $0 }.filter { a in
      missing.contains { same($0, a) }
    }
    for id in near {
      if let locale = missing.first(where: { Languages.id($0) == id }),
        !first.contains(where: { same($0, locale) })
      {
        first.append(locale)
      }
    }
    let rest = missing.filter { a in !first.contains { same($0, a) } }
    func section(_ title: String, _ rows: [Locale], _ target: NSMenu, _ suffix: String) {
      guard !rows.isEmpty else { return }
      if !title.isEmpty {
        target.addItem(.separator())
        target.addItem(.sectionHeader(title: title))
      }
      for row in rows.sorted(by: { name($0) < name($1) }) {
        add(target, name(row) + suffix, row, on: chosen.map { same($0, row) } ?? false, action)
      }
    }
    section(String(localized: "已經在這台 Mac 上"), all.filter(isInstalled), menu, "")
    section(String(localized: "第一次使用要下載"), first, menu, "  ↓")
    if !rest.isEmpty {
      let more = NSMenu()
      more.autoenablesItems = false
      section("", rest, more, "  ↓")
      menu.addItem(withTitle: String(localized: "其餘語言"), action: nil, keyEquivalent: "")
        .submenu = more
    }
  }
  private func add(
    _ menu: NSMenu, _ title: String, _ locale: Locale?, on: Bool, _ action: Selector
  ) {
    let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
    item.target = self
    item.representedObject = locale.map(Languages.id)
    item.state = on ? .on : .off
  }
  @objc private func pick(_ item: NSMenuItem) {
    store.set(item.representedObject as? String, forKey: "language")
    current = primary
    if let other = second, same(other, primary) { setSecond(nil) } else { onSecond?(second) }
    fill()
  }
  @objc private func pickSecond(_ item: NSMenuItem) {
    setSecond(item.representedObject as? String)
    fill()
  }
  private func setSecond(_ id: String?) {
    store.set(id, forKey: "secondLanguage")
    second = find("secondLanguage")
    if !same(current, primary), second.map({ !same(current, $0) }) ?? true { current = primary }
    onSecond?(second)
  }
}
