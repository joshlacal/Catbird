import CatbirdMLSCore
import Foundation
import Petrel
import Synchronization

/// Centralized OAuth client metadata and sign-in scope definitions for Catbird.
///
/// Live production clients (`AuthenticationManager`, `IntentClientProvider`,
/// `NotificationManager`) authenticate through Nest in `.gateway` mode, where
/// `ConfidentialGatewayStrategy` does not send `OAuthConfiguration.scope` on
/// the wire. Nest chooses the scopes, and a new sign-in asks for everything the app can use:
/// the granular list below, the encrypted chat and Circles scopes on servers with Spaces, and
/// the optional permissions in `GatewayPermission`. When a server refuses that request, Nest
/// asks again for less. An existing session keeps its grant and adds to it through
/// `AuthenticationManager.ensureGatewayPermission`.
///
/// For any direct/non-gateway OAuth flow against `clientID`, `defaultSignInProfile`
/// is `.granular`, matching Nest's default. `https://catbird.blue/oauth-client-metadata.json`
/// must list every scope below (exact strings). Opt back into the legacy catch-all with
/// `UserDefaults` key `catbird.oauth.useGranularSignInScopes = false` or env var
/// `CATBIRD_OAUTH_GRANULAR_SCOPES=0`.
public enum CatbirdOAuthScopes: Sendable {
  /// Selects which base sign-in scope list `makeConfiguration` produces.
  public enum SignInProfile: String, Sendable, Equatable, CaseIterable {
    /// Pre-permissions catch-all (`atproto transition:generic transition:chat.bsky`).
    case legacy
    /// Granular permission-set sign-in replacing `transition:generic`.
    case granular
  }

  public static let clientID = "https://catbird.blue/oauth-client-metadata.json"
  public static let redirectURI = "https://catbird.blue/oauth/callback"

  /// `UserDefaults` boolean key to opt into granular scopes at runtime.
  public static let granularScopesOverrideDefaultsKey = "catbird.oauth.useGranularSignInScopes"

  /// Process environment variable (`1` / `true`) to opt into granular scopes at runtime.
  public static let granularScopesEnvironmentKey = "CATBIRD_OAUTH_GRANULAR_SCOPES"

  /// Granular permissions by default (2026-12-18); `.legacy` stays available as a
  /// runtime opt-out and as Nest's fallback for servers without permission sets.
  public static let defaultSignInProfile: SignInProfile = .granular

  /// Legacy sign-in scopes used before granular permission sets are published
  /// in client metadata and as a fallback for older PDS releases.
  public static let legacySignInScopes: [String] = [
    "atproto",
    "transition:generic",
    "transition:chat.bsky"
  ]

  /// Granular sign-in scopes replacing `transition:generic` and `transition:chat.bsky`
  /// (`docs/execution-plans/2026-12-01-granular-sign-in-scopes.md`). Kept identical to
  /// Nest's `GRANULAR_INITIAL_SCOPES` (`nest/catbird/src/config/mod.rs`).
  ///
  /// Notes:
  /// - Permission sets (`include:`) need a concrete `did#service` audience, so Bluesky's
  ///   sets cover the Bluesky AppView and chat service only. Calls that go anywhere else
  ///   get an `rpc:` scope with `aud=*`: feed-generator interactions (`#bsky_fg`), post
  ///   edit history (not in `app.bsky.authFullApp`), video upload service tokens (bare
  ///   `did:web:video.bsky.app`), reports and the Moderation Inbox (any labeler).
  /// - Nest adds the other AppView presets to a new sign-in. Sessions without them are
  ///   upgraded through `GatewayPermission` when the user picks one.
  /// - Encrypted chat keeps `rpc:*?aud=did:web:chat.catbird.blue%23atproto_mls`
  ///   until the `blue.catbird.chat.authFull` lexicon record is published on
  ///   `pds.catbird.blue`.
  public static let granularSignInScopes: [String] = [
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

  /// Canonical ATProto Spaces personal mailbox scope (`3a`), including
  /// `collection=blue.catbird.partridge.inviteLinkSecret` for cross-device admin
  /// invite-link secret sync (`Spec §5.3`). Kept in exact byte-for-byte parity
  /// with `MLSAppGroupStorage.requiredSpacesScopes` and `nest`.
  public static let partridgeMailboxScope =
    "space:blue.catbird.partridge.mailbox?action=create&action=delete&action=read&action=update&collection=blue.catbird.partridge.attachmentManifest&collection=blue.catbird.partridge.circleOwnerState&collection=blue.catbird.partridge.device&collection=blue.catbird.partridge.epoch&collection=blue.catbird.partridge.epochMember&collection=blue.catbird.partridge.inviteLinkSecret&collection=blue.catbird.partridge.otcSession&collection=blue.catbird.partridge.ownerBatch&collection=blue.catbird.partridge.readState&collection=blue.catbird.partridge.virtualDevice&manage=create&manage=delete"

  /// Legacy source-level alias for `partridgeMailboxScope`.
  public static let labyrinthMailboxScope = partridgeMailboxScope

  /// Canonical ATProto Spaces conversation archive scope.
  public static let partridgeConversationScope =
    "space:blue.catbird.partridge.conversation?action=create&action=delete&action=read&action=update&authority=*&collection=blue.catbird.partridge.attachmentManifest&collection=blue.catbird.partridge.authorRedaction&collection=blue.catbird.partridge.batch&collection=blue.catbird.partridge.mek"

  /// Legacy source-level alias for `partridgeConversationScope`.
  public static let labyrinthConversationScope = partridgeConversationScope

  /// Scopes encrypted chat needs. Nest asks for them at sign-in on servers with Spaces.
  /// Sessions without them are asked when the user continues into encrypted chat.
  public static let requiredSpacesScopes: [String] = [
    "atproto",
    "blob:*/*",
    "repo:blue.catbird.partridge.mailboxKeys",
    "repo:blue.catbird.chat.device?action=create",
    "repo:blue.catbird.chat.deviceRevocation?action=create",
    partridgeMailboxScope,
    partridgeConversationScope
  ]

  /// Resolves the active sign-in profile from runtime overrides or `defaultSignInProfile`.
  public static func activeSignInProfile(
    defaults: UserDefaults = .standard,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> SignInProfile {
    if let rawEnv = environment[granularScopesEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased(),
      !rawEnv.isEmpty
    {
      if rawEnv == "1" || rawEnv == "true" || rawEnv == "yes" {
        return .granular
      }
      if rawEnv == "0" || rawEnv == "false" || rawEnv == "no" {
        return .legacy
      }
    }
    if defaults.object(forKey: granularScopesOverrideDefaultsKey) != nil {
      return defaults.bool(forKey: granularScopesOverrideDefaultsKey) ? .granular : .legacy
    }
    return defaultSignInProfile
  }

  /// Returns an ordered, deduplicated scope list for `profile`, optionally
  /// appending `MLSAppGroupStorage.requiredSpacesScopes` without duplicating
  /// shared tokens such as `atproto` or `blob:*/*`.
  public static func signInScopes(
    for profile: SignInProfile = activeSignInProfile(),
    includeSpaces: Bool = false
  ) -> [String] {
    let base: [String] =
      switch profile {
      case .legacy:
        legacySignInScopes
      case .granular:
        granularSignInScopes
      }
    guard includeSpaces else {
      return base
    }
    var seen = Set(base)
    var combined = base
    for scope in requiredSpacesScopes where seen.insert(scope).inserted {
      combined.append(scope)
    }
    return combined
  }

  /// Space-delimited OAuth `scope` parameter for `profile`.
  public static func scopeString(
    for profile: SignInProfile = activeSignInProfile(),
    includeSpaces: Bool = false
  ) -> String {
    signInScopes(for: profile, includeSpaces: includeSpaces).joined(separator: " ")
  }

  /// Builds Catbird's canonical `OAuthConfiguration`.
  public static func makeConfiguration(
    profile: SignInProfile = activeSignInProfile(),
    includeSpaces: Bool = false
  ) -> OAuthConfiguration {
    OAuthConfiguration(
      clientId: clientID,
      redirectUri: redirectURI,
      scope: scopeString(for: profile, includeSpaces: includeSpaces)
    )
  }

  /// Exact-string check used for progressive gateway permissions (upgrade
  /// scopes are requested and returned verbatim outside `include:` sets).
  public static func hasGrantedPermission(
    _ permission: GatewayPermission,
    in grantedScopes: Set<String>
  ) -> Bool {
    grantedScopes.contains(permission.rawValue) || permission.isGranted(by: grantedScopes)
  }

  // MARK: - Server Audience Coverage

  /// Canonical Bluesky AppView service DID.
  public static let defaultBlueskyAppViewDID = "did:web:api.bsky.app#bsky_appview"

  /// Canonical Bluesky chat service DID.
  public static let defaultBlueskyChatDID = "did:web:api.bsky.chat#bsky_chat"

  /// Identifies whether a service DID targets an AppView or chat server.
  public enum ServerAudienceKind: Sendable, Equatable {
    case appView
    case chat
  }

  /// Whether a session's granted scopes cover a target AppView or chat server DID.
  public enum ServerAudienceCoverage: Sendable, Equatable {
    /// Already authorized by the session's current granted scopes.
    case granted
    /// Not yet granted, but covered by a supported progressive upgrade preset.
    case upgradeable(GatewayPermission)
    /// Not covered by current grants and no progressive upgrade path exists.
    case unsupported
  }

  /// Describes which configured custom server DIDs are unauthorized by the active session.
  public struct CustomServerAuthorizationMismatch: Sendable, Equatable {
    public let appViewUnsupported: Bool
    public let chatUnsupported: Bool

    public init(appViewUnsupported: Bool, chatUnsupported: Bool) {
      self.appViewUnsupported = appViewUnsupported
      self.chatUnsupported = chatUnsupported
    }

    public var hasMismatch: Bool {
      appViewUnsupported || chatUnsupported
    }
  }

  /// Evaluates whether `did` is authorized for AppView requests by `grantedScopes`,
  /// or can be authorized via a supported progressive preset upgrade.
  public static func appViewCoverage(
    forServiceDID did: String,
    grantedScopes: Set<String>
  ) -> ServerAudienceCoverage {
    let audience = did.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !audience.isEmpty else { return .unsupported }

    if grantedScopes.contains("transition:generic") {
      return .granted
    }

    if hasExplicitScopeGrant(
      forAudience: audience,
      includePrefix: "include:app.bsky.authFullApp?",
      requiredMethod: "app.bsky.feed.getTimeline",
      in: grantedScopes
    ) {
      return .granted
    }

    if let permission = GatewayPermission.appViewPermission(forServiceDID: audience) {
      return permission.isGranted(by: grantedScopes) ? .granted : .upgradeable(permission)
    }

    return .unsupported
  }

  /// Evaluates whether `did` is authorized for Bluesky chat requests by `grantedScopes`.
  public static func chatCoverage(
    forServiceDID did: String,
    grantedScopes: Set<String>
  ) -> ServerAudienceCoverage {
    let audience = did.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !audience.isEmpty else { return .unsupported }

    if grantedScopes.contains("transition:chat.bsky") {
      return .granted
    }

    if hasExplicitScopeGrant(
      forAudience: audience,
      includePrefix: "include:chat.bsky.authFullChatClient?",
      requiredMethod: "chat.bsky.convo.listConvos",
      in: grantedScopes
    ) {
      return .granted
    }

    return .unsupported
  }

  /// Evaluates coverage for either an AppView or chat server DID against `grantedScopes`.
  public static func serverCoverage(
    forServiceDID did: String,
    kind: ServerAudienceKind,
    grantedScopes: Set<String>
  ) -> ServerAudienceCoverage {
    switch kind {
    case .appView:
      appViewCoverage(forServiceDID: did, grantedScopes: grantedScopes)
    case .chat:
      chatCoverage(forServiceDID: did, grantedScopes: grantedScopes)
    }
  }

  /// Evaluates whether a server DID chosen during sign-in is supported under `profile`.
  /// Under `.legacy`, any custom DID is covered by `transition:generic` / `transition:chat.bsky`.
  /// Under `.granular`, AppView presets (Bluesky, Blacksky, Eurosky) and Bluesky's chat server are supported.
  public static func isServiceDIDSupportedForSignIn(
    _ did: String,
    kind: ServerAudienceKind,
    profile: SignInProfile = activeSignInProfile()
  ) -> Bool {
    let audience = did.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !audience.isEmpty else { return true }
    if profile == .legacy {
      return true
    }
    switch kind {
    case .appView:
      return isDefaultBlueskyServer(audience, kind: .appView)
        || GatewayPermission.appViewPermission(forServiceDID: audience) != nil
    case .chat:
      return isDefaultBlueskyServer(audience, kind: .chat)
    }
  }

  /// Returns `true` when `did` names Bluesky's default server for `kind`: the full service
  /// DID, the same DID without its `#service` fragment, or nothing (which means default).
  public static func isDefaultBlueskyServer(
    _ did: String,
    kind: ServerAudienceKind
  ) -> Bool {
    let audience = did.trimmingCharacters(in: .whitespacesAndNewlines)
    let canonical = kind == .appView ? defaultBlueskyAppViewDID : defaultBlueskyChatDID
    return audience.isEmpty || audience == canonical
      || audience == String(canonical.prefix { $0 != "#" })
  }

  /// Returns a mismatch descriptor when `grantedScopes` is known (non-empty) and fails
  /// to cover a configured custom AppView or chat DID (excluding default Bluesky servers
  /// and upgradeable presets).
  public static func customServerMismatch(
    appViewDID: String,
    chatDID: String,
    grantedScopes: Set<String>
  ) -> CustomServerAuthorizationMismatch? {
    guard !grantedScopes.isEmpty else { return nil }
    let appViewUnsupported = !isDefaultBlueskyServer(appViewDID, kind: .appView)
      && appViewCoverage(forServiceDID: appViewDID, grantedScopes: grantedScopes) == .unsupported
    let chatUnsupported = !isDefaultBlueskyServer(chatDID, kind: .chat)
      && chatCoverage(forServiceDID: chatDID, grantedScopes: grantedScopes) == .unsupported
    guard appViewUnsupported || chatUnsupported else { return nil }
    return CustomServerAuthorizationMismatch(
      appViewUnsupported: appViewUnsupported,
      chatUnsupported: chatUnsupported
    )
  }

  /// Matches exact `include:` grants, wildcard `rpc:*` grants, or expanded `rpc` grants
  /// targeting `audience` (either percent-encoded `#` as `%23` or raw `#`). An expanded
  /// grant counts only if it names `requiredMethod`, which the server's whole permission
  /// set includes: a grant for one narrow method does not authorize the server.
  static func hasExplicitScopeGrant(
    forAudience audience: String,
    includePrefix: String,
    requiredMethod: String,
    in grantedScopes: Set<String>
  ) -> Bool {
    let encodedAudience = "aud=" + audience.replacingOccurrences(of: "#", with: "%23")
    let rawAudience = "aud=" + audience

    return grantedScopes.contains { scope in
      guard let queryStart = scope.firstIndex(of: "?") else { return false }
      let queryParams = scope[scope.index(after: queryStart)...].split(separator: "&")
      let matchesAudience = queryParams.contains { param in
        param == encodedAudience || param == rawAudience
      }
      guard matchesAudience else { return false }

      if scope.hasPrefix(includePrefix) {
        return true
      }
      if scope.hasPrefix("rpc:*?") {
        return true
      }
      if scope.hasPrefix("rpc") {
        return scope.hasPrefix("rpc:\(requiredMethod)?")
          || queryParams.contains { $0 == "lxm=\(requiredMethod)" || $0 == "lxm=*" }
      }
      return false
    }
  }

  // MARK: - Active Account Server Authorization Context

  private struct ActiveServerAuthorizationSnapshot: Sendable {
    var accountDID: String
    var appViewDID: String
    var chatDID: String
    var grantedScopes: Set<String>
  }

  private static let activeServerAuthBox = Mutex<ActiveServerAuthorizationSnapshot?>(nil)

  /// Updates the thread-safe snapshot of the active account's configured service DIDs and granted scopes.
  public static func updateActiveServerAuthorizationContext(
    accountDID: String,
    appViewDID: String? = nil,
    chatDID: String? = nil,
    grantedScopes: Set<String>? = nil
  ) {
    activeServerAuthBox.withLock { snapshot in
      if var existing = snapshot, existing.accountDID == accountDID {
        if let appViewDID { existing.appViewDID = appViewDID }
        if let chatDID { existing.chatDID = chatDID }
        if let grantedScopes { existing.grantedScopes = grantedScopes }
        snapshot = existing
      } else {
        snapshot = ActiveServerAuthorizationSnapshot(
          accountDID: accountDID,
          appViewDID: appViewDID ?? defaultBlueskyAppViewDID,
          chatDID: chatDID ?? defaultBlueskyChatDID,
          grantedScopes: grantedScopes ?? []
        )
      }
    }
  }

  /// Clears the active server authorization snapshot (for example on sign-out or account teardown).
  public static func clearActiveServerAuthorizationContext(for accountDID: String? = nil) {
    activeServerAuthBox.withLock { snapshot in
      if let accountDID {
        if snapshot?.accountDID == accountDID {
          snapshot = nil
        }
      } else {
        snapshot = nil
      }
    }
  }

  /// Returns the active account's `(accountDID, chatDID)` pair from the server authorization snapshot, if set.
  public static func activeChatServerIdentity() -> (accountDID: String, chatDID: String)? {
    activeServerAuthBox.withLock { snapshot in
      guard let snapshot else { return nil }
      return (snapshot.accountDID, snapshot.chatDID)
    }
  }

  /// Returns any uncovered custom server mismatch for the active account, or `nil` when all
  /// configured servers are authorized or granted scopes have not been established.
  public static func activeServerAuthorizationMismatch() -> CustomServerAuthorizationMismatch? {
    let snapshot = activeServerAuthBox.withLock { $0 }
    guard let snapshot else { return nil }
    return customServerMismatch(
      appViewDID: snapshot.appViewDID,
      chatDID: snapshot.chatDID,
      grantedScopes: snapshot.grantedScopes
    )
  }
}
