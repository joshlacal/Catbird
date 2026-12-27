import Foundation
import Petrel

/// Progressive OAuth gateway permissions requested just-in-time on user action.
public enum GatewayPermission: String, CaseIterable, Sendable, Hashable, Equatable {
  /// Scope for updating account handle (`com.atproto.identity.updateHandle`).
  case identityHandle = "identity:handle"

  /// Scope for managing account email and email 2FA settings (`com.atproto.server.updateEmail`, etc.).
  case accountEmailManage = "account:email?action=manage"

  /// Scope for managing account status such as deactivation (`com.atproto.server.deactivateAccount`).
  case accountStatusManage = "account:status?action=manage"

  /// Scope for Circle Spaces on the user's own PDS: read_self plus record
  /// create/update/delete in any `blue.catbird.circle` space, and space
  /// create/update/delete management. Raw value is the jacquard-normalized
  /// form (params sorted, `authority=self`/`skey=*` defaults omitted) so it
  /// string-matches the gateway's normalized granted scopes.
  case circleSpaces = "space:blue.catbird.circle?action=create&action=delete&action=read_self&action=update&authority=*&collection=*&manage=create&manage=delete&manage=update"

  /// Same grant as `circleSpaces`, for end-to-end encrypted Circles
  /// (`blue.catbird.circle.encrypted`); scopes are granted per space type.
  case circleEncryptedSpaces = "space:blue.catbird.circle.encrypted?action=create&action=delete&action=read_self&action=update&authority=*&collection=*&manage=create&manage=delete&manage=update"

  /// Only requested after a user confirms publication to their public collection.
  case createBluemoji = "repo:blue.moji.collection.item?action=create"

  /// Scope for publishing Web Tiles (`ing.dasl.masl` records) via progressive upgrade.
  case webTiles = "repo:ing.dasl.masl?action=create"

  /// Bluesky app permissions for the Blacksky AppView preset. Sign-in grants the
  /// Bluesky AppView only, because a permission set names one service audience.
  case blackskyAppView = "include:app.bsky.authFullApp?aud=did:web:api.blacksky.community%23bsky_appview"

  /// Bluesky app permissions for the Eurosky AppView preset.
  case euroskyAppView = "include:app.bsky.authFullApp?aud=did:web:api.eurosky.network%23bsky_appview"

  /// The raw OAuth scope string requested from the authorization server.
  public var scopeString: String {
    rawValue
  }

  /// The permission an AppView service DID needs on a granular session, or nil when sign-in
  /// already covers it (the Bluesky AppView) or no upgrade can grant it (a custom DID).
  public static func appViewPermission(forServiceDID did: String) -> GatewayPermission? {
    switch did {
    case "did:web:api.blacksky.community#bsky_appview": .blackskyAppView
    case "did:web:api.eurosky.network#bsky_appview": .euroskyAppView
    default: nil
    }
  }

  /// Whether `grantedScopes` covers this permission beyond an exact match. A
  /// pre-permissions `transition:generic` session already reaches every AppView, and a
  /// server may return a permission set expanded into concrete `rpc:` scopes for its
  /// audience instead of the `include:` string that was requested.
  public func isGranted(by grantedScopes: Set<String>) -> Bool {
    if grantedScopes.contains(rawValue) { return true }
    if self == .createBluemoji && grantedScopes.contains("transition:generic") { return true }
    guard let audience = appViewAudience else { return false }
    if grantedScopes.contains("transition:generic") { return true }
    let encodedAudience = "aud=" + audience.replacingOccurrences(of: "#", with: "%23")
    return grantedScopes.contains { scope in
      scope.hasPrefix("rpc")
        && scope.split(separator: "&").contains { $0.hasSuffix(encodedAudience) || $0.hasSuffix("aud=" + audience) }
        && scope.contains("lxm=app.bsky.")
    }
  }

  /// The AppView service DID an `include:app.bsky.authFullApp` permission is for.
  private var appViewAudience: String? {
    switch self {
    case .blackskyAppView: "did:web:api.blacksky.community#bsky_appview"
    case .euroskyAppView: "did:web:api.eurosky.network#bsky_appview"
    default: nil
    }
  }

  /// The fixed callback URL redirected by the Nest gateway on completion of scope upgrade.
  public static let permissionCallbackURL = URL(string: "https://catbird.blue/oauth/permission-callback")!
}

/// Errors that may occur during progressive gateway permission requests.
public enum GatewayPermissionError: LocalizedError, Equatable, Sendable {
  /// The user is not currently authenticated.
  case unauthenticated

  /// The ATProto client is unavailable.
  case clientUnavailable

  /// The active account, client, or AppState changed during the upgrade flow (e.g., account switch or logout).
  case stateChanged

  /// The requested permission was denied by the server or authorization server.
  case permissionDenied

  /// The specific permission scope was missing in the returned grant.
  case missingGrantedScope(GatewayPermission)

  /// The permission flow was cancelled by the user.
  case cancelled

  /// Another permission upgrade flow is currently in progress.
  case alreadyInProgress

  /// The upgrade failed with an underlying message or reason.
  case upgradeFailed(String)

  /// The returned callback URL was invalid.
  case invalidCallbackURL

  /// Plain-language text shown to users. The underlying detail (scope names, server
  /// messages) is logged where the error is thrown.
  public var errorDescription: String? {
    switch self {
    case .unauthenticated:
      return String(localized: "Sign in again to continue.", comment: "Permission upgrade error when signed out.")
    case .clientUnavailable:
      return String(localized: "Something went wrong. Please try again.", comment: "Permission upgrade error when client is unavailable.")
    case .stateChanged:
      return String(localized: "Your account changed while this was in progress. Please try again.", comment: "Permission upgrade error when active account changed.")
    case .permissionDenied, .missingGrantedScope:
      return String(localized: "Catbird needs your permission to make this change. Try again and tap Allow when asked.", comment: "Permission upgrade error when OAuth scope grant was denied.")
    case .cancelled:
      return String(localized: "The permission request was cancelled.", comment: "Permission upgrade error when user cancelled.")
    case .alreadyInProgress:
      return String(localized: "Finish the open permission request first.", comment: "Permission upgrade error when another flow is already open.")
    case .upgradeFailed:
      return String(localized: "Couldn’t get permission from your server. Please try again.", comment: "Permission upgrade error when server grant failed.")
    case .invalidCallbackURL:
      return String(localized: "The permission request didn’t finish. Please try again.", comment: "Permission upgrade error when OAuth callback URL is invalid.")
    }
  }
}

/// An encrypted Circle keeps its keys in the encrypted-chat mailbox. Ask for both
/// capabilities together so approving the Circle never replaces chat access.
enum EncryptedSpacePermissions {
  static let chat = Set(CatbirdOAuthScopes.requiredSpacesScopes).subtracting(["atproto"])
  static let encryptedCircle = chat.union([GatewayPermission.circleEncryptedSpaces.rawValue])

  /// A rejected session cannot rely on offline grants. Rate limits and network
  /// failures tell us nothing about the credential and leave its last answer intact.
  static func sessionRejected(_ error: Error) -> Bool {
    switch GatewaySignInFailure(error) {
    case .httpStatus(401), .sessionUnusable: return true
    default: return false
    }
  }

  static func missing(_ required: Set<String>, in granted: Set<String>, for did: String) -> Set<String> {
    required.filter { !GatewayScopeGrantMatching.grants(granted, cover: $0, accountDID: did) }
  }

  /// Include only the direct successors of grants held by this account.
  static func replacements(in granted: Set<String>, for did: String) -> Set<String> {
    Set(
      CatbirdGatewayConfiguration.retiredChatGrants.compactMap { old, successor in
        GatewayScopeGrantMatching.grants(granted, cover: old, accountDID: did) ? successor : nil
      })
  }

  /// The gateway retires the old mailbox and conversation scopes together. Request all
  /// their replacements in the same chat consent, even if only one was reported missing.
  static func chatUpgrade(_ requested: Set<String>, granted: Set<String>, for did: String) -> Set<String> {
    replacements(in: granted, for: did).isEmpty ? requested : requested.union(chat)
  }
}
