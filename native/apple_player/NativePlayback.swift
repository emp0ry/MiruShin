import AVFoundation

/// Both system players receive either the remote stream or a local proxy URL.
/// Leave the forward buffer adaptive even on loopback. With a two-second target
/// AVPlayer can wait until the last two seconds to request a full HLS segment.
func makeNativePlayer(
  url: URL, headers: [String: String]?, volume: Float
) -> (AVPlayerItem, AVPlayer) {
  let options: [String: Any]? = headers.flatMap {
    $0.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": $0]
  }
  let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
  let player = AVPlayer(playerItem: item)
  player.automaticallyWaitsToMinimizeStalling = true
  player.volume = volume
  player.isMuted = volume <= 0
  return (item, player)
}

/// The handoff position remains authoritative until the initial seek finishes.
/// Once it does, count any real movement, including a skip on the first tick.
struct NativePlaybackProgress {
  private(set) var positionMs: Double
  private var lastAdvance: TimeInterval
  private var handedOff = false
  private let wasPlaying: Bool

  init(positionMs: Double, wasPlaying: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    self.positionMs = positionMs
    self.wasPlaying = wasPlaying
    lastAdvance = now
  }

  // Until the initial seek and rate request, a paused player is expected.
  // After that, even a pause before the first frame is a user decision.
  mutating func finishHandoff(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    handedOff = true
    lastAdvance = now
  }

  func shouldResumeAfterFailure(paused: Bool) -> Bool {
    handedOff ? !paused : wasPlaying
  }

  mutating func stalled(
    at currentMs: Double, seeking: Bool, ready: Bool, paused: Bool,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> Bool {
    if handedOff && !seeking && currentMs.isFinite && abs(currentMs - positionMs) >= 250 {
      positionMs = currentMs
      lastAdvance = now
    }
    if handedOff && ready && !seeking && paused {
      lastAdvance = now
    }
    return now - lastAdvance >= 15
  }
}
