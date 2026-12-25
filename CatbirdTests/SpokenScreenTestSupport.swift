import Petrel
import SwiftUI
import Testing
import UIKit

@testable import Catbird

/// What a screen says to VoiceOver, now and since it opened.
@MainActor
final class SpokenScreen {
  let page: UIView
  private(set) var said: Set<String> = []

  init(_ page: UIView) {
    self.page = page
  }

  var labels: [String] {
    AppAccessibility.elements(in: page).compactMap(\.label)
  }

  func wait(for words: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let end = ContinuousClock.now + .seconds(5)
    while !said.contains(where: { $0.contains(words) }), ContinuousClock.now < end {
      try await read()
    }
    #expect(
      said.contains { $0.contains(words) }, "The screen said: \(said.sorted())", sourceLocation: sourceLocation)
  }

  private func read() async throws {
    try await Task.sleep(for: .milliseconds(20))
    page.layoutIfNeeded()
    said.formUnion(labels)
  }

  /// Presses the button called `label` once it is there.
  func press(_ label: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    try await wait(for: label, sourceLocation: sourceLocation)
    let button = try #require(
      AppAccessibility.elements(in: page).last { $0.label == label && $0.traits.contains(.button) },
      "The screen has no button called \(label): \(labels)", sourceLocation: sourceLocation)
    #expect(button.object.accessibilityActivate(), sourceLocation: sourceLocation)
  }
}

/// Shows `content` on a screen of its own while `check` reads it.
@MainActor
func withSpokenScreen(
  showing content: some View, client: ATProtoClient, _ check: (SpokenScreen) async throws -> Void
) async throws {
  let appState = await writableTestAppState(client: client)
  let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
  let restore = AppAccessibility.enable()
  let window = UIWindow(windowScene: windowScene)
  window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
  let controller = UIHostingController(
    rootView: NavigationStack { content }
      .environment(SceneNavigationContext(appState: appState, sceneID: UUID()))
      .applyAppStateEnvironment(appState))
  window.rootViewController = controller
  window.makeKeyAndVisible()
  window.layoutIfNeeded()
  defer {
    window.isHidden = true
    window.rootViewController = nil
    restore()
    appState.cleanup()
  }
  try await check(SpokenScreen(controller.view))
}

@MainActor
func withSpokenScreen(
  showing content: some View, server: ProfileSectionStubServer, _ check: (SpokenScreen) async throws -> Void
) async throws {
  defer { ProfileSectionStubProtocol.release(server) }
  let client = try await ModerationStateNetworkHook.withProtocol(ProfileSectionStubProtocol.self) {
    await ATProtoClient(baseURL: server.baseURL)
  }
  try await withSpokenScreen(showing: content, client: client, check)
}
