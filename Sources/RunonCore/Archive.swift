import AVFoundation

// A sliding window of audio on disk, only there to survive a crash: five-second files, and
// whatever has already become delivered text is deleted as the window moves on.
// Owned solely by the serial recording task.
final class Archive {
  static let kept = 2
  private let folder: URL
  private var file: AVAudioFile?
  private var closed: [URL] = []
  private var number = 0
  private var language = ""
  init(_ folder: URL) { self.folder = folder }

  // needed: some speech in the window has not been delivered as text yet.
  func append(_ block: AVReadOnlyAudioPCMBuffer, needed: Bool, language: String) throws {
    if file?.processingFormat != block.format || language != self.language {
      retire()
      number += 1
      self.language = language
      let url = folder.appending(path: String(format: "%08d_%@.caf", number, language))
      try ensureParent(url)
      file = try AVAudioFile(
        forWriting: url, settings: block.format.settings,
        commonFormat: block.format.commonFormat, interleaved: block.format.isInterleaved)
    }
    try file?.write(from: block)
    if let current = file, Double(current.length) >= block.format.sampleRate * 5 { retire() }
    if !needed {
      while closed.count > Self.kept { try FileManager.default.removeItem(at: closed.removeFirst()) }
    }
  }
  private func retire() {
    guard let current = file else { return }
    current.close()
    closed.append(current.url)
    file = nil
  }
  func close() { retire() }
}

public enum Leftover {
  public static let home = voiceHome.appending(path: "Audio")
  // Recordings of runs that never ended properly, oldest first.
  public static func folders(in home: URL = Leftover.home) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: home.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(
      at: home, includingPropertiesForKeys: [.contentModificationDateKey]
    ).filter(\.hasDirectoryPath).sorted {
      let dates = try? [$0, $1].map {
        try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
          ?? .distantPast
      }
      return (dates?[0] ?? .distantPast) < (dates?[1] ?? .distantPast)
    }
  }
  // One file for each stretch in one language, so that words cut at a piece boundary stay whole.
  public static func join(_ folder: URL) throws -> [(audio: URL, language: String)] {
    let pieces = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "caf" && !$0.lastPathComponent.hasPrefix("joined") }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
    var joined: [(audio: URL, language: String)] = []
    var out: AVAudioFile?
    for piece in pieces {
      // The last piece of a crash may be unreadable; the others still count.
      guard let file = try? AVAudioFile(forReading: piece), file.length > 0 else { continue }
      let format = file.processingFormat
      let language = String(
        piece.deletingPathExtension().lastPathComponent.split(separator: "_").dropFirst().first ?? "")
      if out?.processingFormat != format || joined.last?.language != language {
        out?.close()
        let target = folder.appending(path: "joined\(joined.count).caf")
        joined.append((target, language))
        out = try AVAudioFile(
          forWriting: target, settings: format.settings, commonFormat: format.commonFormat,
          interleaved: format.isInterleaved)
      }
      // One read may stop short of the end.
      while file.framePosition < file.length,
        let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384),
        (try? file.read(into: block)) != nil, block.frameLength > 0
      {
        try out?.write(from: block)
      }
    }
    out?.close()
    return joined
  }
}
