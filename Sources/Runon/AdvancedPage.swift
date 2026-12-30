import RunonCore
import SwiftUI

struct AdvancedPage: View {
  @Bindable var model: SettingsModel
  @State private var copiedDiagnostics = false
  @State private var resetCopyTask: Task<Void, Never>?

  var body: some View {
    Text("進階")
      .font(.system(size: 23, weight: .bold))
      .padding(.bottom, 14)

    SettingsCard {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("登入時自動開啟")
            .font(.system(size: 14, weight: .medium))
          if model.loginItemNeedsApproval {
            Text("需要到系統設定核准")
              .font(.system(size: 12))
              .foregroundStyle(.orange)
          } else if let error = model.loginItemError {
            Text(error)
              .font(.system(size: 12))
              .foregroundStyle(.red)
          }
        }
        Spacer()
        Toggle(
          isOn: Binding(
            get: { model.loginItemEnabled },
            set: { model.setLoginItem($0) }
          )
        ) { EmptyView() }
        .toggleStyle(.switch)
        .labelsHidden()
        .accessibilityLabel(String(localized: "登入時自動開啟"))
      }
      .padding(.vertical, 10)

      Divider()

      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("自動檢查更新")
            .font(.system(size: 14, weight: .medium))
          Text("每天向 GitHub 查一次有沒有新版；只提示，不會自動安裝")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        Spacer()
        Toggle(
          isOn: Binding(
            get: { model.updateChecker.autoEnabled },
            set: { model.updateChecker.autoEnabled = $0 }
          )
        ) { EmptyView() }
        .toggleStyle(.switch)
        .labelsHidden()
        .accessibilityLabel(String(localized: "自動檢查更新"))
      }
      .padding(.vertical, 10)

      Divider()

      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("版本")
            .font(.system(size: 14, weight: .medium))
          Text(versionSubtitle)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("檢查更新") {
          model.openUpdateSheet()
        }
      }
      .padding(.vertical, 10)
    }

    SettingsSectionHeader(String(localized: "檔案"))
    SettingsCard {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("字典與紀錄")
            .font(.system(size: 14, weight: .medium))
          Text(verbatim: "~/Library/Application Support/Runon")
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("在 Finder 中顯示") {
          model.onOpenDataFolder()
        }
      }
      .padding(.vertical, 10)

      Divider()

      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("問題紀錄")
            .font(.system(size: 14, weight: .medium))
          Text("只記發生什麼事，不記你講的內容")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("在 Finder 中顯示") {
          model.onOpenLogFolder()
        }
        Button(copiedDiagnostics ? String(localized: "已拷貝") : String(localized: "拷貝診斷資訊")) {
          model.onCopyDiagnostics()
          copiedDiagnostics = true
          resetCopyTask?.cancel()
          resetCopyTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled {
              copiedDiagnostics = false
            }
          }
        }
      }
      .padding(.vertical, 10)
    }
  }

  private var versionSubtitle: String {
    let version = model.updateChecker.currentVersion
    guard let checkedAt = model.updateChecker.lastCheckedAt else {
      return version
    }
    let formatter = DateFormatter()
    formatter.doesRelativeDateFormatting = true
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    let time = formatter.string(from: checkedAt)
    return String(localized: "\(version) · 上次檢查：\(time)")
  }
}
