import Foundation
import Observation
import os
import Petrel
import SwiftUI
import Testing
@testable import Catbird

@Suite("NavigationDestination synthesized Hashable & Equatable invariants")
struct NavigationDestinationSynthesizedTests {
  private func makeURI(_ rkey: String) throws -> ATProtocolURI {
    try ATProtocolURI(uriString: "at://did:plc:navtest123456/app.bsky.feed.post/\(rkey)")
  }

  private func makeCircle(name: String, memberCount: Int = 3) throws -> CircleSummary {
    CircleSummary(
      uri: try SpaceRef(uriString: "at:space/did:plc:navtest123456/blue.catbird.circle/3abc"),
      circleId: try TID(tidString: "3l7familycirc"),
      name: name,
      owner: try DID(didString: "did:plc:navtest123456"),
      memberCount: memberCount,
      muted: false,
      latestKeyVersion: nil
    )
  }

  @Test("Payload-less cases are self-equal and pairwise distinct")
  func payloadlessCases() {
    var cases: [NavigationDestination] = [
      .timeline,
      .createList,
      .listManager,
      .listDiscovery,
      .bookmarks,
      .activitySubscriptions,
      .circlesFeed,
      .videoFeed,
    ]
    #if os(iOS)
    cases.append(.chatTab)
    #endif

    #expect(Set(cases).count == cases.count)
    for destination in cases {
      #expect(destination == destination)
      #expect(destination.hashValue == destination.hashValue)
    }
  }

  @Test("ATProtocolURI-backed cases match by URI string and stay distinct across cases")
  func uriCases() throws {
    let uriA1 = try makeURI("aaa")
    let uriA2 = try makeURI("aaa")
    let uriB = try makeURI("bbb")

    let sameURIDifferentCases: [NavigationDestination] = [
      .post(uriA1),
      .feed(uriA1),
      .list(uriA1),
      .editList(uriA1),
      .listFeed(uriA1),
      .listMembers(uriA1),
      .starterPack(uriA1),
    ]
    #expect(Set(sameURIDifferentCases).count == sameURIDifferentCases.count)

    let postA1 = NavigationDestination.post(uriA1)
    let postA2 = NavigationDestination.post(uriA2)
    let postB = NavigationDestination.post(uriB)
    #expect(postA1 == postA2)
    #expect(Set([postA1, postA2]).count == 1)
    #expect(postA1 != postB)

    let notifAB1 = NavigationDestination.notificationActivity([uriA1, uriB])
    let notifAB2 = NavigationDestination.notificationActivity([uriA2, uriB])
    let notifBA = NavigationDestination.notificationActivity([uriB, uriA1])
    #expect(notifAB1 == notifAB2)
    #expect(Set([notifAB1, notifAB2]).count == 1)
    #expect(notifAB1 != notifBA)
  }

  @Test("String-backed cases stay distinct across cases even with identical payloads")
  func stringCases() {
    let value = "shared-value"
    var cases: [NavigationDestination] = [
      .profile(value),
      .hashtag(value),
      .topic(value),
      .starterPackShort(value),
      .postLikes(value),
      .postReposts(value),
      .postQuotes(value),
    ]
    #if os(iOS)
    cases.append(.conversation(value))
    cases.append(.mlsConversation(value))
    #endif

    #expect(Set(cases).count == cases.count)
    #expect(NavigationDestination.profile(value) == .profile(String(value)))
    #expect(NavigationDestination.profile(value) != .profile("other"))
  }

  @Test("Circle destinations compare full CircleSummary equality and consistent hashes")
  func circleCases() throws {
    let uri = try makeURI("circlepost")
    let circleA1 = try makeCircle(name: "Family", memberCount: 3)
    let circleA2 = try makeCircle(name: "Family", memberCount: 3)
    let circleRenamed = try makeCircle(name: "Close Friends", memberCount: 3)

    let detail1 = NavigationDestination.circleDetail(circleA1)
    let detail2 = NavigationDestination.circleDetail(circleA2)
    let detailRenamed = NavigationDestination.circleDetail(circleRenamed)
    #expect(detail1 == detail2)
    #expect(Set([detail1, detail2]).count == 1)
    #expect(detail1 != detailRenamed)

    let post1 = NavigationDestination.circlePost(uri, circleA1)
    let post2 = NavigationDestination.circlePost(uri, circleA2)
    let postRenamed = NavigationDestination.circlePost(uri, circleRenamed)
    #expect(post1 == post2)
    #expect(Set([post1, post2]).count == 1)
    #expect(post1 != postRenamed)
  }

  @Test("NavigationPostIdentity equates and hashes solely by post.uri")
  func postIdentityByURI() throws {
    let uriA = try makeURI("video-a")
    let uriB = try makeURI("video-b")
    let author = try DID(didString: "did:plc:navtest123456")

    let postAOriginal = PublicPostTestFixtures.makePostView(uri: uriA, authorDID: author, text: "v1")
    let postARefreshed = PublicPostTestFixtures.makePostView(uri: uriA, authorDID: author, text: "v2 refreshed")
    let postB = PublicPostTestFixtures.makePostView(uri: uriB, authorDID: author, text: "v1")

    #expect(postAOriginal != postARefreshed)

    let id1 = NavigationPostIdentity(postAOriginal)
    let id2 = NavigationPostIdentity(postARefreshed)
    let id3 = NavigationPostIdentity(postB)

    #expect(id1 == id2)
    #expect(Set([id1, id2]).count == 1)
    #expect(id1 != id3)

    let route1 = NavigationDestination.videoFeedStartingAt(postAOriginal)
    let route2 = NavigationDestination.videoFeedStartingAt(postARefreshed)
    let route3 = NavigationDestination.videoFeedStartingAt(postB)

    #expect(route1 == route2)
    #expect(Set([route1, route2]).count == 1)
    #expect(route1 != route3)
  }

  @Test("Settings destinations preserve route equality and hashing")
  func settingsCases() {
    let home1 = NavigationDestination.settings(.home)
    let home2 = NavigationDestination.settings(.home)
    let appearance = NavigationDestination.settings(.appearance)
    #expect(home1 == home2)
    #expect(Set([appearance, appearance]).count == 1)
    #expect(home1 != appearance)
  }
}

@Suite("@Entry EnvironmentValues, @Observable LinkAnimationStateManager, and CatbirdPreviewEnvironment")
struct CatbirdCleanupVerificationTests {
  @Test("Migrated @Entry EnvironmentValues preserve core defaults")
  func coreEnvironmentEntriesDefaults() {
    let env = EnvironmentValues()

    #expect(!env.isPreviewMode)
    #expect(env.previewNetworkMode == .real)
    #expect(!env.adultContentEnabled)
    #expect(env.fontManager === FontManager.environmentDefault)
    #expect(env.toastManager === ToastManager.environmentDefault)
    #expect(env.catbirdTheme == CatbirdThemeColors.environmentDefault)
    #expect(env.moderationPolicy == .failClosed)
    #expect(env.themeManager == nil)
    #expect(env.containerViewportSize == nil)
    #expect(!env.skyAnimationPaused)
    #expect(env.composerTransitionNamespace == nil)
    #expect(env.mainComposeOverlayActions == nil)
  }

  @Test("Migrated @Entry EnvironmentValues preserve feature defaults")
  func featureEnvironmentEntriesDefaults() {
    let env = EnvironmentValues()

    #expect(env.feedInteractionTarget == nil)
    #expect(env.embedCornerRadius == ConcentricCornerRadius.standaloneEmbed)
    #expect(env.currentFeedType == nil)
    #expect(env.invalidateFeedRowHeight == nil)
    #expect(env.feedHeaderView == nil)
    #expect(env.moderationRevealSubject.isEmpty)
    #expect(env.moderationListFilterExemptDID == nil)
    #expect(env.feedPostID == nil)
    #expect(!env.isReadOnlyPostPreview)
    #expect(env.postID.isEmpty)
    #expect(!env.listsUseLocalNavigation)
    #expect(env.settingsDraftGuard == nil)
    #expect(!env.inSideDrawer)
    #if DEBUG
    #expect(env.chatPresentationFixtureRecords.isEmpty)
    #expect(env.feedPreferenceLoadObserver == nil)
    #expect(env.feedPreferenceEditorFactory == nil)
    #endif
    #if os(iOS)
    #expect(env.chatTranscriptTopInset == 0)
    #expect(env.chatTranscriptTopBannerInset == 0)
    #expect(env.chatTranscriptBottomInset == 0)
    #endif
  }

  @Test("Migrated @Entry EnvironmentValues round-trip mutations")
  func environmentEntriesMutation() {
    var env = EnvironmentValues()

    env.isPreviewMode = true
    env.previewNetworkMode = .mock
    env.adultContentEnabled = true
    env.skyAnimationPaused = true
    env.embedCornerRadius = .lg
    env.moderationRevealSubject = "at://did:plc:test/app.bsky.feed.post/1"
    env.moderationListFilterExemptDID = "did:plc:test"
    env.feedPostID = "post-123"
    env.isReadOnlyPostPreview = true
    env.postID = "post-456"
    env.listsUseLocalNavigation = true
    env.inSideDrawer = true
    #if os(iOS)
    env.chatTranscriptTopInset = 16
    env.chatTranscriptTopBannerInset = 24
    env.chatTranscriptBottomInset = 32
    #endif

    #expect(env.isPreviewMode)
    #expect(env.previewNetworkMode == .mock)
    #expect(env.adultContentEnabled)
    #expect(env.skyAnimationPaused)
    #expect(env.embedCornerRadius == .lg)
    #expect(env.moderationRevealSubject == "at://did:plc:test/app.bsky.feed.post/1")
    #expect(env.moderationListFilterExemptDID == "did:plc:test")
    #expect(env.feedPostID == "post-123")
    #expect(env.isReadOnlyPostPreview)
    #expect(env.postID == "post-456")
    #expect(env.listsUseLocalNavigation)
    #expect(env.inSideDrawer)
    #if os(iOS)
    #expect(env.chatTranscriptTopInset == 16)
    #expect(env.chatTranscriptTopBannerInset == 24)
    #expect(env.chatTranscriptBottomInset == 32)
    #endif
  }

  @MainActor
  @Test("LinkAnimationStateManager tracks mutations via @Observable without ObservableObject")
  func linkAnimationStateManagerObservation() {
    let manager = LinkAnimationEnhancer.LinkAnimationStateManager()
    let observedChange = OSAllocatedUnfairLock(initialState: false)

    withObservationTracking {
      _ = manager.isDialogAnimating
    } onChange: {
      observedChange.withLock { $0 = true }
    }

    manager.isDialogAnimating = true
    #expect(observedChange.withLock { $0 })

    manager.resetAllStates()
    #expect(!manager.isDialogAnimating)
    #expect(manager.dialogScale == 1.0)
    #expect(manager.dialogOpacity == 1.0)
    #expect(manager.backgroundBlur == 0.0)
  }

  @MainActor
  @Test("CatbirdPreviewEnvironment prepares shared offline fixture AppState")
  func previewModifierSharedContext() async throws {
    let appState = try await CatbirdPreviewEnvironment.makeSharedContext()
    #expect(appState.userDID == PreviewContainer.fixtureUserDID)
  }
}
