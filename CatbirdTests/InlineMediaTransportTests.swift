import AVFoundation
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Inline media transport and live broadcast duration helpers")
struct InlineMediaTransportTests {
  @Test("LiveBroadcastDuration clamps and snaps to 15-minute increments between 15m and 6h")
  func liveBroadcastDurationClampingAndSnapping() {
    #expect(LiveBroadcastDuration.clamped(0) == 15)
    #expect(LiveBroadcastDuration.clamped(10) == 15)
    #expect(LiveBroadcastDuration.clamped(15) == 15)
    #expect(LiveBroadcastDuration.clamped(22) == 15)
    #expect(LiveBroadcastDuration.clamped(23) == 30)
    #expect(LiveBroadcastDuration.clamped(90) == 90)
    #expect(LiveBroadcastDuration.clamped(360) == 360)
    #expect(LiveBroadcastDuration.clamped(480) == 360)
  }

  @Test("LiveBroadcastDuration steps cleanly within bounds")
  func liveBroadcastDurationStepping() {
    #expect(LiveBroadcastDuration.stepped(from: 60, by: 2) == 90)
    #expect(LiveBroadcastDuration.stepped(from: 15, by: -1) == 15)
    #expect(LiveBroadcastDuration.stepped(from: 360, by: 1) == 360)
  }

  @Test("LiveBroadcastDuration maps clockwise dial radians from 12 o'clock to snapped minutes")
  func liveBroadcastDurationAngleMapping() {
    #expect(LiveBroadcastDuration.minutes(forClockwiseRadians: 0) == 360)
    #expect(LiveBroadcastDuration.minutes(forClockwiseRadians: Double.pi / 2) == 90)
    #expect(LiveBroadcastDuration.minutes(forClockwiseRadians: Double.pi) == 180)
    #expect(LiveBroadcastDuration.minutes(forClockwiseRadians: 3 * Double.pi / 2) == 270)
  }

  @Test("LiveBroadcastDuration computes expected end date")
  func liveBroadcastDurationEndDate() {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let end = LiveBroadcastDuration.endDate(from: start, durationMinutes: 90)
    #expect(end.timeIntervalSince(start) == 5400)
  }

  @Test("InlineVideoTransportHelpers enforces leading-edge swipe-back guard")
  func inlineScrubEdgeGuard() {
    #expect(!InlineVideoTransportHelpers.allowsHorizontalScrub(startX: 0))
    #expect(!InlineVideoTransportHelpers.allowsHorizontalScrub(startX: InlineVideoTransportHelpers.edgeSwipeGuardInset))
    #expect(
      InlineVideoTransportHelpers.allowsHorizontalScrub(startX: InlineVideoTransportHelpers.edgeSwipeGuardInset + 1)
    )
  }

  @Test("InlineVideoTransportHelpers formats minute-second and hour-minute-second timecodes")
  func inlineTimecodeFormatting() {
    let locale = Locale(identifier: "en_US_POSIX")
    #expect(InlineVideoTransportHelpers.formatTimecode(0, locale: locale) == "0:00")
    #expect(InlineVideoTransportHelpers.formatTimecode(18, locale: locale) == "0:18")
    #expect(InlineVideoTransportHelpers.formatTimecode(72, locale: locale) == "1:12")
    #expect(InlineVideoTransportHelpers.formatTimecode(3665, locale: locale) == "1:01:05")
    #expect(InlineVideoTransportHelpers.formatTimecode(.nan, locale: locale) == "0:00")
  }

  @MainActor
  @Test("Inline scrubbing while playing retains the selected time and resumes without a second stale seek")
  func inlineScrubWhilePlayingResumesWithoutStaleSeek() {
    let coordinator = VideoCoordinator(observeLifecycle: false)
    let model = makeHLSModel()
    let player = InlineSeekFixturePlayer()
    var scrubState = InlineVideoScrubState()
    defer { coordinator.forceUnregister(model.id) }

    coordinator.register(model, player: player)
    coordinator.forcePlayVideo(model.id)
    player.currentSeconds = 12
    #expect(model.isPlaying)
    #expect(player.timeControlStatus == .playing)

    player.seekedSeconds.removeAll()
    let playCountBeforeScrub = player.playCount

    scrubState.beginScrub(model: model, player: player)
    #expect(player.timeControlStatus == .paused)

    _ = scrubState.seek(to: 21, duration: 60, model: model, player: player, coordinator: coordinator)
    let finalTime = scrubState.endScrub(at: 34, duration: 60, model: model, player: player, coordinator: coordinator)

    #expect(finalTime == 34)
    #expect(player.seekedSeconds == [21, 34])
    #expect(player.currentTime().seconds == 34)
    #expect(coordinator.activeVideos[model.id]?.lastPlaybackTime.seconds == 34)
    #expect(model.isPlaying)
    #expect(player.timeControlStatus == .playing)
    #expect(player.playCount == playCountBeforeScrub + 1)
  }

  @MainActor
  @Test("Inline scrubbing while paused retains the selected time when Play is pressed later")
  func inlineScrubWhilePausedThenPlayResumesWithoutStaleSeek() {
    let coordinator = VideoCoordinator(observeLifecycle: false)
    let model = makeHLSModel()
    let player = InlineSeekFixturePlayer()
    var scrubState = InlineVideoScrubState()
    defer { coordinator.forceUnregister(model.id) }

    coordinator.register(model, player: player)
    coordinator.forcePlayVideo(model.id)
    player.currentSeconds = 12
    scrubState.togglePlayback(model: model, coordinator: coordinator)

    #expect(!model.isPlaying)
    #expect(coordinator.activeVideos[model.id]?.lastPlaybackTime.seconds == 12)

    player.seekedSeconds.removeAll()
    let playCountWhilePaused = player.playCount

    scrubState.beginScrub(model: model, player: player)
    _ = scrubState.seek(to: 24, duration: 60, model: model, player: player, coordinator: coordinator)
    let finalTime = scrubState.endScrub(at: 34, duration: 60, model: model, player: player, coordinator: coordinator)

    #expect(finalTime == 34)
    #expect(!model.isPlaying)
    #expect(player.timeControlStatus == .paused)
    #expect(player.playCount == playCountWhilePaused)
    #expect(player.seekedSeconds == [24, 34])
    #expect(coordinator.activeVideos[model.id]?.lastPlaybackTime.seconds == 34)

    scrubState.togglePlayback(model: model, coordinator: coordinator)

    #expect(model.isPlaying)
    #expect(player.timeControlStatus == .playing)
    #expect(player.playCount == playCountWhilePaused + 1)
    #expect(player.seekedSeconds == [24, 34])
    #expect(player.currentTime().seconds == 34)
    #expect(coordinator.activeVideos[model.id]?.lastPlaybackTime.seconds == 34)
  }

  private func makeHLSModel() -> VideoModel {
    let url = URL(fileURLWithPath: "/inline-seek-fixture/video.m3u8")
    return VideoModel(
      id: "inline-seek-\(UUID().uuidString)",
      url: url,
      type: .hlsStream(
        playlistURL: url,
        cid: CIDString(CID.fromDAGCBOR(Data("inline-seek-cid".utf8))),
        aspectRatio: nil
      ),
      aspectRatio: 16.0 / 9.0
    )
  }
}

@Suite("Inline video controls visibility and auto-hide timer")
struct InlineVideoControlsTests {
  @Test("InlineVideoControlsPolicy reveals controls on tap, pause, scrub, or VoiceOver")
  func inlineControlsVisibilityPolicy() {
    #expect(
      !InlineVideoControlsPolicy.shouldRevealControls(
        showControls: false,
        isPlaying: true,
        isScrubbing: false,
        voiceOverEnabled: false
      )
    )
    #expect(
      InlineVideoControlsPolicy.shouldRevealControls(
        showControls: true,
        isPlaying: true,
        isScrubbing: false,
        voiceOverEnabled: false
      )
    )
    #expect(
      InlineVideoControlsPolicy.shouldRevealControls(
        showControls: false,
        isPlaying: false,
        isScrubbing: false,
        voiceOverEnabled: false
      )
    )
    #expect(
      InlineVideoControlsPolicy.shouldRevealControls(
        showControls: false,
        isPlaying: true,
        isScrubbing: true,
        voiceOverEnabled: false
      )
    )
    #expect(
      InlineVideoControlsPolicy.shouldRevealControls(
        showControls: false,
        isPlaying: true,
        isScrubbing: false,
        voiceOverEnabled: true
      )
    )
  }

  @Test("InlineVideoControlsPolicy schedules auto-hide during active inline playback")
  func inlineControlsAutoHideSchedulesDuringActivePlayback() {
    #expect(InlineVideoControlsPolicy.autoHideDelay == .seconds(3))
    #expect(
      InlineVideoControlsPolicy.shouldScheduleAutoHide(
        showControls: true,
        isPlaying: true,
        isScrubbing: false,
        voiceOverEnabled: false,
        isFullscreen: false
      )
    )
  }

  @Test("InlineVideoControlsPolicy suppresses auto-hide when hidden, paused, scrubbing, VoiceOver, or fullscreen")
  func inlineControlsAutoHideSuppressionCases() {
    #expect(
      !InlineVideoControlsPolicy.shouldScheduleAutoHide(
        showControls: false,
        isPlaying: true,
        isScrubbing: false,
        voiceOverEnabled: false,
        isFullscreen: false
      )
    )
    #expect(
      !InlineVideoControlsPolicy.shouldScheduleAutoHide(
        showControls: true,
        isPlaying: false,
        isScrubbing: false,
        voiceOverEnabled: false,
        isFullscreen: false
      )
    )
    #expect(
      !InlineVideoControlsPolicy.shouldScheduleAutoHide(
        showControls: true,
        isPlaying: true,
        isScrubbing: true,
        voiceOverEnabled: false,
        isFullscreen: false
      )
    )
    #expect(
      !InlineVideoControlsPolicy.shouldScheduleAutoHide(
        showControls: true,
        isPlaying: true,
        isScrubbing: false,
        voiceOverEnabled: true,
        isFullscreen: false
      )
    )
    #expect(
      !InlineVideoControlsPolicy.shouldScheduleAutoHide(
        showControls: true,
        isPlaying: true,
        isScrubbing: false,
        voiceOverEnabled: false,
        isFullscreen: true
      )
    )
  }

  @Test("InlineVideoControlsPolicy suppresses centered play overlay once a player is loaded")
  func centeredPlayOverlayGating() {
    #expect(
      InlineVideoControlsPolicy.shouldShowCenteredPlayOverlay(
        hasPlayer: false,
        isPlaying: false,
        autoplayVideos: false,
        loadFailed: false,
        isGif: false
      )
    )
    #expect(
      !InlineVideoControlsPolicy.shouldShowCenteredPlayOverlay(
        hasPlayer: true,
        isPlaying: false,
        autoplayVideos: false,
        loadFailed: false,
        isGif: false
      )
    )
    #expect(
      !InlineVideoControlsPolicy.shouldShowCenteredPlayOverlay(
        hasPlayer: false,
        isPlaying: false,
        autoplayVideos: true,
        loadFailed: false,
        isGif: false
      )
    )
    #expect(
      !InlineVideoControlsPolicy.shouldShowCenteredPlayOverlay(
        hasPlayer: false,
        isPlaying: false,
        autoplayVideos: false,
        loadFailed: true,
        isGif: false
      )
    )
    #expect(
      !InlineVideoControlsPolicy.shouldShowCenteredPlayOverlay(
        hasPlayer: false,
        isPlaying: false,
        autoplayVideos: false,
        loadFailed: false,
        isGif: true
      )
    )
  }

  @MainActor
  @Test("InlineVideoControlsAutoHideTimer fires after delay and honors cancel and reschedule")
  func autoHideTimerLifecycle() async throws {
    let timer = InlineVideoControlsAutoHideTimer()
    var fireCount = 0

    timer.schedule(after: .milliseconds(40)) {
      fireCount += 1
    }
    timer.cancel()
    try await Task.sleep(for: .milliseconds(70))
    #expect(fireCount == 0)

    timer.schedule(after: .milliseconds(40)) {
      fireCount += 1
    }
    try await Task.sleep(for: .milliseconds(20))
    timer.schedule(after: .milliseconds(50)) {
      fireCount += 1
    }
    try await Task.sleep(for: .milliseconds(30))
    #expect(fireCount == 0)

    try await Task.sleep(for: .milliseconds(45))
    #expect(fireCount == 1)
  }
}

private final class InlineSeekFixturePlayer: AVPlayer, @unchecked Sendable {
  var currentSeconds: Double = 0
  var seekedSeconds: [Double] = []
  var playCount = 0
  private var fixtureRate: Float = 0
  private var fixtureStatus: AVPlayer.TimeControlStatus = .paused

  override var rate: Float {
    get { fixtureRate }
    set { fixtureRate = newValue }
  }

  override var timeControlStatus: AVPlayer.TimeControlStatus {
    fixtureStatus
  }

  override func currentTime() -> CMTime {
    CMTime(seconds: currentSeconds, preferredTimescale: 600)
  }

  override func seek(to time: CMTime) {
    let seconds = CMTimeGetSeconds(time)
    currentSeconds = seconds
    seekedSeconds.append(seconds)
  }

  override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {
    let seconds = CMTimeGetSeconds(time)
    currentSeconds = seconds
    seekedSeconds.append(seconds)
  }

  override func play() {
    playCount += 1
    fixtureRate = 1.0
    fixtureStatus = .playing
  }

  override func playImmediately(atRate rate: Float) {
    playCount += 1
    fixtureRate = rate
    fixtureStatus = rate == 0 ? .paused : .playing
  }

  override func pause() {
    fixtureRate = 0
    fixtureStatus = .paused
  }
}
