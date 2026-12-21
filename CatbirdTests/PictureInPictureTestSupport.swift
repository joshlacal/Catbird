#if os(iOS)
  import AVFoundation
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  import WebKit
  @testable import Catbird

  /// Parent of the native and external-media Picture in Picture suites. Serialized so their tests
  /// never interleave: they drive real windows and the shared video coordinator.
  @MainActor
  @Suite("Picture in Picture", .serialized)
  enum PictureInPictureTests {}

  enum PiPTestError: Error { case timeout }

  /// Shared fixtures for the Picture in Picture suites.
  @MainActor
  enum PiPTest {
    static func makeCoordinator() -> (ExternalMediaPiPCoordinator, PiPTestAudioSessionSpy) {
      let audioSpy = PiPTestAudioSessionSpy()
      return (ExternalMediaPiPCoordinator(audioSession: audioSpy), audioSpy)
    }

    /// A web view attached to a fresh container that is installed in `window`.
    static func makeAttachedWebView(
      coordinator: ExternalMediaPiPCoordinator,
      in window: UIWindow,
      sessionURL: URL? = nil
    ) -> (ExternalMediaWebViewContainer, AutoPausingWKWebView) {
      let container = ExternalMediaWebViewContainer(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
      let webView = AutoPausingWKWebView(
        frame: container.bounds, configuration: ExternalMediaWebView.makeConfiguration())
      webView.pipCoordinator = coordinator
      if let sessionURL {
        webView.sessionURL = sessionURL
      }
      container.attach(webView)
      window.rootViewController?.view.addSubview(container)
      window.layoutIfNeeded()
      return (container, webView)
    }

    static func makeWindow(rootView: AnyView? = nil) -> UIWindow {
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
        let rootController = UIViewController()
        rootController.view.frame = window.bounds
        window.rootViewController = rootController
      }
      window.isHidden = false
      window.makeKeyAndVisible()
      window.layoutIfNeeded()
      return window
    }

    static func tearDown(_ window: UIWindow) {
      window.isHidden = true
      window.rootViewController = nil
      window.windowScene = nil
    }

    static func yieldMainTurn() async {
      await Task.yield()
      try? await Task.sleep(for: .milliseconds(20))
    }

    static func settle(_ window: UIWindow) async {
      for _ in 0..<8 {
        window.setNeedsLayout()
        window.layoutIfNeeded()
        await Task.yield()
      }
    }

    static func eventually(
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

  @MainActor
  final class PiPTestAudioSessionSpy: VideoPlaybackAudioSession {
    private(set) var activeOwners: Set<UUID> = []

    func acquireVideoPlayback(owner: UUID) {
      activeOwners.insert(owner)
    }

    func releaseVideoPlayback(owner: UUID) {
      activeOwners.remove(owner)
    }
  }
#endif
