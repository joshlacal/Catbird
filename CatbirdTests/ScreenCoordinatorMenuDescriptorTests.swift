import Foundation
import Petrel
import Testing

@testable import Catbird

#if os(iOS)
  import SwiftUI
  import UIKit
#endif

@Suite("Screen Coordinator Menu Descriptors")
@MainActor
struct ScreenCoordinatorMenuDescriptorTests {
  // MARK: - ProfileMenuDescriptor

  @Test("Current user profile menu descriptor reflects share URL, live status, and sign-out busy state")
  func currentUserProfileMenuDescriptor() throws {
    let shareURL = try #require(URL(string: "https://bsky.app/profile/alice.bsky.social"))
    let liveOff = ProfileMenuDescriptor.currentUser(
      context: ProfileCurrentUserMenuContext(
        did: nil,
        shareURL: shareURL,
        isLiveFeatureEnabled: false,
        hasActiveLiveStatus: false,
        isSignOutBusy: false,
        isDeveloperModeEnabled: false
      )
    )
    #expect(liveOff.sections.map(\.id) == ["share", "account"])
    #expect(
      liveOff.flattenedActionIDs == [
        .shareProfile(shareURL), .previewLoggedOut, .labelsOnAccount, .switchAccount, .signOut
      ]
    )

    let liveActiveBusy = ProfileMenuDescriptor.currentUser(
      context: ProfileCurrentUserMenuContext(
        did: nil,
        shareURL: nil,
        isLiveFeatureEnabled: true,
        hasActiveLiveStatus: true,
        isSignOutBusy: true,
        isDeveloperModeEnabled: false
      )
    )
    #expect(liveActiveBusy.sections.map(\.id) == ["preview", "account"])
    #expect(
      liveActiveBusy.flattenedActionIDs == [
        .previewLoggedOut, .editOrGoLive, .labelsOnAccount, .switchAccount, .signOut
      ]
    )
    let accountActions = liveActiveBusy.sections[1].items.compactMap { item -> ProfileMenuAction? in
      guard case .action(let action) = item else { return nil }
      return action
    }
    let signOut = try #require(accountActions.first(where: { $0.id == .signOut }))
    #expect(signOut.isDestructive)
    #expect(signOut.isDisabled)
  }

  @Test("Other user profile menu descriptor matches standard account actions")
  func otherUserStandardProfileMenuDescriptor() throws {
    let shareURL = try #require(URL(string: "https://bsky.app/profile/bob.bsky.social"))
    let standard = ProfileMenuDescriptor.otherUser(
      context: ProfileOtherUserMenuContext(
        did: "did:plc:bob", handle: "bob.bsky.social", shareURL: shareURL,
        hasGermAction: true, verificationAction: nil, isLabeler: false, isSubscribedToLabeler: false,
        isCopilotAvailable: true, areRepostsMuted: false, isMuting: false,
        muteRemainingDescription: nil, isBlocking: false
      )
    )
    #expect(standard.sections.map(\.id) == ["top", "copilot", "collections", "feed", "moderation"])
    var expectedIDs: [ProfileMenuActionID] = [
      .shareProfile(shareURL), .previewLoggedOut, .germDM, .askCatbird, .addToList, .addToStarterPacks,
      .searchProfile, .toggleMutedReposts(currentlyMuted: false), .reportProfile
    ]
    expectedIDs.append(contentsOf: TimedMuteDuration.allCases.map { .muteUser($0) })
    expectedIDs.append(.toggleBlock)
    #expect(standard.flattenedActionIDs == expectedIDs)
  }

  @Test("Other user profile menu descriptor matches labeler account actions")
  func otherUserLabelerProfileMenuDescriptor() throws {
    let shareURL = try #require(URL(string: "https://bsky.app/profile/mod.bsky.social"))
    let labeler = ProfileMenuDescriptor.otherUser(
      context: ProfileOtherUserMenuContext(
        did: "did:plc:labeler", handle: "mod.bsky.social", shareURL: shareURL,
        hasGermAction: false, verificationAction: nil, isLabeler: true, isSubscribedToLabeler: true,
        isCopilotAvailable: false, areRepostsMuted: true, isMuting: true,
        muteRemainingDescription: "2h remaining", isBlocking: true
      )
    )
    #expect(labeler.sections.map(\.id) == ["top", "labeler", "feed", "moderation"])
    #expect(
      labeler.flattenedActionIDs == [
        .shareProfile(shareURL), .previewLoggedOut, .toggleLabelerSubscription(wasSubscribed: true),
        .searchProfile, .toggleMutedReposts(currentlyMuted: true),
        .reportProfile, .unmuteUser, .toggleBlock
      ]
    )
    let moderationItems = try #require(labeler.sections.last?.items)
    let unmuteAction = moderationItems.compactMap { item -> ProfileMenuAction? in
      guard case .action(let action) = item, action.id == .unmuteUser else { return nil }
      return action
    }.first
    #expect(unmuteAction?.subtitle == "2h remaining")
  }

  // MARK: - FeedMenuDescriptor

  @Test("Feed overflow menu descriptor omits empty sections")
  func feedOverflowMenuEmptyDescriptor() {
    let empty = FeedMenuDescriptor.overflowMenu(
      context: FeedMenuContext(
        hasShowInHome: false, isCopilotAvailable: false, generatorURI: nil,
        likeMenuTitle: "Like Feed", isLiked: false, isLiking: false,
        displayedLikeCount: 0, shareURL: nil
      )
    )
    #expect(empty.isEmpty)
    #expect(empty.flattenedActionIDs.isEmpty)
  }

  @Test("Feed overflow menu descriptor includes generator actions consistently")
  func feedOverflowMenuFullDescriptor() throws {
    let shareURL = try #require(URL(string: "https://bsky.app/profile/alice.bsky.social/feed/cats"))
    let feedURI = "at://did:plc:alice/app.bsky.feed.generator/cats"
    let full = FeedMenuDescriptor.overflowMenu(
      context: FeedMenuContext(
        hasShowInHome: true, isCopilotAvailable: true, generatorURI: feedURI,
        likeMenuTitle: "Unlike Feed (42)", isLiked: true, isLiking: true,
        displayedLikeCount: 42, shareURL: shareURL
      )
    )
    #expect(full.sections.map(\.id) == ["home", "copilot", "generatorPrimary", "generatorModeration"])
    #expect(
      full.flattenedActionIDs == [
        .showInHome, .askCatbird, .toggleLike, .likedBy(feedURI: feedURI),
        .shareFeed(shareURL), .reportFeed
      ]
    )
    let generatorActions = full.sections[2].items.compactMap { item -> FeedMenuAction? in
      guard case .action(let action) = item else { return nil }
      return action
    }
    let likeAction = try #require(generatorActions.first(where: { $0.id == .toggleLike }))
    #expect(likeAction.isDisabled)
    #expect(likeAction.systemImage == "heart.fill")

    let reportAction = try #require(
      full.sections[3].items.compactMap { item -> FeedMenuAction? in
        guard case .action(let action) = item else { return nil }
        return action
      }.first
    )
    #expect(reportAction.id == .reportFeed)
    #expect(reportAction.isDestructive)
  }

  @Test("Feed overflow menu descriptor omits Liked By when like count is zero")
  func feedOverflowMenuOmitsLikedByAtZero() {
    let descriptor = FeedMenuDescriptor.overflowMenu(
      context: FeedMenuContext(
        hasShowInHome: false, isCopilotAvailable: false,
        generatorURI: "at://did:plc:alice/app.bsky.feed.generator/quiet",
        likeMenuTitle: "Like Feed", isLiked: false, isLiking: false,
        displayedLikeCount: 0, shareURL: nil
      )
    )
    #expect(descriptor.flattenedActionIDs == [.toggleLike, .reportFeed])
  }
}

#if os(iOS)
  extension ScreenCoordinatorMenuDescriptorTests {
    @Test("iOS UIMenu builder mirrors ProfileMenuDescriptor action set")
    func profileUIMenuMirrorsDescriptor() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: "did:plc:menuparity", client: client)
      defer { appState.cleanup() }

      let shareURL = try #require(URL(string: "https://bsky.app/profile/alice.bsky.social"))
      let descriptor = ProfileMenuDescriptor.currentUser(
        context: ProfileCurrentUserMenuContext(
          did: nil,
          shareURL: shareURL,
          isLiveFeatureEnabled: true,
          hasActiveLiveStatus: false,
          isSignOutBusy: true,
          isDeveloperModeEnabled: false
        )
      )
      let uiMenu = descriptor.makeUIMenu(appState: appState) { _ in }
      let renderedTitles = Self.flattenedUIActionTitles(in: uiMenu)
      let expectedTitles = descriptor.sections.flatMap { section in
        section.items.compactMap { item -> String? in
          switch item {
          case .action(let action):
            return action.title
          case .shareLink(_, let title, _):
            return title
          case .timelineAuthorChoices, .muteSubmenu:
            return nil
          }
        }
      }
      #expect(renderedTitles == expectedTitles)
    }

    @Test("iOS UIMenu builder mirrors FeedMenuDescriptor action set")
    func feedUIMenuMirrorsDescriptor() throws {
      let shareURL = try #require(URL(string: "https://bsky.app/profile/alice.bsky.social/feed/cats"))
      let descriptor = FeedMenuDescriptor.overflowMenu(
        context: FeedMenuContext(
          hasShowInHome: true, isCopilotAvailable: true,
          generatorURI: "at://did:plc:alice/app.bsky.feed.generator/cats",
          likeMenuTitle: "Like Feed (7)", isLiked: false, isLiking: false,
          displayedLikeCount: 7, shareURL: shareURL
        )
      )
      let uiMenu = descriptor.makeUIMenu { _ in }
      let renderedTitles = Self.flattenedUIActionTitles(in: uiMenu)
      let expectedTitles = descriptor.sections.flatMap { section in
        section.items.map { item -> String in
          switch item {
          case .action(let action):
            return action.title
          case .shareLink(_, let title, _):
            return title
          }
        }
      }
      #expect(renderedTitles == expectedTitles)
    }

    @Test("FeedScreenSwiftUIChromeState initializes title and overflow descriptor for Discover Feeds preview")
    func feedSwiftUIChromeStateInitializesFromGenerator() throws {
      let uri = try ATProtocolURI(uriString: "at://did:plc:alice/app.bsky.feed.generator/cats")
      let creator = AppBskyActorDefs.ProfileView(
        did: try DID(didString: "did:plc:alice"),
        handle: try Handle(handleString: "alice.bsky.social"),
        displayName: "Alice"
      )
      let generator = AppBskyFeedDefs.GeneratorView(
        uri: uri,
        cid: CIDString(CID.fromBlob(Data("cat-feed-fixture".utf8))),
        did: try DID(didString: "did:plc:alice"),
        creator: creator,
        displayName: "Cat Photos",
        description: "Daily cats",
        descriptionFacets: nil,
        avatar: nil,
        likeCount: 12,
        acceptsInteractions: nil,
        labels: nil,
        viewer: nil,
        contentMode: nil,
        indexedAt: ATProtocolDate(date: Date())
      )

      let chrome = FeedScreenSwiftUIChromeState(
        uri: uri,
        initialGenerator: generator,
        initialTitle: nil,
        hasShowInHome: true
      )
      #expect(chrome.title == "Cat Photos")
      let actionIDs = chrome.overflowMenuDescriptor.flattenedActionIDs
      #expect(actionIDs.contains(.showInHome))
      #expect(actionIDs.contains(.toggleLike))
      #expect(actionIDs.contains(.likedBy(feedURI: uri.uriString())))
      #expect(actionIDs.contains(.reportFeed))
      #expect(
        actionIDs.contains(where: { actionID in
          if case .shareFeed = actionID { return true }
          return false
        })
      )
    }

    @Test("ProfileScreenSwiftUIChromeState mirrors ProfileViewController title, scroll state, and moderation menu")
    func profileSwiftUIChromeStateSyncsFromController() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: "did:plc:viewer", client: client)
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }
      var path = CatbirdNavigationPath()
      let pathBinding = Binding(get: { path }, set: { path = $0 })

      let controller = ProfileViewController(
        did: "did:plc:otheruser",
        isProfileTabRoot: false,
        appState: appState,
        appStateManager: AppStateManager.shared,
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment(),
        pathBinding: pathBinding
      )
      let profile = try AppBskyActorDefs.ProfileViewDetailed(
        did: DID(didString: "did:plc:otheruser"),
        handle: Handle(handleString: "other.bsky.social"),
        displayName: "Other User"
      )
      controller.viewModel.seedPostsForTesting(.init(profile: profile))
      controller.isHeaderScrolledPast = true

      let chrome = ProfileScreenSwiftUIChromeState()
      chrome.sync(from: controller)

      #expect(chrome.inlineTitle == "Other User")
      #expect(chrome.isHeaderScrolledPast)
      #expect(chrome.loadedProfileDID == "did:plc:otheruser")
      let descriptor = try #require(chrome.menuDescriptor)
      let actionIDs = descriptor.flattenedActionIDs
      #expect(actionIDs.contains(.reportProfile))
      #expect(actionIDs.contains(.toggleBlock))
      #expect(actionIDs.contains(.muteUser(.indefinite)))
    }

    private static func flattenedUIActionTitles(in menu: UIMenu) -> [String] {
      menu.children.flatMap { element -> [String] in
        if let action = element as? UIAction {
          return [action.title]
        }
        if let submenu = element as? UIMenu {
          return Self.flattenedUIActionTitles(in: submenu)
        }
        return []
      }
    }
  }
#endif

extension ProfileMenuDescriptor {
  fileprivate var flattenedActionIDs: [ProfileMenuActionID] {
    self.sections.flatMap { section in
      section.items.flatMap { item -> [ProfileMenuActionID] in
        switch item {
        case .action(let action):
          return [action.id]
        case .shareLink(let url, _, _):
          return [.shareProfile(url)]
        case .timelineAuthorChoices:
          return []
        case .muteSubmenu(_, _, let durations):
          return durations.map { .muteUser($0) }
        }
      }
    }
  }
}

extension FeedMenuDescriptor {
  fileprivate var flattenedActionIDs: [FeedMenuActionID] {
    self.sections.flatMap { section in
      section.items.map { item in
        switch item {
        case .action(let action):
          return action.id
        case .shareLink(let url, _, _):
          return .shareFeed(url)
        }
      }
    }
  }
}
