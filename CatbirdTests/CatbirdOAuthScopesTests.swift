import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Catbird OAuth Scopes Tests")
struct CatbirdOAuthScopesTests {
  @Test("Legacy sign-in profile matches pre-permissions catch-all scopes")
  func legacyProfileExactScopes() {
    #expect(
      CatbirdOAuthScopes.signInScopes(for: .legacy) == [
        "atproto",
        "transition:generic",
        "transition:chat.bsky"
      ]
    )
    #expect(
      CatbirdOAuthScopes.scopeString(for: .legacy) == "atproto transition:generic transition:chat.bsky"
    )
  }

  @Test("Granular sign-in profile replaces transition scopes and omits unpublished chat include")
  func granularProfileExactScopes() {
    let scopes = CatbirdOAuthScopes.signInScopes(for: .granular)
    #expect(
      scopes == [
        "atproto",
        "include:app.bsky.authFullApp?aud=did:web:api.bsky.app%23bsky_appview",
        "include:chat.bsky.authFullChatClient?aud=did:web:api.bsky.chat%23bsky_chat",
        "blob:*/*",
        "rpc:app.bsky.feed.getPostVersions?aud=*",
        "rpc:app.bsky.feed.sendInteractions?aud=*",
        "rpc:app.bsky.video.getUploadLimits?aud=*",
        "rpc:app.bsky.video.uploadVideo?aud=*",
        "rpc:com.atproto.repo.uploadBlob?aud=*",
        "rpc:com.atproto.moderation.createReport?aud=*",
        "rpc:tools.ozone.inbox.appealActionedSubject?aud=*",
        "rpc:tools.ozone.inbox.getAccountStatus?aud=*",
        "rpc:tools.ozone.inbox.getActionedSubject?aud=*",
        "rpc:tools.ozone.inbox.getNotificationPreferences?aud=*",
        "rpc:tools.ozone.inbox.getReport?aud=*",
        "rpc:tools.ozone.inbox.getUnreadCount?aud=*",
        "rpc:tools.ozone.inbox.listActionedSubjects?aud=*",
        "rpc:tools.ozone.inbox.listNotifications?aud=*",
        "rpc:tools.ozone.inbox.listReports?aud=*",
        "rpc:tools.ozone.inbox.putNotificationPreferences?aud=*",
        "rpc:tools.ozone.inbox.updateSeen?aud=*",
        "rpc:*?aud=did:web:chat.catbird.blue%23atproto_mls",
        "rpc:*?aud=did:web:circles.catbird.blue%23atproto_circles",
        "rpc:*?aud=did:web:intel.catbird.blue%23catbird_intel",
        "repo:blue.catbird.chat.declaration"
      ]
    )
    #expect(!scopes.contains("transition:generic"))
    #expect(!scopes.contains("transition:chat.bsky"))
    #expect(!scopes.contains(where: { $0.hasPrefix("include:blue.catbird.chat.authFull") }))
  }

  @Test("Granular RPC and include scopes never use bare-DID aud values")
  func granularScopesHaveValidAudiencesAndTokens() {
    let scopes = CatbirdOAuthScopes.signInScopes(for: .granular, includeSpaces: true)
    #expect(Set(scopes).count == scopes.count)

    for scope in scopes {
      #expect(!scope.isEmpty)
      #expect(!scope.contains(where: { $0.isWhitespace }))

      guard let queryIndex = scope.firstIndex(of: "?") else { continue }
      let query = String(scope[scope.index(after: queryIndex)...])
      for pair in query.split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1)
        guard kv.count == 2, kv[0] == "aud" else { continue }
        let aud = String(kv[1])
        if aud != "*" {
          #expect(
            aud.contains("%23") || aud.contains("#"),
            "ATProto OAuth aud parameter must be '*' or did#fragment, got: \(scope)"
          )
        }
      }
    }
  }

  @Test("Combining sign-in scopes with Spaces scopes deduplicates shared tokens")
  func includeSpacesDeduplicatesSharedTokens() {
    let granularWithSpaces = CatbirdOAuthScopes.signInScopes(for: .granular, includeSpaces: true)
    #expect(granularWithSpaces.filter { $0 == "atproto" }.count == 1)
    #expect(granularWithSpaces.filter { $0 == "blob:*/*" }.count == 1)
    #expect(Set(granularWithSpaces).count == granularWithSpaces.count)
    #expect(Set(granularWithSpaces).isSuperset(of: Set(MLSAppGroupStorage.requiredSpacesScopes)))

    let legacyWithSpaces = CatbirdOAuthScopes.signInScopes(for: .legacy, includeSpaces: true)
    #expect(legacyWithSpaces.filter { $0 == "atproto" }.count == 1)
    #expect(Set(legacyWithSpaces).count == legacyWithSpaces.count)
    #expect(Set(legacyWithSpaces).isSuperset(of: Set(MLSAppGroupStorage.requiredSpacesScopes)))
  }

  @Test("Spaces mailbox scope includes blue.catbird.partridge.inviteLinkSecret with exact CatbirdMLSCore parity (3a)")
  func inviteLinkSecretScopeParity() {
    #expect(CatbirdOAuthScopes.partridgeMailboxScope.contains("collection=blue.catbird.partridge.inviteLinkSecret"))
    #expect(CatbirdOAuthScopes.requiredSpacesScopes.contains("repo:blue.catbird.partridge.mailboxKeys"))
    #expect(CatbirdOAuthScopes.requiredSpacesScopes == MLSAppGroupStorage.requiredSpacesScopes)
    let combined = CatbirdOAuthScopes.signInScopes(for: .granular, includeSpaces: true)
    #expect(combined.contains(CatbirdOAuthScopes.partridgeMailboxScope))
  }

  @Test("Default sign-in profile is granular; legacy stays a runtime opt-out")
  func activeProfileDefaultsAndOverrides() throws {
    let suiteName = "test-catbird-oauth-scopes-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    #expect(CatbirdOAuthScopes.defaultSignInProfile == .granular)
    #expect(CatbirdOAuthScopes.activeSignInProfile(defaults: defaults, environment: [:]) == .granular)

    defaults.set(false, forKey: CatbirdOAuthScopes.granularScopesOverrideDefaultsKey)
    #expect(CatbirdOAuthScopes.activeSignInProfile(defaults: defaults, environment: [:]) == .legacy)

    defaults.set(true, forKey: CatbirdOAuthScopes.granularScopesOverrideDefaultsKey)
    #expect(CatbirdOAuthScopes.activeSignInProfile(defaults: defaults, environment: [:]) == .granular)

    // Environment variable overrides UserDefaults in either direction.
    #expect(
      CatbirdOAuthScopes.activeSignInProfile(
        defaults: defaults,
        environment: [CatbirdOAuthScopes.granularScopesEnvironmentKey: "0"]
      ) == .legacy
    )
    defaults.set(false, forKey: CatbirdOAuthScopes.granularScopesOverrideDefaultsKey)
    #expect(
      CatbirdOAuthScopes.activeSignInProfile(
        defaults: defaults,
        environment: [CatbirdOAuthScopes.granularScopesEnvironmentKey: "1"]
      ) == .granular
    )
  }

  @Test("makeConfiguration populates clientId, redirectUri, and deduplicated scope")
  func makeConfigurationBuildsCanonicalConfig() {
    let config = CatbirdOAuthScopes.makeConfiguration(profile: .granular, includeSpaces: true)
    #expect(config.clientId == CatbirdOAuthScopes.clientID)
    #expect(config.redirectUri == CatbirdOAuthScopes.redirectURI)
    #expect(
      config.scope == CatbirdOAuthScopes.scopeString(for: .granular, includeSpaces: true)
    )
  }

  @Test("Progressive permission checks succeed against verbatim and expanded granular grants")
  @MainActor
  func gatewayPermissionChecksWorkWithGranularAndExpandedGrants() async throws {
    let suiteName = "test-auth-granular-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let authManager = AuthenticationManager(userDefaults: defaults)
    let client = try await ATProtoClient(
      baseURL: URL(string: "https://bsky.social")!,
      oauthConfig: CatbirdOAuthScopes.makeConfiguration(profile: .granular),
      namespace: "blue.catbird.test.granular",
      authMode: .legacy,
      userAgent: "CatbirdTest/1.0"
    )
    authManager.setAuthenticatedForTesting(did: "did:plc:granular1234", client: client)

    // Case 1: server preserves verbatim include: scopes plus upgrade scope.
    let verbatimGranularGrant = Set(CatbirdOAuthScopes.granularSignInScopes)
      .union([GatewayPermission.webTiles.rawValue, GatewayPermission.accountEmailManage.rawValue])
    #expect(CatbirdOAuthScopes.hasGrantedPermission(.webTiles, in: verbatimGranularGrant))
    #expect(CatbirdOAuthScopes.hasGrantedPermission(.accountEmailManage, in: verbatimGranularGrant))
    #expect(!CatbirdOAuthScopes.hasGrantedPermission(.identityHandle, in: verbatimGranularGrant))

    authManager.fetchGrantedScopesHook = { _ in verbatimGranularGrant }
    var presented = 0
    try await authManager.ensureGatewayPermission(.webTiles) { _ in
      presented += 1
      return GatewayPermission.permissionCallbackURL
    }
    #expect(presented == 0)

    // Case 2: server expands include: into concrete rpc/repo scopes and returns upgraded scope verbatim.
    let expandedBaseGrant: Set<String> = [
      "atproto",
      "rpc?aud=did:web:api.bsky.app%23bsky_appview&lxm=app.bsky.actor.getProfile&lxm=app.bsky.feed.getTimeline",
      "repo?collection=app.bsky.feed.post&collection=app.bsky.graph.follow",
      "blob:*/*"
    ]
    authManager.fetchGrantedScopesHook = { _ in expandedBaseGrant }
    authManager.startGatewayScopeUpgradeHook = { requested, _, _ in
      #expect(requested == [GatewayPermission.webTiles.rawValue])
      return URL(string: "https://nest.catbird.blue/auth/upgrade?session=webtiles")!
    }
    authManager.completeGatewayScopeUpgradeHook = { _, _ in
      expandedBaseGrant.union([GatewayPermission.webTiles.rawValue])
    }

    try await authManager.ensureGatewayPermission(.webTiles) { _ in
      presented += 1
      return GatewayPermission.permissionCallbackURL
    }
    #expect(presented == 1)
  }

  // Nest adds these scopes itself, and only for servers with Spaces. A direct sign-in has no
  // way to check the server first, so its request must not carry them.
  @Test("Direct sign-in configurations leave the Spaces scopes to Nest")
  @MainActor
  func freshSignInOAuthConfigOmitsSpacesScopes() throws {
    let suiteName = "test-auth-fresh-scopes-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let authManager = AuthenticationManager(userDefaults: defaults)
    let configs = [
      CatbirdOAuthScopes.makeConfiguration(),
      CatbirdOAuthScopes.makeConfiguration(profile: .legacy),
      CatbirdOAuthScopes.makeConfiguration(profile: .granular),
      authManager.oauthConfig
    ]
    let spacesOnlyScopes = Set(MLSAppGroupStorage.requiredSpacesScopes)
      .subtracting(["atproto", "blob:*/*"])
      .union([
        GatewayPermission.circleSpaces.rawValue,
        GatewayPermission.circleEncryptedSpaces.rawValue
      ])

    for config in configs {
      let tokens = Set(config.scope.split(separator: " ").map(String.init))
      #expect(tokens.isDisjoint(with: spacesOnlyScopes))
      #expect(!tokens.contains(where: { $0.hasPrefix("space:") }))
    }
  }

  @Test("AppView presets map to upgrade permissions; Bluesky and custom AppViews do not")
  func appViewPresetPermissions() {
    #expect(GatewayPermission.appViewPermission(forServiceDID: "did:web:api.bsky.app#bsky_appview") == nil)
    #expect(
      GatewayPermission.appViewPermission(forServiceDID: "did:web:api.blacksky.community#bsky_appview")
        == .blackskyAppView
    )
    #expect(
      GatewayPermission.appViewPermission(forServiceDID: "did:web:api.eurosky.network#bsky_appview")
        == .euroskyAppView
    )
    #expect(GatewayPermission.appViewPermission(forServiceDID: "did:web:example.com#bsky_appview") == nil)
  }

  @Test("AppView permission is covered verbatim, by transition:generic, or by an expanded set")
  func appViewPermissionCoverage() {
    let permission = GatewayPermission.blackskyAppView
    #expect(permission.isGranted(by: [permission.rawValue]))
    #expect(permission.isGranted(by: ["atproto", "transition:generic"]))
    #expect(
      permission.isGranted(by: [
        "atproto",
        "rpc?aud=did:web:api.blacksky.community%23bsky_appview&lxm=app.bsky.feed.getTimeline"
      ])
    )
    #expect(
      !permission.isGranted(by: [
        "atproto",
        "include:app.bsky.authFullApp?aud=did:web:api.bsky.app%23bsky_appview",
        "rpc?aud=did:web:api.bsky.app%23bsky_appview&lxm=app.bsky.feed.getTimeline"
      ])
    )
    #expect(!GatewayPermission.webTiles.isGranted(by: ["transition:generic"]))
  }

  @Test("The chat service token audience is the one the sign-in permission names")
  func chatServiceAuthAudienceMatchesGranularScope() {
    let audience = MLSEnvironment.production.chatServiceAuthAudience
    #expect(audience == "did:web:chat.catbird.blue#atproto_mls")
    let encoded = audience.replacingOccurrences(of: "#", with: "%23")
    #expect(CatbirdOAuthScopes.granularSignInScopes.contains("rpc:*?aud=\(encoded)"))
    #expect(
      MLSEnvironment.chatAudience(for: "did:web:ds.example.com#atproto_mls")
        == "did:web:ds.example.com#atproto_mls")
  }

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

  @Test("Chat coverage handles granular include, expanded rpc, legacy transition:chat.bsky, and unsupported custom DIDs")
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

    // Legacy profile continues to allow custom AppView and chat DIDs.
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
    #expect(!GatewayPermission.blackskyAppView.isGranted(by: [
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

