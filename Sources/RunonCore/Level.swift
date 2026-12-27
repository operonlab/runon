import AVFAudio

// How long it has been quiet, judged against the background noise of the room.
struct Level {
  private(set) var silence: Duration = .zero
  private var floor: Float = 0.01

  mutating func hear(_ audio: AVAudioPCMBuffer) {
    let seconds = Double(audio.frameLength) / audio.format.sampleRate
    guard seconds > 0, let loudness = Self.loudness(audio) else { return }
    // Falls at once, rises tenfold in about fifteen seconds.
    floor = max(0.0005, min(loudness, floor * Float(pow(10, seconds / 15))))
    silence = loudness < max(0.002, floor * 3) ? silence + .seconds(seconds) : .zero
  }
  private static func loudness(_ audio: AVAudioPCMBuffer) -> Float? {
    let count = Int(audio.frameLength)
    guard count > 0 else { return nil }
    var sum: Float = 0
    if let samples = audio.floatChannelData?[0] {
      for i in 0..<count { sum += samples[i * audio.stride] * samples[i * audio.stride] }
    } else if let samples = audio.int16ChannelData?[0] {
      for i in 0..<count {
        let value = Float(samples[i * audio.stride]) / 32768
        sum += value * value
      }
    } else {
      return nil
    }
    return (sum / Float(count)).squareRoot()
  }
}
