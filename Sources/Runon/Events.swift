import Foundation
import RunonCore

struct EventLog {
  static let url = URL.homeDirectory.appending(path: "Library/Logs/Runon/events.log")
  private let handle: FileHandle
  init() throws {
    let url = Self.url
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: url.path) {
      try Data().write(to: url, options: .withoutOverwriting)
    }
    handle = try FileHandle(forWritingTo: url)
    try handle.seekToEnd()
  }
  func write(_ kind: String, _ detail: String = "-") throws {
    try handle.write(contentsOf: Data("\(Date().timeIntervalSince1970)\t\(kind)\t\(detail)\n".utf8))
  }

  static func report(_ file: URL) throws {
    var start: Double?
    var requested: Double?
    var last = 0.0
    var switches = 0
    var gaps = 0
    func printSession(_ end: Double, _ reason: String) {
      guard let start else { return }
      let date = Date(timeIntervalSince1970: start).ISO8601Format()
      print(
        "\(date)  \(Int(max(0,(requested ?? end)-start)))s  app switches \(switches)  outages \(gaps)  stopped: \(reason)"
      )
    }
    for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
      let columns = line.split(separator: "\t")
      guard columns.count == 3, let time = Double(columns[0]) else { continue }
      switch columns[1] {
      case "start":
        printSession(last, "no end recorded (at least this long)")
        requested = nil
        start = time
        switches = 0
        gaps = 0
      case "app": switches += 1
      case "stalled": gaps += 1
      case "stopRequested": requested = time
      case "stop":
        printSession(time, String(columns[2]))
        start = nil
      default: break
      }
      last = time
    }
    printSession(last, "still running or crashed (at least this long)")
  }
}
