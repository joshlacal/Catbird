import AVFoundation
import Foundation
import Testing

@testable import Catbird

@MainActor
@Suite("Composer audio playback controls")
struct ComposerAudioPlaybackControlTests {
  @Test("Pausing preserves progress and resuming continues from the paused position")
  func pausePreservesPositionAndResumeContinues() throws {
    let session = Session()
    let player = Player(duration: 42)
    let preview = AudioPlaybackService(audioSession: session, makePlayer: { _ in player })
    defer { preview.stop() }

    try preview.play(url: URL(fileURLWithPath: "/tmp/synthetic-preview.m4a"))
    player.currentTime = 14
    preview.pause()

    #expect(!preview.isPlaying)
    #expect(preview.progress == 14)
    #expect(player.pauses == 1)
    #expect(player.stops == 0)
    #expect(session.owners.count == 1)

    try preview.resume()
    #expect(preview.isPlaying)
    #expect(preview.progress == 14)
    #expect(player.currentTime == 14)
    #expect(player.starts == 2)
  }

  @Test("Seeking updates position immediately while playing and while paused")
  func seekUpdatesPositionWhilePlayingAndPaused() throws {
    let session = Session()
    let player = Player(duration: 42)
    let preview = AudioPlaybackService(audioSession: session, makePlayer: { _ in player })
    defer { preview.stop() }

    try preview.play(url: URL(fileURLWithPath: "/tmp/synthetic-preview.m4a"))
    preview.seek(to: 18)
    #expect(preview.isPlaying)
    #expect(preview.progress == 18)
    #expect(player.currentTime == 18)

    preview.pause()
    preview.seek(to: 9)
    #expect(!preview.isPlaying)
    #expect(preview.progress == 9)
    #expect(player.currentTime == 9)

    try preview.resume()
    #expect(preview.isPlaying)
    #expect(player.currentTime == 9)
  }

  @Test("Seeking clamps out-of-range and non-finite timestamps to [0, duration]")
  func seekClampsBoundsToDurationAndNonFinite() throws {
    let session = Session()
    let player = Player(duration: 42)
    let preview = AudioPlaybackService(audioSession: session, makePlayer: { _ in player })
    defer { preview.stop() }

    try preview.play(url: URL(fileURLWithPath: "/tmp/synthetic-preview.m4a"))

    preview.seek(to: -10)
    #expect(preview.progress == 0)
    #expect(player.currentTime == 0)

    preview.seek(to: 120)
    #expect(preview.progress == 42)
    #expect(player.currentTime == 42)

    preview.seek(to: .nan)
    #expect(preview.progress == 0)
    #expect(player.currentTime == 0)

    preview.seek(to: .infinity)
    #expect(preview.progress == 0)
    #expect(player.currentTime == 0)

    preview.seek(to: -.infinity)
    #expect(preview.progress == 0)
    #expect(player.currentTime == 0)
  }

  @Test("Teardown after pause and seek releases the audio session cleanly")
  func teardownAfterPauseAndSeekReleasesSessionCleanly() throws {
    let session = Session()
    let other = UUID()
    session.owners.insert(other)
    let player = Player(duration: 42)
    var preview: AudioPlaybackService? = AudioPlaybackService(audioSession: session, makePlayer: { _ in player })

    try preview?.play(url: URL(fileURLWithPath: "/tmp/synthetic-preview.m4a"))
    preview?.seek(to: 14)
    preview?.pause()
    #expect(preview?.progress == 14)
    #expect(session.owners.count == 2)

    preview = nil
    #expect(session.owners == [other])
    #expect(session.releases.count == 1)
    #expect(player.stops == 1)
  }

  @MainActor
  private final class Player: ComposerAudioPreviewPlayer {
    weak var delegate: (any AVAudioPlayerDelegate)?
    var currentTime: TimeInterval = 0
    var duration: TimeInterval
    var canPrepare = true
    var canPlay = true
    var starts = 0
    var pauses = 0
    var stops = 0

    init(duration: TimeInterval = 30) {
      self.duration = duration
    }

    func prepareToPlay() -> Bool { canPrepare }
    func play() -> Bool {
      starts += 1
      return canPlay
    }
    func pause() { pauses += 1 }
    func stop() { stops += 1 }
  }

  private final class Session: ImmediatePlaybackAudioSession {
    var owners: Set<UUID> = []
    var releases: [UUID] = []
    func acquireVideoPlayback(owner: UUID) { owners.insert(owner) }
    func acquireImmediatePlayback(owner: UUID) throws { owners.insert(owner) }
    func releaseVideoPlayback(owner: UUID) {
      releases.append(owner)
      owners.remove(owner)
    }
  }
}
