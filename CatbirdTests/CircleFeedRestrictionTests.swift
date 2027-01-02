import Foundation
import Petrel
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@Suite("Circle feed restrictions", .serialized)
@MainActor
struct CircleFeedRestrictionTests {
  @Test("A refused feed recovers on a successful read for the same account", arguments: [false, true])
  func restrictionRetry(detail: Bool) async throws {
    let account = "did:plc:alice"
    let transport = MockCircleTransport(errorToThrow: CircleError.accountRestricted)
    let model = CircleFeedModel(
      service: CircleService(transport: transport),
      space: detail ? CircleTestFixtures.familyURI : nil,
      accountDID: account,
      cache: CircleFeedCache(),
      authCoordinator: CircleAppViewAuthCoordinator()
    )

    await #expect(throws: CircleError.accountRestricted) {
      try await model.load()
    }
    #expect(model.accessState == .active)
    #expect(model.error == .accountRestricted)

    await transport.setErrorToThrow(nil)
    try await model.load(activeAccountCheck: { "did:plc:bob" })
    #expect(model.error == .accountRestricted)

    try await model.load(activeAccountCheck: { account })
    #expect(model.error == nil)
    #expect(model.accessState == .active)
  }

  @Test("A pagination refusal hides posting until a first-page retry", arguments: [false, true])
  func paginationRestriction(detail: Bool) async throws {
    let transport = MockCircleTransport(nextCursor: "more")
    let model = CircleFeedModel(
      service: CircleService(transport: transport),
      space: detail ? CircleTestFixtures.familyURI : nil,
      accountDID: "did:plc:alice",
      cache: CircleFeedCache(),
      authCoordinator: CircleAppViewAuthCoordinator()
    )
    try await model.load()
    await transport.setErrorToThrow(CircleError.accountRestricted)
    try await model.loadMore(activeAccountCheck: { "did:plc:bob" })
    #expect(model.error == nil)

    await #expect(throws: CircleError.accountRestricted) {
      try await model.loadMore()
    }
    #expect(model.accessState == .active)
    #expect(model.error == .accountRestricted)

    await transport.setErrorToThrow(CircleError.upstreamUnavailable)
    await #expect(throws: CircleError.upstreamUnavailable) {
      try await model.load()
    }
    #expect(model.error == .accountRestricted)

    await transport.setErrorToThrow(nil)
    try await model.loadMore()
    #expect(await transport.feedCallCount == 1)
    #expect(model.error == .accountRestricted)
    try await model.load()
    #expect(model.error == nil)
    #expect(await transport.lastQueriedCursor == nil)
  }

  @Test("Encrypted posting key lookup preserves accountRestricted instead of masking as encryptionUnavailable")
  func postingKeyErrorPreservesAccountRestricted() {
    #expect(CircleService.postingKeyError(CircleError.accountRestricted) == .accountRestricted)
  }

  @Test("Restricted accounts cannot open New Circle Post via SceneNavigationContext while public compose still opens")
  func presentPostComposerBlocksCircleDestinationWhenRestricted() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:restrictedcircle", client: client)
    defer { appState.cleanup() }
    let context = SceneNavigationContext(appState: appState, sceneID: UUID())

    appState.isCatbirdAccountRestricted = true
    context.presentPostComposer(destination: .circle(CircleTestFixtures.family))
    #expect(context.postComposerRequest == nil)
    #expect(
      appState.toastManager.currentToast?.message
        == CircleError.accountRestricted.userFacingMessage()
    )

    context.presentPostComposer(destination: .public)
    #expect(context.postComposerRequest?.destination == CircleDestination.public)
  }
}

#if os(iOS)
  extension CirclePageControlsTests {
    @Test("A restriction replaces posting controls until refresh and preserves the draft", arguments: [false, true])
    func restrictionHidesPosting(detail: Bool) async throws {
      let family = CircleTestFixtures.family
      let page: CirclePageHost.Page = detail ? .circle(family) : .overview
      let host = try await CirclePageHost(
        page, circles: [family, CircleTestFixtures.work], unfinishedPost: .circle(family))
      defer { host.close() }
      try #require(await host.element { $0.label == "Nothing Shared Yet" } != nil, host.spoken)
      try #require(await host.composeButton() != nil, host.spoken)

      host.appState.isCatbirdAccountRestricted = true
      let retry = try #require(await host.element { $0.identifier == "circles.retryRestriction" }, host.spoken)
      #expect(host.now { $0.label == "Appeal" } != nil, host.spoken)
      #expect(host.now { $0.identifier == CirclePageHost.composeIdentifier } == nil)
      let toolbar = detail ? "Circle actions and settings" : "Create Circle"
      for title in ["Nothing Shared Yet", "New Circle Post", "New Post in Family", toolbar] {
        #expect(host.now { $0.label == title } == nil, host.spoken)
      }
      #expect(host.sceneContext.composerEditingSession.hasMinimizedDraft)
      #expect(host.sceneContext.postComposerRequest == nil)
      let window = host.window
      let png = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
        #expect(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
      }
      Attachment.record(Array(png), named: detail ? "circle-restricted.png" : "circles-restricted.png")

      #expect(retry.object.accessibilityActivate())
      let button = try #require(await host.composeButton(), host.spoken)
      #expect(!host.appState.isCatbirdAccountRestricted)
      #expect(host.now { $0.identifier == "circles.retryRestriction" } == nil)
      #expect(button.label == "Resume draft")
      #expect(button.object.accessibilityActivate())
      #expect(host.sceneContext.postComposerRequest?.id == host.draftRequest.id)
    }
  }
#endif
