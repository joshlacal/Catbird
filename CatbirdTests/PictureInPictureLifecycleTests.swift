#if os(iOS)
import AVFoundation
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
import WebKit
@testable import Catbird

@MainActor
@Suite("Picture in Picture lifecycle", .serialized)
struct PictureInPictureLifecycleTests {
  // MARK: - 1. Non-PiP tab-detach auto-pause (P282)

  @Test("Detaching a non-PiP WebView from its window pauses media playback")
  func nonPiPDetachAutoPauses() async throws {
    let coordinator = makeTestPiPCoordinator()
    let audioSpy = coordinator.audioSession as! PiPTestAudioSessionSpy
    let window = makeTestWindow()
    defer { tearDownWindow(window) }

    let container = ExternalMediaWebViewContainer(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    let webView = AutoPausingWKWebView(frame: container.bounds, configuration: ExternalMediaWebView.makeConfiguration())
    webView.pipCoordinator = coordinator
    container.attach(webView)
    window.rootViewController?.view.addSubview(container)
    window.layoutIfNeeded()

    #expect(webView.pauseAllMediaCallCount == 0)
    #expect(audioSpy.activeOwners.isEmpty)

    container.removeFromSuperview()
    await yieldMainTurn()

    #expect(webView.pauseAllMediaCallCount == 1)
    #expect(webView.window == nil)
    #expect(audioSpy.activeOwners.isEmpty)
  }

  // MARK: - 2. Tab switch while PiP is active & restore / ghost-audio prevention

  @Test("Tab switch preserves PiP playback offscreen and restores to container on return")
  func pipSurvivesTabSwitchAndRestoresOnReturn() async throws {
    let coordinator = makeTestPiPCoordinator()
    let audioSpy = coordinator.audioSession as! PiPTestAudioSessionSpy
    let window = makeTestWindow()
    defer { tearDownWindow(window) }

    let container = ExternalMediaWebViewContainer(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    let webView = AutoPausingWKWebView(frame: container.bounds, configuration: ExternalMediaWebView.makeConfiguration())
    webView.pipCoordinator = coordinator
    container.attach(webView)
    window.rootViewController?.view.addSubview(container)
    window.layoutIfNeeded()

    webView.updateFramePresentationState(frameID: "frame-1", isPiP: true, isFullscreen: false)
    #expect(webView.isPictureInPictureActive)
    #expect(audioSpy.activeOwners == [webView.pipAudioOwner])

    // Simulate UITabBarController detaching the Home tab subtree.
    container.removeFromSuperview()
    await yieldMainTurn()

    #expect(webView.pauseAllMediaCallCount == 0)
    #expect(webView.window === window)
    #expect(webView.superview != nil)
    #expect(webView.superview !== container)
    if let parkingFrame = webView.superview?.frame {
      #expect(!window.bounds.intersects(parkingFrame))
    } else {
      Issue.record("Expected offscreen parking host superview")
    }
    #expect(audioSpy.activeOwners == [webView.pipAudioOwner])

    // Simulate switching back to the Home tab.
    window.rootViewController?.view.addSubview(container)
    window.layoutIfNeeded()
    await yieldMainTurn()

    #expect(webView.superview === container)
    #expect(webView.frame == container.bounds)
    #expect(webView.pauseAllMediaCallCount == 0)
    #expect(audioSpy.activeOwners == [webView.pipAudioOwner])

    webView.updateFramePresentationState(frameID: "frame-1", isPiP: false, isFullscreen: false)
    #expect(audioSpy.activeOwners.isEmpty)
  }

  @Test("Stopping PiP while on another tab pauses playback to avoid ghost audio and releases lease")
  func stoppingPiPWhileContainerDetachedPausesAndReleasesLease() async throws {
    let coordinator = makeTestPiPCoordinator()
    let audioSpy = coordinator.audioSession as! PiPTestAudioSessionSpy
    let window = makeTestWindow()
    defer { tearDownWindow(window) }

    let container = ExternalMediaWebViewContainer(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    let webView = AutoPausingWKWebView(frame: container.bounds, configuration: ExternalMediaWebView.makeConfiguration())
    webView.pipCoordinator = coordinator
    container.attach(webView)
    window.rootViewController?.view.addSubview(container)
    window.layoutIfNeeded()

    webView.updateFramePresentationState(frameID: "frame-1", isPiP: true, isFullscreen: false)
    container.removeFromSuperview()
    await yieldMainTurn()

    #expect(webView.window === window)
    #expect(webView.pauseAllMediaCallCount == 0)

    // User closes/restores PiP while still viewing another tab.
    webView.updateFramePresentationState(frameID: "frame-1", isPiP: false, isFullscreen: false)
    await yieldMainTurn()

    #expect(webView.pauseAllMediaCallCount == 1)
    #expect(audioSpy.activeOwners.isEmpty)
    #expect(webView.superview === container)
  }

  // MARK: - 3. Feed switch / cell reuse dismantle, reclaim, and leak-free teardown

  @Test("Feed switch dismantle preserves PiP, reclaims the live webView, and frees it on PiP stop")
  func pipSurvivesFeedSwitchReclaimsAndCleansUp() async throws {
    let coordinator = makeTestPiPCoordinator()
    let audioSpy = coordinator.audioSession as! PiPTestAudioSessionSpy
    let window = makeTestWindow()
    defer { tearDownWindow(window) }

    let url = try #require(URL(string: "https://youtube.catbird.blue/?v=dQw4w9WgXcQ"))
    var isLoading = false
    var hasError = false
    let loadingBinding = Binding(get: { isLoading }, set: { isLoading = $0 })
    let errorBinding = Binding(get: { hasError }, set: { hasError = $0 })

    let initialView = ExternalMediaWebView(
      url: url,
      shouldBlur: false,
      isLoading: loadingBinding,
      hasError: errorBinding,
      pipCoordinator: coordinator
    )
    let firstCoordinator = initialView.makeCoordinator()
    let firstContainer = ExternalMediaWebViewContainer(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    let firstWebView = AutoPausingWKWebView(frame: firstContainer.bounds, configuration: ExternalMediaWebView.makeConfiguration())
    firstWebView.pipCoordinator = coordinator
    firstWebView.sessionURL = url
    firstWebView.navigationDelegate = firstCoordinator
    firstWebView.uiDelegate = firstCoordinator
    firstCoordinator.loadedURL = url
    firstContainer.attach(firstWebView)
    window.rootViewController?.view.addSubview(firstContainer)
    window.layoutIfNeeded()

    firstWebView.updateFramePresentationState(frameID: "yt-frame", isPiP: true, isFullscreen: false)
    #expect(audioSpy.activeOwners == [firstWebView.pipAudioOwner])

    // Simulate FeedView.id reset or hosted cell reuse dismantling the SwiftUI view.
    ExternalMediaWebView.dismantleUIView(firstContainer, coordinator: firstCoordinator)
    firstContainer.removeFromSuperview()
    await yieldMainTurn()

    #expect(firstWebView.pauseAllMediaCallCount == 0)
    #expect(firstWebView.stopLoadingCallCount == 0)
    #expect(firstWebView.window === window)
    #expect(audioSpy.activeOwners == [firstWebView.pipAudioOwner])

    // Reclaim the live PiP WebView when the user returns to the feed or post.
    let reclaimed = coordinator.claimRetainedWebView(for: url)
    #expect(reclaimed === firstWebView)

    let secondContainer = ExternalMediaWebViewContainer(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    if let reclaimed {
      secondContainer.attach(reclaimed)
    }
    window.rootViewController?.view.addSubview(secondContainer)
    window.layoutIfNeeded()
    await yieldMainTurn()

    #expect(firstWebView.superview === secondContainer)

    // Dismantle a second time while PiP is active, then end PiP completely.
    let secondCoordinator = initialView.makeCoordinator()
    firstWebView.navigationDelegate = secondCoordinator
    firstWebView.uiDelegate = secondCoordinator
    ExternalMediaWebView.dismantleUIView(secondContainer, coordinator: secondCoordinator)
    secondContainer.removeFromSuperview()
    await yieldMainTurn()

    weak var weakWebView: AutoPausingWKWebView? = firstWebView
    let audioOwner = firstWebView.pipAudioOwner
    #expect(weakWebView != nil)

    firstWebView.updateFramePresentationState(frameID: "yt-frame", isPiP: false, isFullscreen: false)
    await yieldMainTurn()

    #expect(firstWebView.pauseAllMediaCallCount == 1)
    #expect(firstWebView.stopLoadingCallCount == 1)
    #expect(firstWebView.superview == nil)
    #expect(!audioSpy.activeOwners.contains(audioOwner))
    #expect(coordinator.retainedWebViewCount == 0)

    // Drop the local strong reference and confirm zero retain cycles remain.
    do {
      _ = reclaimed
    }
    // Note: firstWebView is still held in this function scope until we inspect a helper-created instance.
    try await verifyWeakReleaseOfParkedWebView(coordinator: coordinator, audioSpy: audioSpy, window: window)
  }

  private func verifyWeakReleaseOfParkedWebView(
    coordinator: ExternalMediaPiPCoordinator,
    audioSpy: PiPTestAudioSessionSpy,
    window: UIWindow
  ) async throws {
    let url = try #require(URL(string: "https://youtube.catbird.blue/?v=jNQXAC9IVRw"))
    weak var weakWebView: AutoPausingWKWebView?

    do {
      let container = ExternalMediaWebViewContainer(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
      let webView = AutoPausingWKWebView(frame: container.bounds, configuration: ExternalMediaWebView.makeConfiguration())
      weakWebView = webView
      webView.pipCoordinator = coordinator
      webView.sessionURL = url
      container.attach(webView)
      window.rootViewController?.view.addSubview(container)
      window.layoutIfNeeded()

      webView.updateFramePresentationState(frameID: "leak-frame", isPiP: true, isFullscreen: false)
      coordinator.handleDismantle(webView: webView, url: url)
      container.removeFromSuperview()
      await yieldMainTurn()
    }

    try await eventually { weakWebView != nil }
    weakWebView?.updateFramePresentationState(frameID: "leak-frame", isPiP: false, isFullscreen: false)
    await yieldMainTurn()

    try await eventually { weakWebView == nil }
    #expect(audioSpy.activeOwners.isEmpty)
  }

  // MARK: - 4. Cross-frame .defaultClient script injection & CSP isolation

  @Test("Cross-frame defaultClient script tracks subframe PiP under strict page CSP without exposing page handler")
  func defaultClientScriptTracksSubframePiPUnderStrictCSP() async throws {
    let coordinator = makeTestPiPCoordinator()
    let audioSpy = coordinator.audioSession as! PiPTestAudioSessionSpy
    let window = makeTestWindow()
    defer { tearDownWindow(window) }

    let baseURL = try #require(URL(string: "https://youtube.catbird.blue/?v=dQw4w9WgXcQ"))
    let configuration = ExternalMediaWebView.makeConfiguration()
    let webView = AutoPausingWKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 200), configuration: configuration)
    webView.pipCoordinator = coordinator
    webView.sessionURL = baseURL

    let navDelegate = TestNavigationWaiter()
    webView.navigationDelegate = navDelegate
    window.rootViewController?.view.addSubview(webView)
    window.layoutIfNeeded()

    let html = """
    <!DOCTYPE html>
    <html>
    <head>
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src about: 'self'; script-src 'none'">
    </head>
    <body>
      <iframe id="child" srcdoc="<!DOCTYPE html><html><body><video id='v'></video></body></html>"></iframe>
    </body>
    </html>
    """
    webView.loadHTMLString(html, baseURL: baseURL)
    try await eventually(timeout: .seconds(5)) { navDelegate.didFinish }

    // Page world must not see the presentation message handler.
    let pageHandlerType = try await webView.evaluateJavaScript(
      "typeof window.webkit?.messageHandlers?.catbirdMediaPresentation",
      in: nil,
      contentWorld: .page
    ) as? String
    #expect(pageHandlerType == "undefined")

    // Trigger PiP events inside the child srcdoc iframe from .defaultClient world.
    _ = try await webView.evaluateJavaScript(
      """
      (() => {
        const frame = document.getElementById('child');
        const doc = frame.contentDocument;
        const win = frame.contentWindow;
        const video = doc.getElementById('v');
        Object.defineProperty(video, 'webkitPresentationMode', { value: 'picture-in-picture', configurable: true });
        video.dispatchEvent(new win.Event('webkitpresentationmodechanged'));
      })()
      """,
      in: nil,
      contentWorld: .defaultClient
    )

    try await eventually(timeout: .seconds(3)) { webView.isPictureInPictureActive }
    #expect(audioSpy.activeOwners == [webView.pipAudioOwner])

    // Exit PiP in the child iframe.
    _ = try await webView.evaluateJavaScript(
      """
      (() => {
        const frame = document.getElementById('child');
        const doc = frame.contentDocument;
        const win = frame.contentWindow;
        const video = doc.getElementById('v');
        Object.defineProperty(video, 'webkitPresentationMode', { value: 'inline', configurable: true });
        video.dispatchEvent(new win.Event('webkitpresentationmodechanged'));
      })()
      """,
      in: nil,
      contentWorld: .defaultClient
    )

    try await eventually(timeout: .seconds(3)) { !webView.isPictureInPictureActive }
    #expect(audioSpy.activeOwners.isEmpty)
  }

  // MARK: - 5. WebContent process termination recovery

  @Test("WebContent process termination resets parked PiP state and releases audio lease")
  func webContentTerminationResetsParkedPiP() async throws {
    let coordinator = makeTestPiPCoordinator()
    let audioSpy = coordinator.audioSession as! PiPTestAudioSessionSpy
    let window = makeTestWindow()
    defer { tearDownWindow(window) }

    let url = try #require(URL(string: "https://youtube.catbird.blue/?v=M7lc1UVf-VE"))
    let container = ExternalMediaWebViewContainer(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    let webView = AutoPausingWKWebView(frame: container.bounds, configuration: ExternalMediaWebView.makeConfiguration())
    webView.pipCoordinator = coordinator
    webView.sessionURL = url
    container.attach(webView)
    window.rootViewController?.view.addSubview(container)
    window.layoutIfNeeded()

    webView.updateFramePresentationState(frameID: "frame-1", isPiP: true, isFullscreen: false)
    coordinator.handleDismantle(webView: webView, url: url)
    container.removeFromSuperview()
    await yieldMainTurn()

    #expect(webView.isPictureInPictureActive)
    #expect(coordinator.retainedWebViewCount == 1)
    #expect(audioSpy.activeOwners == [webView.pipAudioOwner])

    webView.navigationDelegate?.webViewWebContentProcessDidTerminate?(webView)
    await yieldMainTurn()

    #expect(!webView.isPictureInPictureActive)
    #expect(coordinator.retainedWebViewCount == 0)
    #expect(audioSpy.activeOwners.isEmpty)
    #expect(webView.superview == nil)
  }

  // MARK: - 6. Native AVPlayer PiP regressions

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
    let window = makeTestWindow(rootView: AnyView(PiPModernToggleHost(box: hostView)))
    defer { tearDownWindow(window) }

    try await eventually { player.timeControlStatus == .playing }
    showPlayer = false
    hostView.showPlayer = showPlayer
    await settleWindow(window)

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
    let content1 = NativeFeedRowEmbedContent.VideoContent(
      postID: "post-1",
      modelID: model1ID,
      cid: cid1,
      playlistURL: url1,
      thumbnailURL: nil,
      aspectRatio: 16.0 / 9.0,
      rawAspectRatio: nil,
      alt: nil,
      isGif: false,
      postDate: Date()
    )
    let content2 = NativeFeedRowEmbedContent.VideoContent(
      postID: "post-2",
      modelID: "post-2-\(cid2.string)",
      cid: cid2,
      playlistURL: url2,
      thumbnailURL: nil,
      aspectRatio: 16.0 / 9.0,
      rawAspectRatio: nil,
      alt: nil,
      isGif: false,
      postDate: Date()
    )

    embedView.configure(
      content1,
      targetSize: CGSize(width: 320, height: 180),
      typography: typography,
      colors: colors,
      autoplayVideos: true,
      largerAltTextBadges: false
    )
    embedView.didEnterViewport(appSettings: appState.appSettings)
    // Wait for viewportSettleDelay (120ms) to attach activePlayer.
    try await Task.sleep(for: .milliseconds(220))

    // Reconfigure the same view with a different video while video 1 is in PiP.
    embedView.configure(
      content2,
      targetSize: CGSize(width: 320, height: 180),
      typography: typography,
      colors: colors,
      autoplayVideos: true,
      largerAltTextBadges: false
    )

    #expect(player1.pauseCount == 0)
    #expect(player1.timeControlStatus == .playing)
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

  private func makeTestPiPCoordinator() -> ExternalMediaPiPCoordinator {
    ExternalMediaPiPCoordinator(audioSession: PiPTestAudioSessionSpy())
  }

  private func makeTestWindow(rootView: AnyView? = nil) -> UIWindow {
    let window: UIWindow
    if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
      window = UIWindow(windowScene: scene)
    } else {
      window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    }
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    if let rootView {
      window.rootViewController = UIHostingController(rootView: rootView)
    } else {
      let vc = UIViewController()
      vc.view.frame = window.bounds
      window.rootViewController = vc
    }
    window.isHidden = false
    window.makeKeyAndVisible()
    window.layoutIfNeeded()
    return window
  }

  private func tearDownWindow(_ window: UIWindow) {
    window.isHidden = true
    window.rootViewController = nil
    window.windowScene = nil
  }

  private func yieldMainTurn() async {
    await Task.yield()
    try? await Task.sleep(for: .milliseconds(20))
  }

  private func settleWindow(_ window: UIWindow) async {
    for _ in 0..<8 {
      window.setNeedsLayout()
      window.layoutIfNeeded()
      await Task.yield()
    }
  }

  private func fixtureAppState() async throws -> AppState {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://pip-lifecycle.invalid")))
    return AppState(userDID: "did:plc:piplifecyclefixture", client: client)
  }

  private func eventually(
    timeout: Duration = .seconds(5),
    _ condition: () -> Bool
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() {
      guard clock.now < deadline else {
        Issue.record("Condition did not become true within \(timeout)")
        throw PiPTestError.timeout
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}

private enum PiPTestError: Error { case timeout }

@MainActor
private final class PiPTestAudioSessionSpy: VideoPlaybackAudioSession {
  private(set) var activeOwners: Set<UUID> = []

  func acquireVideoPlayback(owner: UUID) {
    activeOwners.insert(owner)
  }

  func releaseVideoPlayback(owner: UUID) {
    activeOwners.remove(owner)
  }
}

private final class TestNavigationWaiter: NSObject, WKNavigationDelegate {
  var didFinish = false

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    didFinish = true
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
  override var currentItem: AVPlayerItem? { item }
  override var timeControlStatus: AVPlayer.TimeControlStatus { fixtureStatus }
  override func replaceCurrentItem(with item: AVPlayerItem?) { self.item = item }
  override func play() { fixtureStatus = .playing }
  override func playImmediately(atRate rate: Float) { fixtureStatus = .playing }
  override func pause() {
    pauseCount += 1
    fixtureStatus = .paused
  }
  override func seek(to time: CMTime) {}
  override func addPeriodicTimeObserver(
    forInterval interval: CMTime, queue: DispatchQueue?, using block: @escaping @Sendable (CMTime) -> Void
  ) -> Any { NSObject() }
  override func removeTimeObserver(_ observer: Any) {}
}
#endif
