#if os(iOS)
import Foundation
import Petrel
import Testing
import UIKit
@testable import Catbird

/// The options menu built outside `PostView`, as native rows build it: from a context the
/// caller owns rather than from a SwiftUI view's state.
@MainActor
@Suite("Post options menu builder")
struct PostOptionsMenuBuilderTests {
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    private func sectionTitles(
      viewer: String, feedInteractionTarget target: FeedInteractionTarget?, includeRequest: Bool = true
    ) async throws -> [[String]] {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://menu.fixture.invalid")))
      let appState = AppState(userDID: viewer, client: client, regulatoryChecker: NoAgePrompt())
      defer { appState.cleanup() }
      await appState.ageAccess.refreshRequirements()
    let post = try FeedRowTestPosts.cachedPost().feedViewPost.post
      let item = AppBskyFeedDefs.FeedViewPost(
        post: post, reply: nil, reason: nil, feedContext: "fixture-context",
        reqId: includeRequest ? "fixture-request" : nil)
      let feedType = target.map { "\(viewer)-feed:\($0.feedURI)" } ?? "timeline"
      let row = try #require(CachedFeedViewPost(from: item, feedType: feedType))
      let preference = FeedRowPreference(
        post: row, target: target, viewerDID: viewer, appState: appState, resolve: { (row, target) },
        confirmLess: { _ in Issue.record("Building the menu cannot submit feedback") })
    let context = PostOptionsMenuContext(
      postState: PostState(postBox: EquatableBox(post), currentUserDid: viewer),
      contextMenuViewModel: PostContextMenuViewModel(appState: appState, post: post),
      viewModel: PostViewModel(post: post, appState: appState),
        appState: appState, feedPreference: preference, visibilityContext: .public)
    return PostOptionsMenuBuilder.elements(post: post, context: context).map { section in
      (section as? UIMenu)?.children.map(\.title) ?? []
    }
  }

  private var copilotSections: [[String]] {
    CopilotAvailability.isAvailable ? [["Ask Catbird"]] : []
  }

    private var translateSections: [[String]] {
      PostManualTranslation.isSupported ? [["Translate"]] : []
    }

    @Test("An accepted generator without an originating request offers no preference actions")
    func incompleteExposure() async throws {
      let target = FeedInteractionTarget(
        feedURI: "at://did:plc:generator/app.bsky.feed.generator/fixture", generatorDID: "did:plc:generator")
      let sections = try await sectionTitles(
        viewer: "did:plc:viewer", feedInteractionTarget: target, includeRequest: false)
      let titles = sections.flatMap { $0 }
      #expect(titles.contains("Bookmark"))
      #expect(!titles.contains("Show More Like This"))
      #expect(!titles.contains("Show Less Like This"))
    }

  @Test("Another author's post offers list, feedback and moderation actions")
  func otherAuthorsPost() async throws {
    let target = FeedInteractionTarget(
      feedURI: "at://did:plc:generator/app.bsky.feed.generator/fixture", generatorDID: "did:plc:generator")
    let sections = try await sectionTitles(viewer: "did:plc:viewer", feedInteractionTarget: target)
      #expect(
        sections == [["Bookmark", "Add Author to List", "Preview as Logged Out"]] + translateSections + copilotSections
          + [
            ["Show More Like This", "Show Less Like This"],
            ["Hide from Timeline", "Slow Down"],
            ["Mute User", "Block User", "Mute Thread", "Hide Post", "Report Post"]
          ])
  }

  @Test("The viewer's own post offers pinning, interaction settings, labels and deletion")
  func ownPost() async throws {
    let sections = try await sectionTitles(viewer: "did:plc:fixture", feedInteractionTarget: nil)
      #expect(
        sections == [["Bookmark", "Preview as Logged Out"]] + translateSections + copilotSections + [
          ["Mute Thread", "Pin to Profile", "Edit Interaction Settings", "View Labels", "Delete Post"]
        ])
  }

  @Test("A muted thread shows Unmute Thread with remaining time and flips back to Mute Thread after unmuting")
  func mutedThreadShowsUnmuteAndFlipsBack() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:viewer", client: client)
    appState.graphManager.muteThreadOverride = { _ in true }
    appState.graphManager.unmuteThreadOverride = { _ in true }

    let post = try FeedRowTestPosts.cachedPost().feedViewPost.post
    let contextMenuVM = PostContextMenuViewModel(appState: appState, post: post)
    let context = PostOptionsMenuContext(
      postState: PostState(postBox: EquatableBox(post), currentUserDid: "did:plc:viewer"),
      contextMenuViewModel: contextMenuVM,
      viewModel: PostViewModel(post: post, appState: appState),
        appState: appState, feedPreference: nil, visibilityContext: .public
    )

    await contextMenuVM.muteThread(duration: .oneDay)
    let mutedActions = PostOptionsMenuBuilder.elements(post: post, context: context)
      .compactMap { $0 as? UIMenu }
      .flatMap(\.children)
    let unmuteAction = mutedActions.compactMap { $0 as? UIAction }.first { $0.title == "Unmute Thread" }
    #expect(unmuteAction != nil)
    #expect(unmuteAction?.subtitle != nil)

    await contextMenuVM.unmuteThread()
    let unmutedTitles = PostOptionsMenuBuilder.elements(post: post, context: context)
      .compactMap { $0 as? UIMenu }
      .flatMap { $0.children.map(\.title) }
    #expect(unmutedTitles.contains("Mute Thread"))
    #expect(!unmutedTitles.contains("Unmute Thread"))
  }

  @Test("Circle posts omit public Bluesky actions (List, Bookmark, Hide, Mute Thread, Pin, Interaction Settings, Labels)")
  func circlePostsOmitPublicBlueskyActions() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let post = try FeedRowTestPosts.cachedPost().feedViewPost.post
    let circle = CircleTestFixtures.family

      // Another author's Circle post: Translate (when supported), Mute User, Block User, Report Post
    let otherAppState = AppState(userDID: "did:plc:viewer", client: client)
    let otherContext = PostOptionsMenuContext(
      postState: PostState(postBox: EquatableBox(post), currentUserDid: "did:plc:viewer"),
      contextMenuViewModel: PostContextMenuViewModel(appState: otherAppState, post: post),
      viewModel: PostViewModel(post: post, appState: otherAppState, visibilityContext: .circle(circle)),
        appState: otherAppState, feedPreference: nil, visibilityContext: .circle(circle)
    )
    let otherSections = PostOptionsMenuBuilder.elements(post: post, context: otherContext).map { section in
      (section as? UIMenu)?.children.map(\.title) ?? []
    }
      #expect(otherSections == translateSections + [["Mute User", "Block User", "Report Post"]])

      // Viewer's own Circle post: Translate (when supported), Delete Post
    let ownAppState = AppState(userDID: "did:plc:fixture", client: client)
    let ownContext = PostOptionsMenuContext(
      postState: PostState(postBox: EquatableBox(post), currentUserDid: "did:plc:fixture"),
      contextMenuViewModel: PostContextMenuViewModel(appState: ownAppState, post: post),
      viewModel: PostViewModel(post: post, appState: ownAppState, visibilityContext: .circle(circle)),
        appState: ownAppState, feedPreference: nil, visibilityContext: .circle(circle)
    )
    let ownSections = PostOptionsMenuBuilder.elements(post: post, context: ownContext).map { section in
      (section as? UIMenu)?.children.map(\.title) ?? []
    }
      #expect(ownSections == translateSections + [["Delete Post"]])
    }

    @Test("Empty, whitespace-only, and non-post records omit Translate")
    func emptyAndWhitespacePostsOmitTranslate() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: "did:plc:viewer", client: client)
      let emptyPost = try FeedRowTestPosts.cachedPost(text: "", withImageEmbed: true).feedViewPost.post
      let whitespacePost = try FeedRowTestPosts.cachedPost(text: "   \n\t  ").feedViewPost.post
      let foreignPost = try FeedRowTestPosts.cachedPostWithForeignRecord().feedViewPost.post

      for post in [emptyPost, whitespacePost, foreignPost] {
        #expect(PostManualTranslation.translatableText(for: post) == nil)
        let context = PostOptionsMenuContext(
          postState: PostState(postBox: EquatableBox(post), currentUserDid: "did:plc:viewer"),
          contextMenuViewModel: PostContextMenuViewModel(appState: appState, post: post),
          viewModel: PostViewModel(post: post, appState: appState),
          appState: appState, feedPreference: nil, visibilityContext: .public
        )
        let titles = PostOptionsMenuBuilder.elements(post: post, context: context)
          .compactMap { $0 as? UIMenu }
          .flatMap { $0.children.map(\.title) }
        #expect(!titles.contains("Translate"))
      }
    }

    @Test("Manual translation updates PostState presentation lifecycle and handles Simulator availability")
    func manualTranslationPresentationLifecycle() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: "did:plc:viewer", client: client)
      let post = try FeedRowTestPosts.cachedPost(text: "Bonjour").feedViewPost.post
      let replacement = try FeedRowTestPosts.cachedPost(text: "Hola", postKey: "two").feedViewPost.post
      let postState = PostState(postBox: EquatableBox(post), currentUserDid: "did:plc:viewer")

      #expect(
        PostManualTranslation.translatableText(for: post)
          == (PostManualTranslation.isSupported ? "Bonjour" : nil))
      #expect(!postState.hasPresentation)

      postState.showingTranslationSheet = true
      #expect(postState.hasPresentation)

      postState.reset(for: EquatableBox(replacement), currentUserDid: "did:plc:viewer")
      #expect(!postState.showingTranslationSheet)
      #expect(!postState.hasPresentation)

      PostManualTranslation.trigger(postState: postState, appState: appState)
      #if targetEnvironment(simulator)
        #expect(!postState.showingTranslationSheet)
        #expect(appState.toastManager.currentToast?.message == PostManualTranslation.simulatorUnavailableMessage)
      #else
        #expect(postState.showingTranslationSheet)
        #expect(postState.hasPresentation)
      #endif
  }
}
#endif
