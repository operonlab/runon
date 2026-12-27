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
  init(_ folder: URL) { self.folder = folder }

  // needed: some speech in the window has not been delivered as text yet.
  func append(_ block: AVReadOnlyAudioPCMBuffer, needed: Bool) throws {
    if file?.processingFormat != block.format {
      retire()
      number += 1
      let url = folder.appending(path: String(format: "%08d.caf", number))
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
  // One file out of the pieces, so that words cut at a piece boundary stay whole.
  public static func join(_ folder: URL) throws -> URL? {
    let pieces = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "caf" && $0.lastPathComponent != "joined.caf" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
    let target = folder.appending(path: "joined.caf")
    var out: AVAudioFile?
    for piece in pieces {
      // The last piece of a crash may be unreadable; the others still count.
      guard let file = try? AVAudioFile(forReading: piece), file.length > 0,
        let block = AVAudioPCMBuffer(
          pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
        (try? file.read(into: block)) != nil
      else { continue }
      if out == nil {
        out = try AVAudioFile(
          forWriting: target, settings: block.format.settings,
          commonFormat: block.format.commonFormat, interleaved: block.format.isInterleaved)
      }
      if out?.processingFormat == block.format { try out?.write(from: block) }
    }
    guard let out else { return nil }
    out.close()
    return target
  }
}
