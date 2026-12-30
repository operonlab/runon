import AppKit
import Foundation
import Observation
import RunonCore
import SwiftUI

@MainActor @Observable final class UpdateChecker {
  static let enabledKey = "autoUpdateCheck"
  static let checkedAtKey = "updateCheckedAt"
  static let skippedKey = "skippedUpdateVersion"
  static let newerKey = "updateNewerVersion"
  static let latestURL = URL(string: "https://api.github.com/repos/operonlab/runon/releases/latest")!
  static let releasesURL = URL(string: "https://github.com/operonlab/runon/releases")!

  let currentVersion: String
  let homebrewPath: String?
  private let defaults: UserDefaults
  private let isPreview: Bool

  var autoEnabled: Bool {
    didSet {
      guard autoEnabled != oldValue, !isPreview else { return }
      defaults.set(autoEnabled, forKey: Self.enabledKey)
      autoEnabled ? start() : stopAuto()
    }
  }

  private(set) var result: UpdateCheckResult?
  private(set) var lastSuccess: UpdateCheckResult?
  private(set) var latestPublicVersion: String?
  private(set) var announced: String?
  private(set) var isChecking = false
  private(set) var lastCheckedAt: Date?

  var onAnnouncedChanged: ((String?) -> Void)?
  var onChecked: ((UpdateCheckResult, Bool) -> Void)?

  private var failedAt: Date?
  private var timer: Timer?
  private var task: Task<Void, Never>?
  private var activeIsManual = false
  // Bumped whenever auto-checking is turned off so an in-flight auto response is dropped.
  private var autoGeneration = 0
  private var session = URLSession(configuration: .ephemeral)

  init(
    defaults: UserDefaults = .standard,
    currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
      as? String ?? "0.0.0",
    homebrewPath: String? = HomebrewInstall.brewPath(),
    isPreview: Bool = false
  ) {
    self.defaults = defaults
    self.currentVersion = currentVersion
    self.homebrewPath = homebrewPath
    self.isPreview = isPreview
    self.autoEnabled = isPreview ? true : defaults.bool(forKey: Self.enabledKey)
    if !isPreview {
      if let timestamp = defaults.object(forKey: Self.checkedAtKey) as? Double {
        lastCheckedAt = Date(timeIntervalSince1970: timestamp)
      }
      if autoEnabled { start() }
    }
  }

  var panelState: UpdatePanelState {
    UpdatePanelState.make(
      currentVersion: currentVersion,
      isChecking: isChecking,
      result: result,
      lastSuccess: lastSuccess,
      latestPublicVersion: latestPublicVersion,
      announced: announced,
      homebrewPath: homebrewPath
    )
  }

  func skip(version: String) {
    guard !isPreview else { return }
    defaults.set(version, forKey: Self.skippedKey)
    updateAnnounced()
  }

  /// User-initiated check: runs even when automatic checking is disabled.
  func checkNow() {
    guard !isPreview, !isChecking else { return }
    startRequest(manual: true)
  }

  func seedPreview(
    result: UpdateCheckResult?,
    lastSuccess: UpdateCheckResult?,
    latestPublicVersion: String?,
    lastCheckedAt: Date?
  ) {
    self.result = result
    self.lastSuccess = lastSuccess
    self.latestPublicVersion = latestPublicVersion
    self.lastCheckedAt = lastCheckedAt
    if case .newer(let v)? = lastSuccess {
      self.announced = currentVersion == UpdatePanelState.selfBuiltVersion ? nil : v
    } else {
      self.announced = nil
    }
  }

  func runHomebrewUpdate(failed: @escaping @MainActor (Error) -> Void) {
    guard !isPreview, let brew = homebrewPath else { return }
    let script = HomebrewInstall.updateScript(brew: brew, appPath: Bundle.main.bundlePath)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("runon-update.command")
    do {
      try script.write(to: url, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    } catch {
      Task { @MainActor in failed(error) }
      return
    }
    let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
    NSWorkspace.shared.open(
      [url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()
    ) { _, error in
      if let error { Task { @MainActor in failed(error) } }
    }
  }

  private func start() {
    restore()
    checkIfDue()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 3_600, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.checkIfDue() }
    }
  }

  private func stopAuto() {
    autoGeneration += 1
    timer?.invalidate()
    timer = nil
    if !activeIsManual {
      task?.cancel()
      task = nil
      isChecking = false
    }
    result = nil
    lastSuccess = nil
    announced = nil
    onAnnouncedChanged?(nil)
  }

  private func restore() {
    guard let timestamp = defaults.object(forKey: Self.checkedAtKey) as? Double else { return }
    lastCheckedAt = Date(timeIntervalSince1970: timestamp)
    if let newer = defaults.string(forKey: Self.newerKey) {
      latestPublicVersion = newer
      if currentVersion != UpdatePanelState.selfBuiltVersion,
        UpdatePolicy.compare(newer, currentVersion) == .orderedDescending
      {
        lastSuccess = .newer(newer)
      } else {
        lastSuccess = .upToDate
      }
    } else {
      lastSuccess = .upToDate
    }
    result = lastSuccess
    updateAnnounced()
  }

  private func checkIfDue() {
    guard autoEnabled else { return }
    guard
      UpdatePolicy.isDue(
        now: Date(),
        checkedAt: lastCheckedAt,
        failedAt: failedAt,
        running: isChecking
      )
    else { return }
    startRequest(manual: false)
  }

  private func startRequest(manual: Bool) {
    isChecking = true
    activeIsManual = manual
    let token = autoGeneration
    let version = currentVersion
    var request = URLRequest(url: Self.latestURL, timeoutInterval: 15)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Runon/\(version)", forHTTPHeaderField: "User-Agent")
    let session = self.session
    task = Task { [weak self] in
      let outcome: UpdateCheckResult
      do {
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
          outcome =
            (200..<300).contains(http.statusCode)
            ? UpdatePolicy.parseLatestRelease(data, current: version)
            : .failed("HTTP \(http.statusCode)")
        } else {
          outcome = .failed("no HTTP response")
        }
      } catch {
        outcome = .failed(error.localizedDescription)
      }
      self?.land(outcome, token: token, manual: manual)
    }
  }

  private func land(_ outcome: UpdateCheckResult, token: Int, manual: Bool) {
    if !manual && token != autoGeneration { return }
    isChecking = false
    activeIsManual = false
    task = nil
    result = outcome
    onChecked?(outcome, manual)
    switch outcome {
    case .failed:
      failedAt = Date()
    case .newer(let version):
      failedAt = nil
      latestPublicVersion = version
      let now = Date()
      lastCheckedAt = now
      defaults.set(now.timeIntervalSince1970, forKey: Self.checkedAtKey)
      defaults.set(version, forKey: Self.newerKey)
      if currentVersion == UpdatePanelState.selfBuiltVersion {
        lastSuccess = .upToDate
      } else {
        lastSuccess = outcome
      }
    case .upToDate:
      failedAt = nil
      let now = Date()
      lastCheckedAt = now
      defaults.set(now.timeIntervalSince1970, forKey: Self.checkedAtKey)
      defaults.removeObject(forKey: Self.newerKey)
      lastSuccess = outcome
    }
    updateAnnounced()
  }

  private func updateAnnounced() {
    guard currentVersion != UpdatePanelState.selfBuiltVersion else {
      announced = nil
      onAnnouncedChanged?(nil)
      return
    }
    let next = UpdatePolicy.versionToAnnounce(
      lastSuccess, skipped: defaults.string(forKey: Self.skippedKey))
    announced = next
    onAnnouncedChanged?(next)
  }
}

struct UpdateSheet: View {
  @Bindable var model: SettingsModel
  let checker: UpdateChecker
  @State private var launchError: String?

  var body: some View {
    let state = checker.panelState
    VStack(spacing: 14) {
      ZStack {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
          .fill(Color.green)
          .frame(width: 52, height: 52)
        Image(systemName: "arrow.down")
          .font(.system(size: 24, weight: .bold))
          .foregroundStyle(.white)
      }
      .accessibilityHidden(true)

      Text("檢查更新")
        .font(.title3.weight(.semibold))

      Text(String(localized: "目前版本 \(checker.currentVersion)"))
        .font(.subheadline)
        .foregroundStyle(.secondary)

      headlineView(state)

      if let launchError {
        Text(launchError)
          .font(.caption)
          .foregroundStyle(.red)
          .multilineTextAlignment(.center)
      }

      if state.showsManualInstallCommand {
        VStack(spacing: 6) {
          Text("可用 Homebrew 安裝：")
            .font(.caption)
            .foregroundStyle(.secondary)
          CopyableCommand(command: "brew install --cask \(HomebrewInstall.cask)")
        }
      }

      if state.showsHomebrewUpdate {
        Text("更新時 Runon 會關掉再打開。給過的權限不用重新給。")
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }

      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          if state.showsHomebrewUpdate {
            homebrewButton
          }
          if state.showsSkipButton, let version = checker.announced {
            skipButton(version: version)
          }
          Spacer(minLength: 8)
          doneButton
          openReleasesButton
        }
        VStack(spacing: 8) {
          if state.showsHomebrewUpdate || (state.showsSkipButton && checker.announced != nil) {
            HStack(spacing: 8) {
              if state.showsHomebrewUpdate {
                homebrewButton
              }
              if state.showsSkipButton, let version = checker.announced {
                skipButton(version: version)
              }
            }
          }
          HStack(spacing: 8) {
            Spacer()
            doneButton
            openReleasesButton
          }
        }
      }
      .padding(.top, 8)
    }
    .padding(24)
    .frame(width: 480)
  }

  private var homebrewButton: some View {
    Button("用 Homebrew 更新") {
      launchError = nil
      checker.runHomebrewUpdate { error in
        launchError = error.localizedDescription
      }
    }
    .fixedSize()
  }

  private func skipButton(version: String) -> some View {
    Button("略過這一版") {
      checker.skip(version: version)
    }
    .fixedSize()
  }

  private var doneButton: some View {
    Button("完成") {
      model.showUpdateSheet = false
    }
    .keyboardShortcut(.cancelAction)
    .fixedSize()
  }

  private var openReleasesButton: some View {
    Button("打開版本頁") {
      NSWorkspace.shared.open(UpdateChecker.releasesURL)
    }
    .buttonStyle(.borderedProminent)
    .keyboardShortcut(.defaultAction)
    .fixedSize()
  }

  @ViewBuilder
  private func headlineView(_ state: UpdatePanelState) -> some View {
    switch state.headline {
    case .checking:
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text("正在檢查…")
          .foregroundStyle(.secondary)
      }
    case .selfBuilt(let latest):
      VStack(spacing: 4) {
        Text("自己編譯的版本")
          .font(.headline)
        if let latest {
          Text(String(localized: "最新公開版 \(latest)"))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
    case .newer(let version):
      Text(String(localized: "有新版 \(version)"))
        .font(.headline)
    case .upToDate:
      Text("已是最新版")
        .font(.headline)
        .foregroundStyle(.secondary)
    case .failed(let reason):
      Text(String(localized: "上次檢查失敗：\(reason)"))
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    case .idle:
      Text("尚未檢查")
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
  }
}

struct CopyableCommand: View {
  let command: String
  @State private var copied = false

  var body: some View {
    HStack(spacing: 8) {
      Text(verbatim: command)
        .font(.system(.caption, design: .monospaced))
        .textSelection(.enabled)
        .lineLimit(1)
        .truncationMode(.middle)
      Button {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
      } label: {
        Image(systemName: copied ? "checkmark" : "doc.on.doc")
          .font(.caption)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(String(localized: "拷貝指令"))
      .help(String(localized: "拷貝指令"))
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
    .overlay(
      RoundedRectangle(cornerRadius: 7)
        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
    )
  }
}
