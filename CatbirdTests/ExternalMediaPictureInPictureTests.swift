#if os(iOS)
  import Foundation
  import SwiftUI
  import Testing
  import UIKit
  import WebKit
  @testable import Catbird

  extension PictureInPictureTests {
    @MainActor
    @Suite("External media Picture in Picture lifecycle")
    struct ExternalMediaPictureInPictureTests {
      // MARK: - 1. Non-PiP tab-detach auto-pause (P282)

      @Test("Detaching a non-PiP WebView from its window pauses media playback")
      func nonPiPDetachAutoPauses() async throws {
        let (coordinator, audioSpy) = PiPTest.makeCoordinator()
        let window = PiPTest.makeWindow()
        defer { PiPTest.tearDown(window) }

        let (container, webView) = PiPTest.makeAttachedWebView(coordinator: coordinator, in: window)

        #expect(webView.pauseAllMediaCallCount == 0)
        #expect(audioSpy.activeOwners.isEmpty)

        container.removeFromSuperview()
        await PiPTest.yieldMainTurn()

        #expect(webView.pauseAllMediaCallCount == 1)
        #expect(webView.window == nil)
        #expect(audioSpy.activeOwners.isEmpty)
      }

      // MARK: - 2. Tab switch while PiP is active & restore / ghost-audio prevention

      @Test("Tab switch preserves PiP playback offscreen and restores to container on return")
      func pipSurvivesTabSwitchAndRestoresOnReturn() async throws {
        let (coordinator, audioSpy) = PiPTest.makeCoordinator()
        let window = PiPTest.makeWindow()
        defer { PiPTest.tearDown(window) }

        let (container, webView) = PiPTest.makeAttachedWebView(coordinator: coordinator, in: window)

        webView.updateFramePresentationState(frameID: "frame-1", isPiP: true, isFullscreen: false)
        #expect(webView.isPictureInPictureActive)
        #expect(audioSpy.activeOwners == [webView.pipAudioOwner])

        // Simulate UITabBarController detaching the Home tab subtree.
        container.removeFromSuperview()
        await PiPTest.yieldMainTurn()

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
        await PiPTest.yieldMainTurn()

        #expect(webView.superview === container)
        #expect(webView.frame == container.bounds)
        #expect(webView.pauseAllMediaCallCount == 0)
        #expect(audioSpy.activeOwners == [webView.pipAudioOwner])

        webView.updateFramePresentationState(frameID: "frame-1", isPiP: false, isFullscreen: false)
        #expect(audioSpy.activeOwners.isEmpty)
      }

      @Test("Stopping PiP while on another tab pauses playback to avoid ghost audio and releases lease")
      func stoppingPiPWhileContainerDetachedPausesAndReleasesLease() async throws {
        let (coordinator, audioSpy) = PiPTest.makeCoordinator()
        let window = PiPTest.makeWindow()
        defer { PiPTest.tearDown(window) }

        let (container, webView) = PiPTest.makeAttachedWebView(coordinator: coordinator, in: window)

        webView.updateFramePresentationState(frameID: "frame-1", isPiP: true, isFullscreen: false)
        container.removeFromSuperview()
        await PiPTest.yieldMainTurn()

        #expect(webView.window === window)
        #expect(webView.pauseAllMediaCallCount == 0)

        // User closes/restores PiP while still viewing another tab.
        webView.updateFramePresentationState(frameID: "frame-1", isPiP: false, isFullscreen: false)
        await PiPTest.yieldMainTurn()

        #expect(webView.pauseAllMediaCallCount == 1)
        #expect(audioSpy.activeOwners.isEmpty)
        #expect(webView.superview === container)
      }

      // MARK: - 3. Feed switch / cell reuse dismantle, reclaim, and leak-free teardown

      @Test("Feed switch dismantle preserves PiP, reclaims the live webView, and frees it on PiP stop")
      func pipSurvivesFeedSwitchReclaimsAndCleansUp() async throws {
        let (coordinator, audioSpy) = PiPTest.makeCoordinator()
        let window = PiPTest.makeWindow()
        defer { PiPTest.tearDown(window) }

        let url = try #require(URL(string: "https://youtube.catbird.blue/?v=dQw4w9WgXcQ"))
        let initialView = makeExternalMediaView(url: url, coordinator: coordinator)
        let firstCoordinator = initialView.makeCoordinator()
        let firstContainer = ExternalMediaWebViewContainer(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        let firstWebView = AutoPausingWKWebView(
          frame: firstContainer.bounds, configuration: ExternalMediaWebView.makeConfiguration())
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
        await PiPTest.yieldMainTurn()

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
        await PiPTest.yieldMainTurn()

        #expect(firstWebView.superview === secondContainer)

        try await dismantleAgainAndEndPiP(
          firstWebView, in: secondContainer, view: initialView, coordinator: coordinator, audioSpy: audioSpy)

        // Drop the local strong reference and confirm zero retain cycles remain.
        do {
          _ = reclaimed
        }
        // Note: firstWebView is still held in this function scope until we inspect a helper-created instance.
        try await verifyWeakReleaseOfParkedWebView(coordinator: coordinator, audioSpy: audioSpy, window: window)
      }

      /// Dismantles a second time while PiP is active, then ends PiP completely.
      private func dismantleAgainAndEndPiP(
        _ webView: AutoPausingWKWebView,
        in container: ExternalMediaWebViewContainer,
        view: ExternalMediaWebView,
        coordinator: ExternalMediaPiPCoordinator,
        audioSpy: PiPTestAudioSessionSpy
      ) async throws {
        let secondCoordinator = view.makeCoordinator()
        webView.navigationDelegate = secondCoordinator
        webView.uiDelegate = secondCoordinator
        ExternalMediaWebView.dismantleUIView(container, coordinator: secondCoordinator)
        container.removeFromSuperview()
        await PiPTest.yieldMainTurn()

        weak var weakWebView: AutoPausingWKWebView? = webView
        let audioOwner = webView.pipAudioOwner
        #expect(weakWebView != nil)

        webView.updateFramePresentationState(frameID: "yt-frame", isPiP: false, isFullscreen: false)
        await PiPTest.yieldMainTurn()

        #expect(webView.pauseAllMediaCallCount == 1)
        #expect(webView.stopLoadingCallCount == 1)
        #expect(webView.superview == nil)
        #expect(!audioSpy.activeOwners.contains(audioOwner))
        #expect(coordinator.retainedWebViewCount == 0)
      }

      private func verifyWeakReleaseOfParkedWebView(
        coordinator: ExternalMediaPiPCoordinator,
        audioSpy: PiPTestAudioSessionSpy,
        window: UIWindow
      ) async throws {
        let url = try #require(URL(string: "https://youtube.catbird.blue/?v=jNQXAC9IVRw"))
        weak var weakWebView: AutoPausingWKWebView?

        do {
          let (container, webView) = PiPTest.makeAttachedWebView(
            coordinator: coordinator, in: window, sessionURL: url)
          weakWebView = webView

          webView.updateFramePresentationState(frameID: "leak-frame", isPiP: true, isFullscreen: false)
          coordinator.handleDismantle(webView: webView, url: url)
          container.removeFromSuperview()
          await PiPTest.yieldMainTurn()
        }

        try await PiPTest.eventually { weakWebView != nil }
        weakWebView?.updateFramePresentationState(frameID: "leak-frame", isPiP: false, isFullscreen: false)
        await PiPTest.yieldMainTurn()

        try await PiPTest.eventually { weakWebView == nil }
        #expect(audioSpy.activeOwners.isEmpty)
      }

      private func makeExternalMediaView(
        url: URL,
        coordinator: ExternalMediaPiPCoordinator
      ) -> ExternalMediaWebView {
        var isLoading = false
        var hasError = false
        return ExternalMediaWebView(
          url: url,
          shouldBlur: false,
          isLoading: Binding(get: { isLoading }, set: { isLoading = $0 }),
          hasError: Binding(get: { hasError }, set: { hasError = $0 }),
          pipCoordinator: coordinator
        )
      }

      // MARK: - 4. Cross-frame .defaultClient script injection & CSP isolation

      @Test("Cross-frame defaultClient script tracks subframe PiP under strict page CSP without exposing page handler")
      func defaultClientScriptTracksSubframePiPUnderStrictCSP() async throws {
        let (coordinator, audioSpy) = PiPTest.makeCoordinator()
        let window = PiPTest.makeWindow()
        defer { PiPTest.tearDown(window) }

        let baseURL = try #require(URL(string: "https://youtube.catbird.blue/?v=dQw4w9WgXcQ"))
        let configuration = ExternalMediaWebView.makeConfiguration()
        let webView = AutoPausingWKWebView(
          frame: CGRect(x: 0, y: 0, width: 320, height: 200), configuration: configuration)
        webView.pipCoordinator = coordinator
        webView.sessionURL = baseURL

        let navDelegate = PiPNavigationWaiter()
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
        try await PiPTest.eventually(timeout: .seconds(5)) { navDelegate.didFinish }

        // Page world must not see the presentation message handler.
        let pageHandlerType =
          try await webView.evaluateJavaScript(
            "typeof window.webkit?.messageHandlers?.catbirdMediaPresentation",
            in: nil,
            contentWorld: .page
          ) as? String
        #expect(pageHandlerType == "undefined")

        // Trigger PiP events inside the child srcdoc iframe from .defaultClient world.
        try await setChildVideoPresentationMode("picture-in-picture", in: webView)

        try await PiPTest.eventually(timeout: .seconds(3)) { webView.isPictureInPictureActive }
        #expect(audioSpy.activeOwners == [webView.pipAudioOwner])

        // Exit PiP in the child iframe.
        try await setChildVideoPresentationMode("inline", in: webView)

        try await PiPTest.eventually(timeout: .seconds(3)) { !webView.isPictureInPictureActive }
        #expect(audioSpy.activeOwners.isEmpty)
      }

      /// Sets the child iframe video's presentation mode and fires its change event from the
      /// `.defaultClient` world.
      private func setChildVideoPresentationMode(_ mode: String, in webView: WKWebView) async throws {
        _ = try await webView.evaluateJavaScript(
          """
          (() => {
            const frame = document.getElementById('child');
            const doc = frame.contentDocument;
            const win = frame.contentWindow;
            const video = doc.getElementById('v');
            Object.defineProperty(video, 'webkitPresentationMode', { value: '\(mode)', configurable: true });
            video.dispatchEvent(new win.Event('webkitpresentationmodechanged'));
          })()
          """,
          in: nil,
          contentWorld: .defaultClient
        )
      }

      // MARK: - 5. WebContent process termination recovery

      @Test("WebContent process termination resets parked PiP state and releases audio lease")
      func webContentTerminationResetsParkedPiP() async throws {
        let (coordinator, audioSpy) = PiPTest.makeCoordinator()
        let window = PiPTest.makeWindow()
        defer { PiPTest.tearDown(window) }

        let url = try #require(URL(string: "https://youtube.catbird.blue/?v=M7lc1UVf-VE"))
        let (container, webView) = PiPTest.makeAttachedWebView(
          coordinator: coordinator, in: window, sessionURL: url)

        webView.updateFramePresentationState(frameID: "frame-1", isPiP: true, isFullscreen: false)
        coordinator.handleDismantle(webView: webView, url: url)
        container.removeFromSuperview()
        await PiPTest.yieldMainTurn()

        #expect(webView.isPictureInPictureActive)
        #expect(coordinator.retainedWebViewCount == 1)
        #expect(audioSpy.activeOwners == [webView.pipAudioOwner])

        webView.navigationDelegate?.webViewWebContentProcessDidTerminate?(webView)
        await PiPTest.yieldMainTurn()

        #expect(!webView.isPictureInPictureActive)
        #expect(coordinator.retainedWebViewCount == 0)
        #expect(audioSpy.activeOwners.isEmpty)
        #expect(webView.superview == nil)
      }
    }
  }

  private final class PiPNavigationWaiter: NSObject, WKNavigationDelegate {
    var didFinish = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      didFinish = true
    }
  }
#endif
