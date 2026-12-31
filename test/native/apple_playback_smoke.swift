// Run on a Mac without a simulator or network connection:
// swiftc native/apple_player/NativePlayback.swift test/native/apple_playback_smoke.swift \
//   -o /tmp/mirushin-playback-check && /tmp/mirushin-playback-check
import AVFoundation

@main
struct ApplePlaybackSmoke {
  static func main() {
    // MPV hands AVPlayer a loopback URL even when the upstream is remote HLS.
    let url = URL(string: "http://127.0.0.1:1/playlist.m3u8")!
    let (item, player) = makeNativePlayer(url: url, headers: [:], volume: 0)
    precondition(player.currentItem === item)
    precondition(item.preferredForwardBufferDuration == 0)
    precondition(player.automaticallyWaitsToMinimizeStalling)
    precondition(player.isMuted)

    var progress = NativePlaybackProgress(positionMs: 8000, wasPlaying: true, now: 0)
    precondition(!progress.stalled(at: 0, seeking: true, ready: true, paused: true, now: 1))
    precondition(progress.positionMs == 8000)
    precondition(progress.shouldResumeAfterFailure(paused: true))

    progress.finishHandoff(now: 1)
    // An opening skip can finish before the first post-handoff sample.
    for tick in 2...20 {
      let position = 28000 + Double(tick - 2) * 2000
      precondition(!progress.stalled(
        at: position, seeking: false, ready: true, paused: false, now: Double(tick)
      ))
      precondition(progress.positionMs == position)
    }
    precondition(!progress.shouldResumeAfterFailure(paused: true))

    // A deliberate pause is unlimited. Waiting with no progress still times out.
    precondition(!progress.stalled(at: 64000, seeking: false, ready: true, paused: true, now: 60))
    precondition(!progress.stalled(at: .nan, seeking: false, ready: true, paused: false, now: 74))
    precondition(progress.stalled(at: 64000, seeking: false, ready: true, paused: false, now: 75))
    precondition(progress.positionMs == 64000)

    var earlyPause = NativePlaybackProgress(positionMs: 8000, wasPlaying: true, now: 0)
    earlyPause.finishHandoff(now: 1)
    precondition(!earlyPause.stalled(at: 8000, seeking: false, ready: true, paused: true, now: 17))
    precondition(!earlyPause.shouldResumeAfterFailure(paused: true))

    var paused = NativePlaybackProgress(positionMs: 8000, wasPlaying: false, now: 0)
    paused.finishHandoff(now: 1)
    precondition(!paused.stalled(at: 8000, seeking: false, ready: true, paused: true, now: 20))
    precondition(!paused.shouldResumeAfterFailure(paused: true))
    var stuck = NativePlaybackProgress(positionMs: 8000, wasPlaying: true, now: 0)
    precondition(stuck.stalled(at: 0, seeking: false, ready: true, paused: true, now: 15))
    precondition(stuck.positionMs == 8000)
  }
}
