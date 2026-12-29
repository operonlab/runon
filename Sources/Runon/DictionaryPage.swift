import RunonCore
import SwiftUI

struct DictionaryPage: View {
  @Bindable var model: SettingsModel
  let undoManager: UndoManager

  @State private var query = ""
  @State private var selectedCanonical: String?

  private var filteredGroups: [DictionaryGroup] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return model.dictionaryGroups }
    let needle = trimmed.lowercased()
    return model.dictionaryGroups.filter { group in
      group.canonical.lowercased().contains(needle)
        || group.entries.contains { $0.variant.lowercased().contains(needle) }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("字典")
        .font(.system(size: 23, weight: .bold))
        .padding(.bottom, 14)

      HStack(spacing: 10) {
        TextField(String(localized: "搜尋"), text: $query)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel(String(localized: "搜尋字典"))
        Button("加一個詞") {
          model.openAddDictionary()
        }
        .buttonStyle(.borderedProminent)
      }
      .padding(.bottom, 12)

      if let error = model.dictionaryError {
        Text(error)
          .font(.system(size: 12))
          .foregroundStyle(.red)
          .padding(.horizontal, 6)
          .padding(.bottom, 8)
      }

      if filteredGroups.isEmpty {
        SettingsCard {
          HStack {
            Text(query.isEmpty ? String(localized: "字典還是空的") : String(localized: "找不到符合的詞"))
              .font(.system(size: 13))
              .foregroundStyle(.secondary)
            Spacer()
          }
          .padding(.vertical, 16)
        }
        Spacer(minLength: 0)
      } else {
        List(selection: $selectedCanonical) {
          ForEach(filteredGroups) { group in
            row(for: group)
              .tag(group.canonical)
              .listRowInsets(EdgeInsets(top: 0, leading: 15, bottom: 0, trailing: 15))
              // An opaque row hides the system's own selection, and Delete acts on the selected one.
              .listRowBackground(
                selectedCanonical == group.canonical
                  ? Color.accentColor.opacity(0.28) : Color(nsColor: .controlBackgroundColor))
              .listRowSeparator(.visible)
          }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
        )
        .onDeleteCommand {
          guard let selectedCanonical,
            let group = model.dictionaryGroups.first(where: { $0.canonical == selectedCanonical })
          else { return }
          model.deleteGroup(group, undoManager: undoManager)
          self.selectedCanonical = nil
        }
      }

      Text("點一下詞可以改，左滑或按 Delete 刪除，刪錯可以 ⌘Z。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.top, 10)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func row(for group: DictionaryGroup) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: group.canonical)
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(group.isEnabled ? Color.primary : Color.secondary)
        Text(summaryText(for: group))
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
      Spacer()
      Toggle(
        isOn: Binding(
          get: { group.isEnabled },
          set: { model.setGroupEnabled($0, for: group) }
        )
      ) { EmptyView() }
      .toggleStyle(.switch)
      .labelsHidden()
      .accessibilityLabel(String(localized: "啟用 \(group.canonical)"))
    }
    .padding(.vertical, 10)
    .contentShape(Rectangle())
    .onTapGesture {
      selectedCanonical = group.canonical
      model.openEditDictionary(group)
    }
    .contextMenu {
      Button("編輯") {
        model.openEditDictionary(group)
      }
      Divider()
      Button("刪除", role: .destructive) {
        model.deleteGroup(group, undoManager: undoManager)
      }
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
      Button("刪除", role: .destructive) {
        model.deleteGroup(group, undoManager: undoManager)
      }
    }
  }

  private func summaryText(for group: DictionaryGroup) -> String {
    let separator = String(localized: "、")
    switch group.modeSummary {
    case .canonicalOnly:
      return String(localized: "只寫了正確的詞，聽錯時靠發音校正")
    case .autoOnly:
      let list = group.autoVariants.map(\.variant).joined(separator: separator)
      return String(localized: "聽成 \(list) → 直接換")
    case .suggestOnly:
      let list = group.suggestVariants.map(\.variant).joined(separator: separator)
      return String(localized: "聽成 \(list) → 只提示")
    case .mixed:
      let autoList = group.autoVariants.map(\.variant).joined(separator: separator)
      let suggestList = group.suggestVariants.map(\.variant).joined(separator: separator)
      return String(localized: "直接換：\(autoList) · 只提示：\(suggestList)")
    }
  }
}

struct DictionaryEditorSheet: View {
  @Bindable var model: SettingsModel
  @State private var draft: DictionaryEditorDraft
  @FocusState private var canonicalFocused: Bool

  init(model: SettingsModel, initial: DictionaryEditorDraft) {
    self.model = model
    _draft = State(initialValue: initial)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(draft.isNew ? String(localized: "加一個詞") : String(localized: "編輯詞條"))
        .font(.title3.weight(.semibold))

      VStack(alignment: .leading, spacing: 4) {
        Text("正確的詞")
          .font(.caption)
          .foregroundStyle(.secondary)
        TextField(String(localized: "例如 Kubernetes"), text: $draft.canonical)
          .textFieldStyle(.roundedBorder)
          .focused($canonicalFocused)
          .accessibilityLabel(String(localized: "正確的詞"))
      }

      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("聽錯的寫法（可不填）")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button {
            draft.variants.append(.init(text: "", mode: .auto))
          } label: {
            Label(String(localized: "新增寫法"), systemImage: "plus")
          }
          .controlSize(.small)
        }

        if draft.variants.isEmpty {
          Text("不填寫法時，只會記住正確的詞供辨識與發音校正。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
        } else {
          ForEach($draft.variants) { $row in
            HStack(spacing: 8) {
              TextField(String(localized: "聽錯的寫法"), text: $row.text)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(String(localized: "聽錯的寫法"))
              Picker(String(localized: "模式"), selection: $row.mode) {
                Text("直接換").tag(DictionaryEntry.Mode.auto)
                Text("只提示").tag(DictionaryEntry.Mode.suggest)
              }
              .labelsHidden()
              .frame(width: 96)
              .accessibilityLabel(String(localized: "處理方式"))
              Button {
                draft.variants.removeAll { $0.id == row.id }
              } label: {
                Image(systemName: "minus.circle")
              }
              .buttonStyle(.borderless)
              .accessibilityLabel(String(localized: "移除這個寫法"))
            }
          }
        }
      }

      if let error = model.dictionaryError {
        Text(error)
          .font(.caption)
          .foregroundStyle(.red)
      }

      HStack {
        Spacer()
        Button("取消") {
          model.dictionaryError = nil
          model.editingGroup = nil
        }
        .keyboardShortcut(.cancelAction)
        Button("儲存") {
          if model.saveDraft(draft) {
            model.editingGroup = nil
          }
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 440)
    .onAppear {
      if draft.focusCanonical {
        canonicalFocused = true
      }
    }
  }
}
