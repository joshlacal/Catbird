#if os(iOS)
  import AVFoundation
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  extension PictureInPictureTests {
    @MainActor
    @Suite("Picture in Picture lifecycle")
    struct PictureInPictureLifecycleTests {
      // MARK: - Native AVPlayer PiP regressions

      @Test("Dismantling ModernVideoPlayerView during PiP does not pause AVPlayer")
      func modernVideoPlayerDismantlePreservesPiP() async throws {
        let url = URL(fileURLWithPath: "/pip-fixture/modern-player.mp4")
        let cid = CIDString(CID.fromDAGCBOR(Data("modern-pip-cid".utf8)))
        let model = VideoModel(
          id: "modern-pip-\(UUID().uuidString)",
          url: url,
          type: .hlsStream(playlistURL: url, cid: cid, aspectRatio: nil),
          aspectRatio: 16.0 / 9.0
        )
        let player = PiPFixturePlayer()
        player.replaceCurrentItem(with: PiPFixturePlayerItem())
        let appState = try await fixtureAppState()
        defer {
          VideoCoordinator.shared.pictureInPictureDidStop(for: model.id)
          VideoCoordinator.shared.forceUnregister(model.id)
          appState.cleanup()
        }

        VideoCoordinator.shared.register(model, player: player)
        VideoCoordinator.shared.pictureInPictureWillStart(for: model.id, retaining: [])
        player.play()
        model.isPlaying = true

        var showPlayer = true
        let hostView = PiPModernHostBox(showPlayer: true, model: model, appState: appState)
        let window = PiPTest.makeWindow(rootView: AnyView(PiPModernToggleHost(box: hostView)))
        defer { PiPTest.tearDown(window) }

        try await PiPTest.eventually { player.timeControlStatus == .playing }
        showPlayer = false
        hostView.showPlayer = showPlayer
        await PiPTest.settle(window)

        #expect(player.pauseCount == 0)
        #expect(player.timeControlStatus == .playing)
      }

      @Test("FeedPostVideoEmbedView cell reuse during PiP preserves playing AVPlayer")
      func feedPostVideoEmbedReusePreservesPiP() async throws {
        let url1 = URL(fileURLWithPath: "/pip-fixture/video1.mp4")
        let url2 = URL(fileURLWithPath: "/pip-fixture/video2.mp4")
        let cid1 = CIDString(CID.fromDAGCBOR(Data("native-pip-cid-1".utf8)))
        let cid2 = CIDString(CID.fromDAGCBOR(Data("native-pip-cid-2".utf8)))

        let model1ID = "post-1-\(cid1.string)"
        let model1 = VideoModel(
          id: model1ID,
          url: url1,
          type: .hlsStream(playlistURL: url1, cid: cid1, aspectRatio: nil),
          aspectRatio: 16.0 / 9.0
        )
        let player1 = PiPFixturePlayer()
        player1.replaceCurrentItem(with: PiPFixturePlayerItem())

        let appState = try await fixtureAppState()
        defer {
          VideoCoordinator.shared.pictureInPictureDidStop(for: model1ID)
          VideoCoordinator.shared.forceUnregister(model1ID)
          appState.cleanup()
        }

        VideoCoordinator.shared.register(model1, player: player1)
        VideoCoordinator.shared.pictureInPictureWillStart(for: model1ID, retaining: [])
        player1.play()
        model1.isPlaying = true

        let embedView = FeedPostVideoEmbedView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        let typography = FeedRowTypography.resolved(fontManager: FontManager(), boldText: false, contentSize: .large)
        let colors = NativeFeedRowCardColors.fallback
        let content1 = makeVideoContent(postID: "post-1", modelID: model1ID, cid: cid1, playlistURL: url1)
        let content2 = makeVideoContent(
          postID: "post-2", modelID: "post-2-\(cid2.string)", cid: cid2, playlistURL: url2)

        configure(embedView, with: content1, typography: typography, colors: colors)
        embedView.didEnterViewport(appSettings: appState.appSettings)
        // Wait for viewportSettleDelay (120ms) to attach activePlayer.
        try await Task.sleep(for: .milliseconds(220))

        // Reconfigure the same view with a different video while video 1 is in PiP.
        configure(embedView, with: content2, typography: typography, colors: colors)

        #expect(player1.pauseCount == 0)
        #expect(player1.timeControlStatus == .playing)
      }

      @Test("FeedPostVideoEmbedView saves cached observer time on detach without calling currentTime")
      func feedPostVideoEmbedDetachUsesCachedPlaybackTime() async throws {
        let url = URL(fileURLWithPath: "/pip-fixture/detach-position.mp4")
        let cid = CIDString(CID.fromDAGCBOR(Data("native-detach-cid".utf8)))
        let postID = "post-detach-\(UUID().uuidString)"
        let modelID = "\(postID)-\(cid.string)"
        let model = VideoModel(
          id: modelID,
          url: url,
          type: .hlsStream(playlistURL: url, cid: cid, aspectRatio: nil),
          aspectRatio: 16.0 / 9.0
        )
        let player = PiPFixturePlayer()
        player.replaceCurrentItem(with: PiPFixturePlayerItem())

        let appState = try await fixtureAppState()
        defer {
          VideoCoordinator.shared.forceUnregister(modelID)
          VideoPlaybackPositionProvider.shared.removePosition(for: postID)
          VideoPlaybackPositionProvider.shared.removePosition(for: modelID)
          VideoPlaybackPositionProvider.shared.removePosition(for: cid.string)
          appState.cleanup()
        }

        VideoCoordinator.shared.register(model, player: player)
        let embedView = FeedPostVideoEmbedView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        let typography = FeedRowTypography.resolved(fontManager: FontManager(), boldText: false, contentSize: .large)
        let content = makeVideoContent(postID: postID, modelID: modelID, cid: cid, playlistURL: url)

        configure(embedView, with: content, typography: typography, colors: .fallback)
        embedView.didEnterViewport(appSettings: appState.appSettings)
        try await Task.sleep(for: .milliseconds(220))

        let observer = try #require(player.periodicObserverBlock)
        observer(CMTime(seconds: 4.25, preferredTimescale: 600))
        VideoPlaybackPositionProvider.shared.removePosition(for: postID)
        VideoPlaybackPositionProvider.shared.removePosition(for: modelID)
        VideoPlaybackPositionProvider.shared.removePosition(for: cid.string)

        embedView.didLeaveViewport()

        #expect(player.currentTimeCallCount == 0)
        #expect(player.removeTimeObserverCallCount == 1)
        #expect(VideoPlaybackPositionProvider.shared.getPosition(for: postID) == 4.25)
        #expect(VideoPlaybackPositionProvider.shared.getPosition(for: modelID) == 4.25)
        #expect(VideoPlaybackPositionProvider.shared.getPosition(for: cid.string) == 4.25)
      }

      @Test("Fullscreen dismiss keeps PiP unmuted until PiP stops when remutesOnDismiss is requested")
      func videoCoordinatorRemutesWhenPiPStops() async throws {
        let coordinator = VideoCoordinator(observeLifecycle: false)
        let url = URL(fileURLWithPath: "/pip-fixture/remute.mp4")
        let cid = CIDString(CID.fromDAGCBOR(Data("remute-pip-cid".utf8)))
        let model = VideoModel(
          id: "remute-pip-\(UUID().uuidString)",
          url: url,
          type: .hlsStream(playlistURL: url, cid: cid, aspectRatio: nil),
          aspectRatio: 16.0 / 9.0
        )
        let player = PiPFixturePlayer()
        player.replaceCurrentItem(with: PiPFixturePlayerItem())
        defer {
          coordinator.pictureInPictureDidStop(for: model.id)
          coordinator.forceUnregister(model.id)
        }

        coordinator.register(model, player: player)
        coordinator.setUnmuted(model.id, unmuted: true)
        coordinator.pictureInPictureWillStart(for: model.id, retaining: [])
        coordinator.setRemutesWhenPictureInPictureStops(true, for: model.id)

        #expect(model.isMuted == false)
        #expect(player.isMuted == false)

        coordinator.pictureInPictureDidStop(for: model.id)
        #expect(model.isMuted == true)
        #expect(player.isMuted == true)
      }

      // MARK: - Helpers

      private func makeVideoContent(
        postID: String,
        modelID: String,
        cid: CIDString,
        playlistURL: URL
      ) -> NativeFeedRowEmbedContent.VideoContent {
        NativeFeedRowEmbedContent.VideoContent(
          postID: postID,
          modelID: modelID,
          cid: cid,
          playlistURL: playlistURL,
          thumbnailURL: nil,
          aspectRatio: 16.0 / 9.0,
          rawAspectRatio: nil,
          alt: nil,
          isGif: false,
          postDate: Date()
        )
      }

      private func configure(
        _ embedView: FeedPostVideoEmbedView,
        with content: NativeFeedRowEmbedContent.VideoContent,
        typography: FeedRowTypography,
        colors: NativeFeedRowCardColors
      ) {
        embedView.configure(
          content,
          targetSize: CGSize(width: 320, height: 180),
          typography: typography,
          colors: colors,
          autoplayVideos: true,
          largerAltTextBadges: false
        )
      }

      private func fixtureAppState() async throws -> AppState {
        let client = await ATProtoClient(baseURL: try #require(URL(string: "https://pip-lifecycle.invalid")))
        return AppState(userDID: "did:plc:piplifecyclefixture", client: client)
      }
    }
  }

  @MainActor
  @Observable
  private final class PiPModernHostBox {
    var showPlayer: Bool
    let model: VideoModel
    let appState: AppState

    init(showPlayer: Bool, model: VideoModel, appState: AppState) {
      self.showPlayer = showPlayer
      self.model = model
      self.appState = appState
    }
  }

  private struct PiPModernToggleHost: View {
    let box: PiPModernHostBox

    var body: some View {
      Group {
        if box.showPlayer {
          ModernVideoPlayerView(model: box.model, postID: "post-modern")
        } else {
          Color.clear
        }
      }
      .environment(box.appState)
      .environment(\.scenePhase, .active)
    }
  }

  private final class PiPFixturePlayerItem: AVPlayerItem, @unchecked Sendable {
    override var status: AVPlayerItem.Status { .readyToPlay }
    override var duration: CMTime { CMTime(seconds: 10, preferredTimescale: 600) }
    override var loadedTimeRanges: [NSValue] { [] }
    init() { super.init(asset: AVMutableComposition(), automaticallyLoadedAssetKeys: [] as [String]) }
  }

  private final class PiPFixturePlayer: AVPlayer, @unchecked Sendable {
    var item: AVPlayerItem?
    var fixtureStatus: AVPlayer.TimeControlStatus = .paused
    var pauseCount = 0
    var currentTimeCallCount = 0
    var removeTimeObserverCallCount = 0
    var periodicObserverBlock: (@Sendable (CMTime) -> Void)?
    override var currentItem: AVPlayerItem? { item }
    override var timeControlStatus: AVPlayer.TimeControlStatus { fixtureStatus }
    override func replaceCurrentItem(with item: AVPlayerItem?) { self.item = item }
    override func play() { fixtureStatus = .playing }
    override func playImmediately(atRate rate: Float) { fixtureStatus = .playing }
    override func pause() {
      pauseCount += 1
      fixtureStatus = .paused
    }
    override func currentTime() -> CMTime {
      currentTimeCallCount += 1
      return CMTime(seconds: 99, preferredTimescale: 600)
    }
    override func seek(to time: CMTime) {}
    override func addPeriodicTimeObserver(
      forInterval interval: CMTime, queue: DispatchQueue?, using block: @escaping @Sendable (CMTime) -> Void
    ) -> Any {
      periodicObserverBlock = block
      return NSObject()
    }
    override func removeTimeObserver(_ observer: Any) {
      removeTimeObserverCallCount += 1
    }
  }
#endif
