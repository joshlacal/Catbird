import Petrel
import Testing

@testable import Catbird

extension CatbirdOAuthScopesTests {
  @Test("AppView coverage distinguishes granted, upgradeable preset, expanded rpc, legacy, and unsupported custom DIDs")
  func appViewCoverageAcrossSessionTypes() {
    let granular = Set(CatbirdOAuthScopes.granularSignInScopes)
    let legacy = Set(CatbirdOAuthScopes.legacySignInScopes)
    let customDID = "did:web:custom.example.org#bsky_appview"

    // Granular default session: Bluesky granted, Blacksky/Eurosky upgradeable, arbitrary custom unsupported.
    #expect(
      CatbirdOAuthScopes.appViewCoverage(
        forServiceDID: CatbirdOAuthScopes.defaultBlueskyAppViewDID,
        grantedScopes: granular
      ) == .granted
    )
    #expect(
      CatbirdOAuthScopes.appViewCoverage(
        forServiceDID: "did:web:api.blacksky.community#bsky_appview",
        grantedScopes: granular
      ) == .upgradeable(.blackskyAppView)
    )
    #expect(
      CatbirdOAuthScopes.appViewCoverage(
        forServiceDID: "did:web:api.eurosky.network#bsky_appview",
        grantedScopes: granular
      ) == .upgradeable(.euroskyAppView)
    )
    #expect(
      CatbirdOAuthScopes.appViewCoverage(forServiceDID: customDID, grantedScopes: granular)
        == .unsupported
    )

    // Granular session with upgraded Blacksky include: scope grants Blacksky directly.
    let upgradedBlacksky = granular.union([GatewayPermission.blackskyAppView.rawValue])
    #expect(
      CatbirdOAuthScopes.appViewCoverage(
        forServiceDID: "did:web:api.blacksky.community#bsky_appview",
        grantedScopes: upgradedBlacksky
      ) == .granted
    )

    // Expanded rpc: grants cover the named audience (both encoded %23 and raw #).
    let expandedCustom: Set<String> = [
      "atproto",
      "rpc?aud=did:web:custom.example.org%23bsky_appview&lxm=app.bsky.feed.getTimeline"
    ]
    #expect(
      CatbirdOAuthScopes.appViewCoverage(forServiceDID: customDID, grantedScopes: expandedCustom)
        == .granted
    )
    #expect(
      CatbirdOAuthScopes.appViewCoverage(
        forServiceDID: "did:web:other.example.org#bsky_appview",
        grantedScopes: expandedCustom
      ) == .unsupported
    )

    // Legacy transition:generic covers all AppView DIDs including custom DIDs.
    #expect(
      CatbirdOAuthScopes.appViewCoverage(forServiceDID: customDID, grantedScopes: legacy)
        == .granted
    )
  }

  @Test(
    "Chat coverage handles granular include, expanded rpc, legacy transition:chat.bsky, and unsupported custom DIDs")
  func chatCoverageAcrossSessionTypes() {
    let granular = Set(CatbirdOAuthScopes.granularSignInScopes)
    let legacy = Set(CatbirdOAuthScopes.legacySignInScopes)
    let customChatDID = "did:web:chat.example.org#bsky_chat"

    #expect(
      CatbirdOAuthScopes.chatCoverage(
        forServiceDID: CatbirdOAuthScopes.defaultBlueskyChatDID,
        grantedScopes: granular
      ) == .granted
    )
    #expect(
      CatbirdOAuthScopes.chatCoverage(forServiceDID: customChatDID, grantedScopes: granular)
        == .unsupported
    )

    // transition:generic alone does not grant chat.bsky; transition:chat.bsky does.
    #expect(
      CatbirdOAuthScopes.chatCoverage(forServiceDID: customChatDID, grantedScopes: ["atproto", "transition:generic"])
        == .unsupported
    )
    #expect(
      CatbirdOAuthScopes.chatCoverage(forServiceDID: customChatDID, grantedScopes: legacy)
        == .granted
    )

    // Expanded rpc: grants for chat.bsky cover the matching custom chat DID.
    let expandedCustomChat: Set<String> = [
      "atproto",
      "rpc?aud=did:web:chat.example.org%23bsky_chat&lxm=chat.bsky.convo.listConvos"
    ]
    #expect(
      CatbirdOAuthScopes.chatCoverage(forServiceDID: customChatDID, grantedScopes: expandedCustomChat)
        == .granted
    )
  }

  @Test("Sign-in profile compatibility allows presets under granular and custom DIDs under legacy")
  func signInProfileServiceDIDCompatibility() {
    let customAppView = "did:web:custom.example.org#bsky_appview"
    let customChat = "did:web:chat.example.org#bsky_chat"

    #expect(
      CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(
        CatbirdOAuthScopes.defaultBlueskyAppViewDID,
        kind: .appView,
        profile: .granular
      )
    )
    #expect(
      CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(
        "did:web:api.blacksky.community#bsky_appview",
        kind: .appView,
        profile: .granular
      )
    )
    #expect(
      CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(
        "did:web:api.eurosky.network#bsky_appview",
        kind: .appView,
        profile: .granular
      )
    )
    #expect(
      !CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(
        customAppView,
        kind: .appView,
        profile: .granular
      )
    )
    #expect(
      CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(
        CatbirdOAuthScopes.defaultBlueskyChatDID,
        kind: .chat,
        profile: .granular
      )
    )
    #expect(
      !CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(
        customChat,
        kind: .chat,
        profile: .granular
      )
    )

  }

  @Test("The legacy sign-in profile allows custom AppView and chat DIDs")
  func legacyProfileAllowsCustomServiceDIDs() {
    let customAppView = "did:web:custom.example.org#bsky_appview"
    let customChat = "did:web:chat.example.org#bsky_chat"

    #expect(
      CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(
        customAppView,
        kind: .appView,
        profile: .legacy
      )
    )
    #expect(
      CatbirdOAuthScopes.isServiceDIDSupportedForSignIn(
        customChat,
        kind: .chat,
        profile: .legacy
      )
    )
  }

  @Test("customServerMismatch flags uncovered custom DIDs only when granted scopes are known")
  func customServerMismatchDetection() {
    let granular = Set(CatbirdOAuthScopes.granularSignInScopes)
    let legacy = Set(CatbirdOAuthScopes.legacySignInScopes)
    let customAppView = "did:web:custom.example.org#bsky_appview"
    let customChat = "did:web:chat.example.org#bsky_chat"

    // Empty granted scopes (unknown/offline) never produce false positives.
    #expect(
      CatbirdOAuthScopes.customServerMismatch(
        appViewDID: customAppView,
        chatDID: customChat,
        grantedScopes: []
      ) == nil
    )

    // Legacy sessions cover custom DIDs with no mismatch.
    #expect(
      CatbirdOAuthScopes.customServerMismatch(
        appViewDID: customAppView,
        chatDID: customChat,
        grantedScopes: legacy
      ) == nil
    )

    // Upgradeable AppView presets are not reported as unsupported custom mismatches.
    #expect(
      CatbirdOAuthScopes.customServerMismatch(
        appViewDID: "did:web:api.blacksky.community#bsky_appview",
        chatDID: CatbirdOAuthScopes.defaultBlueskyChatDID,
        grantedScopes: granular
      ) == nil
    )

    // Uncovered custom AppView and chat DIDs are accurately flagged.
    let appOnly = CatbirdOAuthScopes.customServerMismatch(
      appViewDID: customAppView,
      chatDID: CatbirdOAuthScopes.defaultBlueskyChatDID,
      grantedScopes: granular
    )
    #expect(appOnly == .init(appViewUnsupported: true, chatUnsupported: false))

    let chatOnly = CatbirdOAuthScopes.customServerMismatch(
      appViewDID: CatbirdOAuthScopes.defaultBlueskyAppViewDID,
      chatDID: customChat,
      grantedScopes: granular
    )
    #expect(chatOnly == .init(appViewUnsupported: false, chatUnsupported: true))
  }

  @Test("Default Bluesky app and chat servers are never a custom server mismatch even without chat permission")
  func defaultServersNeverMismatchWithoutChatPermission() {
    let granularWithoutChat: Set<String> = [
      "atproto",
      "include:app.bsky.authFullApp?aud=did:web:api.bsky.app%23bsky_appview"
    ]
    let legacyWithoutChat: Set<String> = ["atproto", "transition:generic"]
    let minimalScopes: Set<String> = ["atproto"]
    let customChat = "did:web:chat.example.org#bsky_chat"

    for scopes in [granularWithoutChat, legacyWithoutChat, minimalScopes] {
      #expect(
        CatbirdOAuthScopes.chatCoverage(
          forServiceDID: CatbirdOAuthScopes.defaultBlueskyChatDID,
          grantedScopes: scopes
        ) == .unsupported
      )
      #expect(
        CatbirdOAuthScopes.customServerMismatch(
          appViewDID: CatbirdOAuthScopes.defaultBlueskyAppViewDID,
          chatDID: CatbirdOAuthScopes.defaultBlueskyChatDID,
          grantedScopes: scopes
        ) == nil
      )
      #expect(
        AdvancedSettingsView.unsupportedCustomServerKind(
          appViewDID: CatbirdOAuthScopes.defaultBlueskyAppViewDID,
          chatDID: CatbirdOAuthScopes.defaultBlueskyChatDID,
          grantedScopes: scopes
        ) == nil
      )
    }

    // A non-default custom chat server is still flagged when the session lacks chat permission.
    #expect(
      CatbirdOAuthScopes.customServerMismatch(
        appViewDID: CatbirdOAuthScopes.defaultBlueskyAppViewDID,
        chatDID: customChat,
        grantedScopes: granularWithoutChat
      ) == .init(appViewUnsupported: false, chatUnsupported: true)
    )
    #expect(
      AdvancedSettingsView.unsupportedCustomServerKind(
        appViewDID: CatbirdOAuthScopes.defaultBlueskyAppViewDID,
        chatDID: customChat,
        grantedScopes: granularWithoutChat
      ) == .chat
    )
  }

  @Test("A grant for one narrow method does not authorize a whole server")
  func narrowRPCGrantIsNotServerCoverage() {
    let appView = "did:web:custom.example.org#bsky_appview"
    let narrow: Set<String> = [
      "atproto",
      "rpc?aud=did:web:custom.example.org%23bsky_appview&lxm=app.bsky.feed.getFeedSkeleton",
      "rpc:app.bsky.actor.getProfile?aud=did:web:custom.example.org%23bsky_appview"
    ]
    #expect(CatbirdOAuthScopes.appViewCoverage(forServiceDID: appView, grantedScopes: narrow) == .unsupported)
    #expect(
      CatbirdOAuthScopes.chatCoverage(
        forServiceDID: "did:web:chat.example.org#bsky_chat",
        grantedScopes: ["rpc?aud=did:web:chat.example.org%23bsky_chat&lxm=chat.bsky.actor.exportAccountData"]
      ) == .unsupported
    )
    #expect(
      !GatewayPermission.blackskyAppView.isGranted(by: [
        "rpc?aud=did:web:api.blacksky.community%23bsky_appview&lxm=app.bsky.actor.getProfile"
      ]))
  }

  @Test("Default servers written without a service fragment, or left blank, are not custom")
  func bareDefaultDIDsAreDefault() {
    let grants: Set<String> = ["atproto"]
    for (appView, chat) in [("did:web:api.bsky.app", "did:web:api.bsky.chat"), ("", " ")] {
      #expect(CatbirdOAuthScopes.isDefaultBlueskyServer(appView, kind: .appView))
      #expect(CatbirdOAuthScopes.isDefaultBlueskyServer(chat, kind: .chat))
      #expect(
        CatbirdOAuthScopes.customServerMismatch(appViewDID: appView, chatDID: chat, grantedScopes: grants) == nil
      )
    }
    #expect(!CatbirdOAuthScopes.isDefaultBlueskyServer("did:web:api.bsky.app#other", kind: .appView))
  }
}
