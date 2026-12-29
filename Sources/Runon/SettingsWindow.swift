import AppKit
import RunonCore
import SwiftUI

@MainActor final class SettingsWindowController: NSWindowController, NSWindowDelegate {
  let model: SettingsModel
  private let dictionaryUndoManager = UndoManager()

  init(model: SettingsModel, forceActive: Bool = false) {
    self.model = model
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "Runon"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 760, height: 520)
    window.center()

    if forceActive {
      window.contentView = NSHostingView(
        rootView: SettingsRootView(model: model, undoManager: dictionaryUndoManager)
          .environment(\.controlActiveState, .key))
    } else {
      window.contentView = NSHostingView(
        rootView: SettingsRootView(model: model, undoManager: dictionaryUndoManager))
    }
    super.init(window: window)
    window.delegate = self
  }

  required init?(coder: NSCoder) { nil }

  func open() {
    guard let window else { return }
    model.setVisible(true)
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  func openUpdateSheet() {
    open()
    model.openUpdateSheet()
  }

  func openAddDictionary(prefilled: String) {
    model.selectedPage = .dictionary
    open()
    model.openAddDictionary(prefilled: prefilled)
  }

  func windowDidBecomeKey(_ notification: Notification) {
    model.windowBecameKey()
  }

  func windowWillClose(_ notification: Notification) {
    model.setVisible(false)
  }

  func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
    dictionaryUndoManager
  }

  /// Renders a single settings page offscreen to a PNG file (860×620) without stealing focus.
  static func renderPreview(
    page: SettingsPage,
    showUpdate: Bool,
    mode: String?,
    dark: Bool,
    outputPath: String
  ) -> Bool {
    let model = SettingsModel.preview(page: page, showUpdate: showUpdate, mode: mode)
    let controller = SettingsWindowController(model: model, forceActive: true)
    guard let window = controller.window, let contentView = window.contentView else {
      return false
    }
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let size = NSSize(width: 860, height: 620)
    window.setContentSize(size)
    window.setFrame(NSRect(x: -10000, y: -10000, width: size.width, height: size.height), display: true)
    window.orderFrontRegardless()
    contentView.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
    contentView.layoutSubtreeIfNeeded()
    window.displayIfNeeded()

    let bounds = NSRect(origin: .zero, size: size)
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size.width),
        pixelsHigh: Int(size.height),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
      )
    else {
      window.orderOut(nil)
      return false
    }
    rep.size = size
    contentView.cacheDisplay(in: bounds, to: rep)
    window.orderOut(nil)
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    let url = URL(filePath: outputPath)
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try png.write(to: url, options: .atomic)
      return true
    } catch {
      return false
    }
  }
}

struct SettingsRootView: View {
  @Bindable var model: SettingsModel
  let undoManager: UndoManager

  var body: some View {
    ZStack {
      HStack(spacing: 0) {
        sidebar
          .frame(width: 220)
          .background(Color(nsColor: .windowBackgroundColor))
        Divider()
        pageContent
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .background(Color(nsColor: .underPageBackgroundColor))
      }
      .ignoresSafeArea(.container, edges: .top)

      if model.showUpdateSheet {
        Color.black.opacity(0.45)
          .ignoresSafeArea()
          .onTapGesture { model.showUpdateSheet = false }
        UpdateSheet(model: model, checker: model.updateChecker)
          .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
              .fill(Color(nsColor: .windowBackgroundColor))
              .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
          )
      }

      if let draft = model.editingGroup {
        Color.black.opacity(0.45)
          .ignoresSafeArea()
          .onTapGesture {
            model.dictionaryError = nil
            model.editingGroup = nil
          }
        DictionaryEditorSheet(model: model, initial: draft)
          .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
              .fill(Color(nsColor: .windowBackgroundColor))
              .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
          )
      }
    }
    .frame(minWidth: 760, minHeight: 520)
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      Spacer().frame(height: 44)

      VStack(alignment: .leading, spacing: 2) {
        Text("Runon")
          .font(.system(size: 16, weight: .semibold))
        Text("語音輸入")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 14)
      .padding(.bottom, 14)

      VStack(spacing: 4) {
        ForEach(SettingsPage.allCases) { page in
          sidebarButton(for: page)
        }
      }
      .padding(.horizontal, 10)

      Spacer()

      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          StatusDot(status: model.status)
          Text(model.status.shortLabel)
            .font(.system(size: 13))
            .lineLimit(2)
            .minimumScaleFactor(0.85)
          Spacer(minLength: 4)
          Toggle(
            isOn: Binding(
              get: { model.isRunning },
              set: { _ in model.onToggleRecording() }
            )
          ) { EmptyView() }
          .toggleStyle(.switch)
          .labelsHidden()
          .controlSize(.small)
          .fixedSize()
          .accessibilityLabel(String(localized: "收音開關"))
        }

        Button {
          model.openUpdateSheet()
        } label: {
          versionLabel
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "檢查更新"))
      }
      .padding(14)
    }
  }

  private func sidebarButton(for page: SettingsPage) -> some View {
    let selected = model.selectedPage == page
    return Button {
      model.selectedPage = page
    } label: {
      HStack(spacing: 10) {
        ZStack {
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(badgeColor(for: page))
            .frame(width: 22, height: 22)
          if page == .dictionary {
            Text(verbatim: "Aa")
              .font(.system(size: 11, weight: .bold))
              .foregroundStyle(.white)
          } else {
            Image(systemName: page.symbolName)
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.white)
          }
        }
        .accessibilityHidden(true)
        Text(page.title)
          .font(.system(size: 14))
          .foregroundStyle(selected ? Color.white : Color.primary)
        Spacer()
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(selected ? Color.accentColor : Color.clear)
      )
      .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(.plain)
  }

  private func badgeColor(for page: SettingsPage) -> Color {
    switch page {
    case .overview: return .blue
    case .dictation: return .orange
    case .dictionary: return .purple
    case .advanced: return .gray
    }
  }

  @ViewBuilder
  private var versionLabel: some View {
    if let announced = model.updateChecker.announced {
      HStack(spacing: 4) {
        Text(String(localized: "版本 \(model.updateChecker.currentVersion)"))
        Text("·")
        Text(String(localized: "有新版 \(announced)"))
          .foregroundStyle(Color.accentColor)
          .underline()
      }
    } else {
      Text(String(localized: "版本 \(model.updateChecker.currentVersion)"))
    }
  }

  @ViewBuilder
  private var pageContent: some View {
    if model.selectedPage == .dictionary {
      DictionaryPage(model: model, undoManager: undoManager)
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 16)
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          switch model.selectedPage {
          case .overview: OverviewPage(model: model)
          case .dictation: DictationPage(model: model)
          case .advanced: AdvancedPage(model: model)
          case .dictionary: EmptyView()
          }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

struct SettingsCard<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    VStack(spacing: 0) {
      content
    }
    .padding(.horizontal, 15)
    .background(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Color(nsColor: .controlBackgroundColor))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
    )
  }
}

struct SettingsSectionHeader: View {
  let title: String
  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title)
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(.secondary)
      .padding(.leading, 6)
      .padding(.top, 18)
      .padding(.bottom, 8)
  }
}

struct StatusDot: View {
  let status: RunonStatusKind

  var color: Color {
    switch status {
    case .listening: return .red
    case .preparing, .downloading, .interrupted: return .orange
    case .resting, .stopped: return .gray
    }
  }

  var body: some View {
    Circle()
      .fill(color)
      .frame(width: 8, height: 8)
      .accessibilityHidden(true)
  }
}

struct StatusPill: View {
  let title: String
  let color: Color

  var body: some View {
    Text(title)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(color)
      .padding(.horizontal, 10)
      .padding(.vertical, 3)
      .background(color.opacity(0.16), in: Capsule())
  }
}
