#if os(iOS)
import AVFoundation
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

/// Native hosting regressions for the production callbacks, with no media
/// downloads or shared audio-session activation. Run in the owner's app lane.
@MainActor
@Suite("Video playback caller lifecycle", .serialized)
struct VideoPlaybackCallerTests {
  @Test("A paused seed stays paused after an eligible metadata refresh remounts content")
  func pausedSeedSurvivesContentRemount() async throws {
    let seed = try videoPost(label: nil)
    let refreshed = try videoPost(label: "bot-account")
    let refreshedIdentity = try #require(VideoFeedItem(post: refreshed)).revealIdentity
    let players = (0..<3).map { _ in CallerFixturePlayer() }
    let pool = VideoFeedPlayerPool(players: players, audioSession: CallerFixtureAudioSession()) { _ in
      CallerFixtureItem()
    }
    let response = DelayedVideoFeedResponse()
    let intent = VideoFeedPlaybackIntent()
    var visibleIdentity: VideoFeedItem.RevealIdentity?
    let view = VideoFeedView(
      initialPost: seed,
      playerPool: pool,
      playbackIntent: intent,
      feedLoader: { _ in await response.wait() },
      contentVisibilityObserver: { visibleIdentity = $0.revealIdentity }
    )
    let appState = try await fixtureAppState()
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    let window = host(view.environment(appState).environment(sceneContext).environment(\.scenePhase, .active))
    defer {
      response.complete(with: [])
      window.isHidden = true
      window.rootViewController = nil
      pool.cleanup()
    }
    try await eventually { response.isWaiting && visibleIdentity != nil && pool.wantsPlayback }

    // The page button records this explicit action separately from pool holds.
    intent.setPlaybackRequested(false, for: seed.uri.uriString())
    try await eventually { !pool.wantsPlayback }
    #expect(!pool.wantsPlayback)
    let playCountWhenPaused = players[0].playCount
    response.complete(with: [.init(post: refreshed)])

    // Wait for the actual new PlayerLayerView onAppear, not only the merged
    // array or changed moderation key.
    try await eventually { visibleIdentity == refreshedIdentity }
    await settle(window)
    #expect(!pool.wantsPlayback)
    #expect(players[0].playCount == playCountWhenPaused)
    #expect(players[0].timeControlStatus == .paused)
  }

  /// A refreshed item that the policy covers pauses the selected video without
  /// touching its request; when the policy later stops covering it (as a
  /// preference refresh republishes `AppState.moderationPolicy`), playback
  /// follows the request that was in force.
  @Test("A moderation cover pauses the selected video and a policy change honors its request", arguments: [
    (true, false), (false, false), (false, true)
  ])
  func moderationCoverRespectsIntent(warnedSeed: Bool, explicitlyPaused: Bool) async throws {
    let seed = try videoPost(label: warnedSeed ? "nudity" : nil)
    let refreshed = try videoPost(label: "nudity")
    let refreshedIdentity = try #require(VideoFeedItem(post: refreshed)).revealIdentity
    let players = (0..<3).map { _ in CallerFixturePlayer() }
    let pool = VideoFeedPlayerPool(players: players, audioSession: CallerFixtureAudioSession()) { _ in
      CallerFixtureItem()
    }
    let intent = VideoFeedPlaybackIntent()
    let response = DelayedVideoFeedResponse()
    let policy = PolicyBox(Self.policy(nudity: .warn))
    var visibleIdentity: VideoFeedItem.RevealIdentity?
    let view = VideoFeedView(
      initialPost: seed,
      playerPool: pool,
      playbackIntent: intent,
      feedLoader: { _ in await response.wait() },
      contentVisibilityObserver: { visibleIdentity = $0.revealIdentity }
    )
    let appState = try await fixtureAppState()
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    let window = host(PolicyHost(box: policy, content: view.environment(appState).environment(sceneContext).environment(\.scenePhase, .active)))
    defer {
      response.complete(with: [])
      window.isHidden = true
      window.rootViewController = nil
      pool.cleanup()
    }
    try await eventually { response.isWaiting && intent.selectedItemID == seed.uri.uriString() }
    if !warnedSeed {
      try await eventually { visibleIdentity != nil && pool.wantsPlayback }
      if explicitlyPaused {
        intent.setPlaybackRequested(false, for: seed.uri.uriString())
        try await eventually { !pool.wantsPlayback }
      }
    } else {
      // Covered from the first render: nothing is requested of the pool.
      #expect(!pool.wantsPlayback)
    }
    let previousPlayCount = players[0].playCount
    response.complete(with: [.init(post: refreshed)])
    try await eventually { !pool.wantsPlayback }
    await settle(window)
    #expect(intent.requestsPlayback(for: seed.uri.uriString()) == !explicitlyPaused)
    #expect(pool.activeFeedIndex == 0)
    #expect(players[0].playCount == previousPlayCount)
    #expect(visibleIdentity != refreshedIdentity, "a covered item never attaches its player")

    // The viewer's settings change so nudity is no longer covered.
    policy.policy = Self.policy(nudity: .ignore)
    try await eventually { visibleIdentity == refreshedIdentity }
    await settle(window)
    #expect(intent.selectedItemID == seed.uri.uriString())
    #expect(pool.activeFeedIndex == 0)
    #expect(pool.wantsPlayback == !explicitlyPaused)
    if explicitlyPaused {
      #expect(players[0].playCount == previousPlayCount)
      #expect(players[0].timeControlStatus == .paused)
    } else {
      #expect(players[0].playCount > previousPlayCount)
      #expect(players[0].timeControlStatus == .playing)
    }
  }

  /// The mirror case: a video that autoplayed because its label was shown is
  /// paused and loses its player once the policy covers that label. The
  /// player's appearance was never a reveal, so the cover wins.
  @Test("A policy change that covers the playing video pauses it and detaches the player")
  func policyChangeCoversPlayingVideo() async throws {
    let seed = try videoPost(label: "nudity")
    let seedIdentity = try #require(VideoFeedItem(post: seed)).revealIdentity
    let players = (0..<3).map { _ in CallerFixturePlayer() }
    let pool = VideoFeedPlayerPool(players: players, audioSession: CallerFixtureAudioSession()) { _ in
      CallerFixtureItem()
    }
    let intent = VideoFeedPlaybackIntent()
    let response = DelayedVideoFeedResponse()
    let policy = PolicyBox(Self.policy(nudity: .ignore))
    var visibleIdentity: VideoFeedItem.RevealIdentity?
    var appearances = 0
    let view = VideoFeedView(
      initialPost: seed,
      playerPool: pool,
      playbackIntent: intent,
      feedLoader: { _ in await response.wait() },
      contentVisibilityObserver: { visibleIdentity = $0.revealIdentity; appearances += 1 }
    )
    let appState = try await fixtureAppState()
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    let window = host(PolicyHost(box: policy, content: view.environment(appState).environment(sceneContext).environment(\.scenePhase, .active)))
    defer {
      response.complete(with: [])
      window.isHidden = true
      window.rootViewController = nil
      pool.cleanup()
    }
    try await eventually { visibleIdentity == seedIdentity && pool.wantsPlayback }
    #expect(players[0].timeControlStatus == .playing)
    let appearancesWhilePlaying = appearances

    // The viewer's settings change so nudity is covered.
    policy.policy = Self.policy(nudity: .warn)
    try await eventually { !pool.wantsPlayback }
    await settle(window)
    #expect(players[0].timeControlStatus == .paused)
    #expect(intent.requestsPlayback(for: seed.uri.uriString()), "the cover does not cancel the viewer's request")
    #expect(appearances == appearancesWhilePlaying, "no player appeared while covered")

    // Showing nudity again attaches a new player, which proves the covered
    // one had been detached, and the pending request resumes.
    policy.policy = Self.policy(nudity: .ignore)
    try await eventually { appearances > appearancesWhilePlaying }
    try await eventually { pool.wantsPlayback }
    #expect(visibleIdentity == seedIdentity)
    #expect(players[0].timeControlStatus == .playing)
  }

  @Test("Modern player setup preserves the same model across player recreation", arguments: [false, true])
  func recreationPreservesMute(isMuted: Bool) async throws {
    let url = URL(fileURLWithPath: "/video-caller-fixture/asset")
    let model = VideoModel(
      id: UUID().uuidString, url: url, type: .tenorGif(URI(uriString: url.absoluteString)), aspectRatio: 1
    )
    // Leave the true case at the fresh-model default.
    if !isMuted { model.isMuted = false; model.volume = 0.42 }
    let expectedVolume = model.volume
    let appState = try await fixtureAppState()
    var preparedPlayers: [CallerFixturePlayer] = []
    var registeredPlayers: Set<ObjectIdentifier> = []

    func makeView() -> some View {
      ModernVideoPlayerView(
        model: model, postID: model.id,
        preparePlayer: { _ in
          let player = CallerFixturePlayer()
          // Simulate VideoAssetManager's muted prepared-player defaults.
          player.isMuted = true
          player.volume = 0
          preparedPlayers.append(player)
          return player
        },
        registerPlayer: { actualModel, player in
          #expect(actualModel === model)
          #expect(actualModel.isMuted == isMuted)
          #expect(actualModel.volume == expectedVolume)
          #expect(player.isMuted == isMuted)
          #expect(player.volume == expectedVolume)
          registeredPlayers.insert(ObjectIdentifier(player))
        }
      )
      .environment(appState)
      .environment(\.scenePhase, .active)
    }

    let window = host(makeView())
    defer { window.isHidden = true; window.rootViewController = nil }
    // Each appearance prepares and registers exactly one player. The counts are checked after the
    // view settles rather than waited for, so an extra setup fails here with the counts it reached.
    try await eventually(observing: "\(preparedPlayers.count) prepared, \(registeredPlayers.count) registered") {
      !registeredPlayers.isEmpty
    }
    await settle(window)
    #expect(preparedPlayers.count == 1, "the first appearance prepares one player")
    #expect(registeredPlayers.count == 1, "the first appearance registers one player")
    window.rootViewController = UIHostingController(rootView: Color.clear)
    await settle(window)
    #expect(preparedPlayers.count == 1, "the removed view prepares no further player")
    #expect(model.isMuted == isMuted)
    #expect(model.volume == expectedVolume)

    window.rootViewController = UIHostingController(rootView: makeView())
    await settle(window)
    try await eventually(observing: "\(preparedPlayers.count) prepared, \(registeredPlayers.count) registered") {
      registeredPlayers.count >= 2
    }
    await settle(window)
    #expect(preparedPlayers.count == 2, "the recreated view prepares one new player")
    #expect(registeredPlayers.count == 2, "the recreated view registers its new player")
    #expect(preparedPlayers[0] !== preparedPlayers[1])
    #expect(model.isMuted == isMuted)
    #expect(model.volume == expectedVolume)
  }

  /// `.task` and `.onAppear` both ask for a player when the view appears, and
  /// production preparation suspends while the asset loads. The second caller
  /// must share the first one's preparation instead of starting its own.
  @Test("One appearance prepares and registers one player while preparation is suspended")
  func appearanceSharesInFlightSetup() async throws {
    let url = URL(fileURLWithPath: "/video-caller-fixture/asset")
    let model = VideoModel(
      id: UUID().uuidString, url: url, type: .tenorGif(URI(uriString: url.absoluteString)), aspectRatio: 1
    )
    let appState = try await fixtureAppState()
    let gate = PreparationGate()
    var preparedPlayers: [CallerFixturePlayer] = []
    var registeredPlayers: [ObjectIdentifier] = []
    let view = ModernVideoPlayerView(
      model: model, postID: model.id,
      preparePlayer: { _ in
        await gate.wait()
        let player = CallerFixturePlayer()
        preparedPlayers.append(player)
        return player
      },
      registerPlayer: { _, player in registeredPlayers.append(ObjectIdentifier(player)) }
    )
    let window = host(view.environment(appState).environment(\.scenePhase, .active))
    defer { gate.open(); window.isHidden = true; window.rootViewController = nil }

    // Hold the first preparation until every appearance callback has run.
    try await eventually { gate.arrivals > 0 }
    await settle(window)
    gate.open()
    try await eventually { !registeredPlayers.isEmpty }
    await settle(window)
    #expect(gate.arrivals == 1)
    #expect(preparedPlayers.count == 1)
    #expect(registeredPlayers.count == 1)
    #expect(registeredPlayers == preparedPlayers.map { ObjectIdentifier($0) })
  }

  @Test("VideoFeedView hosts safely when SceneNavigationContext is absent")
  func videoFeedHostsSafelyWithoutSceneNavigationContext() async throws {
    let seed = try videoPost(label: nil)
    let players = (0..<3).map { _ in CallerFixturePlayer() }
    let pool = VideoFeedPlayerPool(players: players, audioSession: CallerFixtureAudioSession()) { _ in
      CallerFixtureItem()
    }
    let intent = VideoFeedPlaybackIntent()
    var visibleIdentity: VideoFeedItem.RevealIdentity?
    let view = VideoFeedView(
      initialPost: seed,
      playerPool: pool,
      playbackIntent: intent,
      feedLoader: { _ in ([], nil) },
      contentVisibilityObserver: { visibleIdentity = $0.revealIdentity }
    )
    let appState = try await fixtureAppState()
    let window = host(view.environment(appState).environment(\.scenePhase, .active))
    defer {
      window.isHidden = true
      window.rootViewController = nil
      pool.cleanup()
    }
    try await eventually { visibleIdentity != nil && pool.wantsPlayback }
    #expect(visibleIdentity != nil)
  }

  private func fixtureAppState() async throws -> AppState {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://video-caller.invalid")))
    return AppState(userDID: "did:plc:videocallerfixture", client: client)
  }

  /// Adult content on, with the viewer's global `nudity` preference.
  private static func policy(nudity: LabelPreference) -> ModerationPolicy {
    ModerationPolicy(
      accountDID: "did:plc:videocallerfixture",
      serverAdultContentEnabled: true,
      contentLabelPrefs: [ContentLabelPreference(labelerDid: nil, label: "nudity", visibility: nudity.rawValue)],
      labelerDIDs: [],
      labelerDefinitions: [:],
      isConfirmed: true)
  }

  /// A post by the viewer. Its label is a self-label, which the policy trusts.
  private func videoPost(label: String?) throws -> AppBskyFeedDefs.PostView {
    let uri = try ATProtocolURI(uriString: "at://did:plc:videocallerfixture/app.bsky.feed.post/selected")
    let base = PublicPostTestFixtures.makePostView(uri: uri, authorDID: try DID(didString: "did:plc:videocallerfixture"))
    let timestamp = ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
    return AppBskyFeedDefs.PostView(
      uri: uri, cid: base.cid, author: base.author, record: base.record,
      embed: .appBskyEmbedVideoView(.init(cid: base.cid, playlist: URI(uriString: "https://video.invalid/selected.m3u8"))),
      indexedAt: timestamp,
      labels: label.map { [.init(src: base.author.did, uri: URI(uriString: uri.uriString()), val: $0, cts: timestamp)] }
    )
  }

  private func host(_ view: some View) -> UIWindow {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    window.rootViewController = UIHostingController(rootView: view)
    window.isHidden = false
    window.layoutIfNeeded()
    return window
  }

  private func settle(_ window: UIWindow) async {
    for _ in 0..<12 {
      window.setNeedsLayout()
      window.layoutIfNeeded()
      await Task.yield()
    }
  }

  /// Waits for a production callback, bounded by wall time so the budget does not depend on how
  /// fast a loaded host polls. A timeout reports the caller's line and the state it observed.
  private func eventually(
    timeout: Duration = .seconds(10),
    observing state: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() {
      guard clock.now < deadline else {
        let observed = state()
        let message = "The production video callback did not reach the expected state within \(timeout)"
          + (observed.isEmpty ? "" : "; observed \(observed)")
        Issue.record(Comment(rawValue: message), sourceLocation: sourceLocation)
        throw CallerFixtureError.timeout
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }
}

private enum CallerFixtureError: Error { case timeout }

/// The policy the hosted view reads, changeable from the test like a
/// preference refresh changes `AppState.moderationPolicy`.
@MainActor
@Observable
private final class PolicyBox {
  var policy: ModerationPolicy
  init(_ policy: ModerationPolicy) { self.policy = policy }
}

private struct PolicyHost<Content: View>: View {
  let box: PolicyBox
  let content: Content

  var body: some View {
    content.environment(\.moderationPolicy, box.policy)
  }
}

@MainActor
private final class DelayedVideoFeedResponse {
  private var continuation: CheckedContinuation<([AppBskyFeedDefs.FeedViewPost], String?), Never>?
  var isWaiting: Bool { continuation != nil }

  func wait() async -> ([AppBskyFeedDefs.FeedViewPost], String?) {
    await withCheckedContinuation { continuation = $0 }
  }

  func complete(with posts: [AppBskyFeedDefs.FeedViewPost]) {
    continuation?.resume(returning: (posts, nil))
    continuation = nil
  }
}

/// Suspends `preparePlayer` callers, as asset loading does in production,
/// until the test opens it.
@MainActor
private final class PreparationGate {
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var isOpen = false
  private(set) var arrivals = 0

  func wait() async {
    arrivals += 1
    guard !isOpen else { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    isOpen = true
    let pending = waiters
    waiters.removeAll()
    pending.forEach { $0.resume() }
  }
}

private final class CallerFixtureAudioSession: VideoPlaybackAudioSession {
  func acquireVideoPlayback(owner: UUID) {}
  func releaseVideoPlayback(owner: UUID) {}
}

// Mutations are confined to the native suite's MainActor, like the pool fixtures.
private final class CallerFixtureItem: AVPlayerItem, @unchecked Sendable {
  override var status: AVPlayerItem.Status { .readyToPlay }
  override var duration: CMTime { CMTime(seconds: 10, preferredTimescale: 600) }
  override var loadedTimeRanges: [NSValue] { [] }
  init() { super.init(asset: AVMutableComposition(), automaticallyLoadedAssetKeys: [] as [String]) }
}

private final class CallerFixturePlayer: AVPlayer, @unchecked Sendable {
  var item: AVPlayerItem?
  var fixtureStatus: AVPlayer.TimeControlStatus = .paused
  var playCount = 0
  override var currentItem: AVPlayerItem? { item }
  override var timeControlStatus: AVPlayer.TimeControlStatus { fixtureStatus }
  override func replaceCurrentItem(with item: AVPlayerItem?) { self.item = item }
  override func play() { playCount += 1; fixtureStatus = .playing }
  override func pause() { fixtureStatus = .paused }
  override func addPeriodicTimeObserver(
    forInterval interval: CMTime, queue: DispatchQueue?, using block: @escaping @Sendable (CMTime) -> Void
  ) -> Any { NSObject() }
  override func removeTimeObserver(_ observer: Any) {}
}
#endif
