import AppKit
import RunonCore
import SwiftUI

struct OverviewPage: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Text("總覽")
      .font(.system(size: 23, weight: .bold))
      .padding(.bottom, 14)

    SettingsCard {
      HStack(spacing: 13) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable()
          .frame(width: 42, height: 42)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text("語音輸入")
            .font(.system(size: 14, weight: .medium))
          HStack(spacing: 6) {
            StatusDot(status: model.status)
            Text("\(model.status.shortLabel) · \(model.status.detailLabel)")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
          if let warning = model.warningText {
            Text(warning)
              .font(.system(size: 12))
              .foregroundStyle(.orange)
              .lineLimit(2)
          }
        }
        Spacer()
        Toggle(
          isOn: Binding(
            get: { model.isRunning },
            set: { _ in model.onToggleRecording() }
          )
        ) { EmptyView() }
        .toggleStyle(.switch)
        .labelsHidden()
        .accessibilityLabel(String(localized: "收音開關"))
      }
      .padding(.vertical, 10)
    }

    SettingsSectionHeader(String(localized: "權限"))
    SettingsCard {
      permissionRow(
        title: String(localized: "麥克風"),
        subtitle: nil,
        granted: model.micAuthorized,
        action: model.onRequestMicPermission
      )
      Divider()
      permissionRow(
        title: String(localized: "輔助使用"),
        subtitle: String(localized: "把字打進其他 app 要用到"),
        granted: model.accessibilityTrusted,
        action: model.onRequestAccessibility
      )
    }

    SettingsSectionHeader(String(localized: "剛才依發音改的字"))
    SettingsCard {
      if model.recentChanges.isEmpty {
        HStack {
          Text("還沒有依發音改過的字")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
          Spacer()
        }
        .padding(.vertical, 14)
      } else {
        ForEach(Array(model.recentChanges.prefix(3).enumerated()), id: \.offset) { index, change in
          if index > 0 { Divider() }
          HStack(spacing: 12) {
            HStack(spacing: 4) {
              Text(verbatim: change.original)
                .font(.system(size: 13, design: .monospaced))
              Text("→")
              Text(verbatim: change.replacement)
                .font(.system(size: 13, weight: .medium))
            }
            Spacer()
            Button("別再改這個") {
              model.onIgnoreChange(change.original)
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel(String(localized: "別再改這個：\(change.original)"))
          }
          .padding(.vertical, 10)
        }
      }
    }

    SettingsSectionHeader(String(localized: "草稿"))
    SettingsCard {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("沒送出的字")
            .font(.system(size: 14, weight: .medium))
          Text("打不進去的字會留在這裡")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("打開草稿視窗") {
          model.onClearWarning()
          model.onOpenDraft()
        }
      }
      .padding(.vertical, 10)
    }
  }

  private func permissionRow(
    title: String,
    subtitle: String?,
    granted: Bool,
    action: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.system(size: 14, weight: .medium))
        if let subtitle {
          Text(subtitle)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      if granted {
        StatusPill(title: String(localized: "已允許"), color: .green)
      } else {
        Button("去開啟") { action() }
          .controlSize(.small)
      }
    }
    .padding(.vertical, 10)
  }
}
