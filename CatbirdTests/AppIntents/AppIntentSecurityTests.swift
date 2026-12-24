//
//  AppIntentSecurityTests.swift
//  CatbirdTests
//
//  Verifies Stitch bcb5563e / bf984bff:
//  - All 31 background App Intents require local device authentication.
//  - BskyConversationEntity.displayRepresentation redacts private message previews.
//  - BskyConversationQuery restricts lookups to the active account only.
//

import AppIntents
import CatbirdShared
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("App Intent lock-screen security")
struct AppIntentSecurityTests {
  @Test("All 21 generated background App Intents require local device authentication")
  func generatedIntentsRequireLocalDeviceAuthentication() {
    let generatedIntents: [any AppIntent.Type] = [
      AuthorPostsIntent.self,
      BlockProfileIntent.self,
      DiscoverFeedsIntent.self,
      FollowProfileIntent.self,
      FollowersIntent.self,
      FollowingIntent.self,
      GetProfileIntent.self,
      GetTimelineIntent.self,
      LikePostIntent.self,
      LikedPostsIntent.self,
      MuteActorIntent.self,
      RepostPostIntent.self,
      SearchPostsIntent.self,
      SearchProfilesIntent.self,
      SuggestedProfilesIntent.self,
      UnblockProfileIntent.self,
      UnfollowProfileIntent.self,
      UnlikePostIntent.self,
      UnmuteActorIntent.self,
      UnreadNotificationCountIntent.self,
      UnrepostPostIntent.self
    ]

    #expect(generatedIntents.count == 21)
    for intentType in generatedIntents {
      #expect(
        intentType.authenticationPolicy == .requiresLocalDeviceAuthentication,
        "Expected \(intentType) to require local device authentication"
      )
    }
  }

  @Test("All hand-written Bluesky DM and post background intents require local device authentication")
  func handWrittenBackgroundIntentsRequireLocalDeviceAuthentication() {
    let handWrittenIntents: [any AppIntent.Type] = [
      SendDirectMessageIntent.self,
      GetConversationsIntent.self,
      GetUnreadDMCountIntent.self,
      MarkConversationReadIntent.self,
      CreatePostIntent.self,
      ComposePostIntent.self
    ]

    #expect(handWrittenIntents.count == 6)
    for intentType in handWrittenIntents {
      #expect(
        intentType.authenticationPolicy == .requiresLocalDeviceAuthentication,
        "Expected \(intentType) to require local device authentication"
      )
    }
  }

  #if os(iOS) && canImport(GeoToolbox) && compiler(>=6.4)
    @Test("All 5 MLS Messages Schema intents require local device authentication")
    func messagesSchemaIntentsRequireLocalDeviceAuthentication() {
    guard #available(iOS 27.0, *) else { return }

      let mlsIntents: [any AppIntent.Type] = [
        CatbirdDraftMessageSchemaIntent.self,
      CatbirdSendMessageSchemaIntent.self,
      CatbirdEditSentMessageSchemaIntent.self,
      CatbirdUnsendMessageSchemaIntent.self,
      CatbirdSetMessageReadStatusSchemaIntent.self
    ]

      #expect(mlsIntents.count == 5)
      for intentType in mlsIntents {
      #expect(
        intentType.authenticationPolicy == .requiresLocalDeviceAuthentication,
        "Expected \(intentType) to require local device authentication"
      )
    }
  }
  #endif

  @Test("BskyConversationEntity displayRepresentation omits private lastMessagePreview")
  func conversationDisplayRepresentationRedactsLastMessagePreview() throws {
    let secretText = "Top secret lock-screen DM payload 948271"
    let convo = try BskyConversationEntityTests.convoView(
      lastMessage: .chatBskyConvoDefsMessageView(try BskyConversationEntityTests.messageView(text: secretText)),
      displayName: "Alex Rivera",
      unreadCount: 2
    )
    let entity = BskyConversationEntity(from: convo, currentUserDID: BskyConversationEntityTests.selfDID)
    let rep = entity.displayRepresentation

    #expect(String(localized: rep.title) == "Alex Rivera")
    let subtitle = rep.subtitle.map { String(localized: $0) } ?? ""
    #expect(!subtitle.contains(secretText))
    #expect(subtitle.contains("2"))

    let readConvo = try BskyConversationEntityTests.convoView(
      lastMessage: .chatBskyConvoDefsMessageView(try BskyConversationEntityTests.messageView(text: secretText)),
      displayName: "Alex Rivera",
      unreadCount: 0
    )
    let readEntity = BskyConversationEntity(from: readConvo, currentUserDID: BskyConversationEntityTests.selfDID)
    let readSubtitle = readEntity.displayRepresentation.subtitle.map { String(localized: $0) } ?? ""
    #expect(!readSubtitle.contains(secretText))
    #expect(readSubtitle == "@alex.bsky.social")
  }

  @Test("BskyConversationQuery restricts candidate accounts to activeDID only")
  func conversationQueryScopesToActiveAccountOnly() async throws {
    let suiteName = "test.app-intents.convo-scope.\(UUID().uuidString)"
    let store = try #require(UserDefaults(suiteName: suiteName))
    defer { store.removePersistentDomain(forName: suiteName) }

    // Seed secondary accounts without an active account.
    let secondaryAccounts = [
      WidgetAccount(
        did: "did:plc:secondary1111111111111111",
        handle: "other.bsky.social",
        displayName: "Other",
        avatarURL: nil
      )
    ]
    store.set(try JSONEncoder().encode(secondaryAccounts), forKey: "sharedAccounts")

    try await IntentAccountResolver.$store.withValue(store) {
      #expect(BskyConversationQuery.candidateAccountDIDs().isEmpty)
      await #expect(throws: IntentError.self) {
        _ = try await BskyConversationQuery().entities(for: ["3l5convoid123"])
      }

      store.set("did:plc:active0000000000000000000", forKey: IntentAccountResolver.activeAccountDIDKey)
      #expect(BskyConversationQuery.candidateAccountDIDs() == ["did:plc:active0000000000000000000"])
    }
  }

  @Test("AppLockIntentGuard blocks DM access when App Lock is enabled and authentication fails")
  func appLockIntentGuardBlocksUnauthorizedDMIntents() async throws {
    let suiteName = "test.app-intents.app-lock.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = AppLockPreferenceStore(
      keychain: FakeAppLockKeychain(),
      accessGroup: "test.blue.catbird.shared",
      legacyDefaults: defaults
    )
    store.setEnabled(true)

    await #expect(throws: IntentError.self) {
      try await AppLockIntentGuard.requireUnlockedForDirectMessages(
        preferenceStore: store,
        isCoordinatorUnlocked: { false },
        authenticate: { false }
      )
    }

    // Succeeds once device-owner authentication succeeds.
    try await AppLockIntentGuard.requireUnlockedForDirectMessages(
      preferenceStore: store,
      isCoordinatorUnlocked: { false },
      authenticate: { true }
    )

    // Succeeds without prompting when App Lock is disabled.
    store.setEnabled(false)
    try await AppLockIntentGuard.requireUnlockedForDirectMessages(
      preferenceStore: store,
      isCoordinatorUnlocked: { false },
      authenticate: { false }
    )
  }
}
