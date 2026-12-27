import Foundation
import Synchronization

extension CatbirdOAuthScopes {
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
    let appViewUnsupported =
      !isDefaultBlueskyServer(appViewDID, kind: .appView)
      && appViewCoverage(forServiceDID: appViewDID, grantedScopes: grantedScopes) == .unsupported
    let chatUnsupported =
      !isDefaultBlueskyServer(chatDID, kind: .chat)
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
