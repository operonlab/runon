import RunonCore
import SwiftUI

struct DictationPage: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Text("聽寫")
      .font(.system(size: 23, weight: .bold))
      .padding(.bottom, 14)

    SettingsCard {
      languageRow(
        title: String(localized: "聽寫語言"),
        subtitle: nil,
        isPrimary: true
      )
      Divider()
      languageRow(
        title: String(localized: "快速切換的另一種"),
        subtitle: String(localized: "按快捷鍵在兩種之間換"),
        isPrimary: false
      )
    }

    SettingsSectionHeader(String(localized: "快捷鍵"))
    SettingsCard {
      hotKeyRow(title: String(localized: "開始／停止"), isToggle: true)
      Divider()
      hotKeyRow(title: String(localized: "換語言"), isToggle: false)
    }
    if let error = model.hotKeyError {
      Text(error)
        .font(.system(size: 12))
        .foregroundStyle(.red)
        .padding(.horizontal, 6)
        .padding(.top, 6)
    }

    SettingsSectionHeader(String(localized: "校正"))
    SettingsCard {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("沒教過的錯字也校正")
            .font(.system(size: 14, weight: .medium))
          Text("拿字典裡正確的詞比發音，只在這台 Mac 上處理")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        Spacer()
        Toggle(
          isOn: Binding(
            get: { model.soundFixEnabled },
            set: { model.onToggleSoundFix($0) }
          )
        ) { EmptyView() }
        .toggleStyle(.switch)
        .labelsHidden()
        .disabled({
          if case .available = model.soundFixStatus { return false }
          return true
        }())
        .accessibilityLabel(String(localized: "沒教過的錯字也校正"))
      }
      .padding(.vertical, 10)

      Divider()
      soundFixStatusRow

      if !model.ignoredWords.isEmpty {
        Divider()
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text("不再改的字")
                .font(.system(size: 14, weight: .medium))
              Text("按 ✕ 就恢復校正")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            Spacer()
          }
          FlowLayout(spacing: 6) {
            ForEach(model.ignoredWords, id: \.self) { word in
              Button {
                model.onRemoveIgnored(word)
              } label: {
                HStack(spacing: 4) {
                  Text(verbatim: word)
                  Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 12))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
              .accessibilityLabel(String(localized: "恢復校正 \(word)"))
            }
          }
        }
        .padding(.vertical, 10)
      }
    }
  }

  private func languageRow(title: String, subtitle: String?, isPrimary: Bool) -> some View {
    let choice = model.choice
    let chosen: Locale? = isPrimary ? choice.chosenPrimary : choice.second
    let except: Locale? = isPrimary ? nil : choice.primary
    let sections = choice.sections(chosen: chosen, except: except)
    let selection = Binding<String>(
      get: {
        if isPrimary {
          return choice.selectedPrimaryID ?? ""
        }
        return choice.second.map(Languages.id) ?? ""
      },
      set: { newID in
        let locale = newID.isEmpty ? nil : choice.locale(for: newID)
        if isPrimary {
          model.onSelectPrimaryLanguage(locale)
        } else {
          model.onSelectSecondLanguage(locale)
        }
      }
    )

    return HStack(spacing: 12) {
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
      Picker(title, selection: selection) {
        if isPrimary {
          Text(String(localized: "自動（\(choice.name(choice.automatic))）")).tag("")
        } else {
          Text("無").tag("")
        }
        if !sections.installed.isEmpty {
          Section(String(localized: "已經在這台 Mac 上")) {
            ForEach(sections.installed, id: \.self) { locale in
              Text(choice.name(locale)).tag(Languages.id(locale))
            }
          }
        }
        if !sections.suggested.isEmpty {
          Section(String(localized: "第一次使用要下載")) {
            ForEach(sections.suggested, id: \.self) { locale in
              Text("\(choice.name(locale))  ↓").tag(Languages.id(locale))
            }
          }
        }
        if !sections.others.isEmpty {
          Section(String(localized: "其餘語言")) {
            ForEach(sections.others, id: \.self) { locale in
              Text("\(choice.name(locale))  ↓").tag(Languages.id(locale))
            }
          }
        }
      }
      .labelsHidden()
      .frame(width: 200, alignment: .trailing)
      .accessibilityLabel(title)
    }
    .padding(.vertical, 10)
  }

  private func hotKeyRow(title: String, isToggle: Bool) -> some View {
    let current = isToggle ? model.toggleKey : model.switchKey
    let other = isToggle ? model.switchKey : model.toggleKey
    return HStack(spacing: 12) {
      Text(title)
        .font(.system(size: 14, weight: .medium))
        .fixedSize(horizontal: false, vertical: true)
      Spacer()
      Picker(
        title,
        selection: Binding(
          get: { current },
          set: { model.changeHotKey(isToggle: isToggle, letter: $0) }
        )
      ) {
        ForEach(HotKeyPolicy.allowedLetters, id: \.self) { letter in
          Text(HotKeyPolicy.formatLabel(letter))
            .tag(letter)
            .disabled(!HotKeyPolicy.canPick(letter, other: other))
        }
      }
      .labelsHidden()
      .frame(width: 200, alignment: .trailing)
      .accessibilityLabel(title)
    }
    .padding(.vertical, 10)
  }

  @ViewBuilder
  private var soundFixStatusRow: some View {
    switch model.soundFixStatus {
    case .available(let path, let version):
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: "phonofix \(version)")
            .font(.system(size: 14, weight: .medium))
          Text(verbatim: path)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        Spacer()
        StatusPill(title: String(localized: "可以用"), color: .green)
      }
      .padding(.vertical, 10)

    case .missing:
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("尚未安裝 phonofix")
            .font(.system(size: 14, weight: .medium))
          Spacer()
          StatusPill(title: String(localized: "未安裝"), color: .orange)
        }
        CopyableCommand(command: "brew install operonlab/tap/phonofix")
      }
      .padding(.vertical, 10)

    case .outdated(let path, let version):
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "phonofix \(version) 版本太舊"))
              .font(.system(size: 14, weight: .medium))
            Text(verbatim: path)
              .font(.system(size: 12, design: .monospaced))
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          Spacer()
          StatusPill(title: String(localized: "要更新"), color: .orange)
        }
        CopyableCommand(command: "brew upgrade operonlab/tap/phonofix")
      }
      .padding(.vertical, 10)
    }
  }
}

struct FlowLayout: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let maxWidth = proposal.width ?? .infinity
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > maxWidth {
        x = 0
        y += rowHeight + spacing
        rowHeight = 0
      }
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
    return CGSize(width: proposal.width ?? x, height: y + rowHeight)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var x = bounds.minX
    var y = bounds.minY
    var rowHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > bounds.minX && x + size.width > bounds.maxX {
        x = bounds.minX
        y += rowHeight + spacing
        rowHeight = 0
      }
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
  }
}
