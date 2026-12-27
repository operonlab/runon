import AppKit

@MainActor public protocol OutputTarget {
  func send(_ text: String) throws
}

// Whether text may be pasted where the keyboard focus is.
public enum TypingPlace {
  // Pasting text here does something else or nothing. Tables and cells are missing on purpose:
  // spreadsheets take text there. So are windows, groups and web pages: terminals and many other apps
  // say no more than that about a place that does take text.
  private static let others: Set<String> = [
    "AXList", "AXOutline", "AXBrowser", "AXButton", "AXLink", "AXImage", "AXCheckBox",
    "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSlider",
  ]
  public static func accepts(role: String?, editable: Bool, app: String?) -> Bool {
    if editable || ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) { return true }
    // The Finder turns pasted text into a file.
    if app == "com.apple.finder" { return false }
    return role.map { !others.contains($0) } ?? true
  }
}

public struct ClipboardTarget: OutputTarget {
  public init() {}
  public func send(_ text: String) throws {
    NSPasteboard.general.clearContents()
    guard NSPasteboard.general.setString(text, forType: .string) else {
      throw VoiceError(String(localized: "寫入剪貼簿失敗"))
    }
  }
}

public struct TmuxPaneTarget: OutputTarget {
  private let pane: String
  private let prefix: [String]
  private let executable: URL
  var socketDirectory: String?

  private static var places: [String] {
    (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
      .filter { $0.hasPrefix("/") }.map { String($0) + "/tmux" } + [
        "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux",
      ]
  }
  private static func find(_ places: [String]) -> String? {
    places.first(where: FileManager.default.isExecutableFile)
  }
  public static var isAvailable: Bool { find(places) != nil }

  public init(pane: String, socket: String? = nil, path: String? = nil) throws {
    guard let binary = Self.find(path.map { [$0] } ?? Self.places)
    else {
      throw VoiceError(String(localized: "找不到 tmux，請確認執行檔路徑"))
    }
    executable = URL(filePath: binary)
    self.pane = pane
    prefix = socket.map { ["-L", $0, "-f", "/dev/null"] } ?? []
  }

  func run(_ args: [String], input: Data? = nil) throws -> String {
    let p = Process()
    let output = Pipe()
    let stdin = Pipe()
    p.executableURL = executable
    p.arguments = prefix + args
    if let socketDirectory {
      var env = ProcessInfo.processInfo.environment
      env["TMUX"] = nil
      env["TMUX_TMPDIR"] = socketDirectory
      p.environment = env
    }
    p.standardOutput = output
    p.standardError = output
    p.standardInput = stdin
    try p.run()
    defer { try? stdin.fileHandleForWriting.close() }
    if let input { try stdin.fileHandleForWriting.write(contentsOf: input) }
    try stdin.fileHandleForWriting.close()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let response = String(decoding: data, as: UTF8.self)
    guard p.terminationStatus == 0 else {
      throw VoiceError("tmux (\(p.terminationStatus)) \(response)")
    }
    return response
  }
  public static func panes() throws -> [String] {
    try Self(pane: "").run([
      "list-panes", "-a", "-F",
      "#{pane_id} #{session_name}:#{window_index}.#{pane_index} #{pane_current_command}",
    ])
    .split(separator: "\n").map(String.init)
  }
  public func send(_ text: String) throws {
    guard pane.wholeMatch(of: /%[0-9]+/) != nil else { throw VoiceError(String(localized: "請選擇 pane")) }
    var body = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
      of: "\r", with: "\n")
    while body.last?.isNewline == true { body.removeLast() }
    guard !body.isEmpty,
      !body.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\n" && $0 != "\t" })
    else {
      throw VoiceError(String(localized: "文字為空或含控制字元"))
    }
    if body.contains("\n") || body.contains("\t") {
      let flag = try run(["display-message", "-p", "-t", pane, "#{bracket_paste_flag}"])
      guard flag == "1\n" else { throw VoiceError(String(localized: "目標未開啟 bracketed paste，已取消多行貼上")) }
    }
    let name = "voice-" + UUID().uuidString
    _ = try run(["load-buffer", "-b", name, "-"], input: Data(body.utf8))
    do { _ = try run(["paste-buffer", "-p", "-r", "-d", "-b", name, "-t", pane]) } catch {
      _ = try? run(["delete-buffer", "-b", name])
      throw error
    }
  }
}
