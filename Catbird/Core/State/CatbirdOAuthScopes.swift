import CatbirdMLSCore
import Foundation
import Petrel

/// Centralized OAuth client metadata and sign-in scope definitions for Catbird.
///
/// Live production clients (`AuthenticationManager`, `IntentClientProvider`,
/// `NotificationManager`) authenticate through Nest in `.gateway` mode, where
/// `ConfidentialGatewayStrategy` does not send `OAuthConfiguration.scope` on
/// the wire (Nest owns gateway initial scopes via `CATBIRD__OAUTH__INITIAL_SCOPES`).
///
/// For any direct/non-gateway OAuth flow against `clientID`, `defaultSignInProfile`
/// stays `.legacy` until `https://catbird.blue/oauth-client-metadata.json` on
/// netcup publishes the granular scopes below. Once metadata is live, flip
/// `defaultSignInProfile` to `.granular` (or enable immediately for testing via
/// `UserDefaults` key `catbird.oauth.useGranularSignInScopes` or env var
/// `CATBIRD_OAUTH_GRANULAR_SCOPES=1`).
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

  /// Live-safe default until `https://catbird.blue/oauth-client-metadata.json`
  /// publishes `granularSignInScopes`.
  public static let defaultSignInProfile: SignInProfile = .legacy

  /// Legacy sign-in scopes used before granular permission sets are published
  /// in client metadata and as a fallback for older PDS releases.
  public static let legacySignInScopes: [String] = [
    "atproto",
    "transition:generic",
    "transition:chat.bsky",
  ]

  /// Granular sign-in scopes replacing `transition:generic` and `transition:chat.bsky`
  /// (`docs/execution-plans/2026-12-01-granular-sign-in-scopes.md`).
  ///
  /// Notes:
  /// - Video upload RPCs (`app.bsky.video.getUploadLimits`, `app.bsky.video.uploadVideo`)
  ///   use `aud=*` because ATProto's `rpc:` scope grammar requires `*` or `did#fragment`
  ///   (`isAtprotoDidRefAbsolute` rejects bare `did:web:video.bsky.app`), and
  ///   `getServiceAuth` is invoked with bare `aud = "did:web:video.bsky.app"`.
  /// - Encrypted chat keeps `rpc:*?aud=did:web:chat.catbird.blue%23atproto_mls`
  ///   until the `blue.catbird.chat.authFull` lexicon record is published on
  ///   `pds.catbird.blue` (the `_lexicon.chat.catbird.blue` TXT record alone does
  ///   not make `include:blue.catbird.chat.authFull` resolvable).
  public static let granularSignInScopes: [String] = [
    "atproto",
    "include:app.bsky.authFullApp?aud=did:web:api.bsky.app%23bsky_appview",
    "include:chat.bsky.authFullChatClient?aud=did:web:api.bsky.chat%23bsky_chat",
    "blob:*/*",
    "rpc:com.atproto.moderation.createReport?aud=*",
    "rpc:app.bsky.video.getUploadLimits?aud=*",
    "rpc:app.bsky.video.uploadVideo?aud=*",
    "rpc:com.atproto.repo.uploadBlob?aud=*",
    "rpc:*?aud=did:web:chat.catbird.blue%23atproto_mls",
    "rpc:*?aud=did:web:circles.catbird.blue%23atproto_circles",
    "rpc:*?aud=did:web:intel.catbird.blue%23catbird_intel",
    "repo:blue.catbird.chat.declaration",
  ]

  /// Canonical ATProto Spaces personal mailbox scope (`3a`), including
  /// `collection=blue.catbird.labyrinth.inviteLinkSecret` for cross-device admin
  /// invite-link secret sync (`Spec §5.3`). Kept in exact byte-for-byte parity
  /// with `MLSAppGroupStorage.requiredSpacesScopes` and `nest`.
  public static let labyrinthMailboxScope =
    "space:blue.catbird.labyrinth.mailbox?action=create&action=delete&action=read&action=update&collection=blue.catbird.labyrinth.attachmentManifest&collection=blue.catbird.labyrinth.circleOwnerState&collection=blue.catbird.labyrinth.device&collection=blue.catbird.labyrinth.epoch&collection=blue.catbird.labyrinth.epochMember&collection=blue.catbird.labyrinth.inviteLinkSecret&collection=blue.catbird.labyrinth.otcSession&collection=blue.catbird.labyrinth.ownerBatch&collection=blue.catbird.labyrinth.readState&collection=blue.catbird.labyrinth.virtualDevice&manage=create&manage=delete"

  /// Canonical ATProto Spaces conversation archive scope.
  public static let labyrinthConversationScope =
    "space:blue.catbird.labyrinth.conversation?action=create&action=delete&action=read&action=update&authority=*&collection=blue.catbird.labyrinth.attachmentManifest&collection=blue.catbird.labyrinth.authorRedaction&collection=blue.catbird.labyrinth.batch&collection=blue.catbird.labyrinth.mek"

  /// Required Spaces & Labyrinth scopes requested progressively when encrypted chat is opted in.
  public static let requiredSpacesScopes: [String] = [
    "atproto",
    "blob:*/*",
    "repo:blue.catbird.labyrinth.mailboxKeys",
    "repo:blue.catbird.chat.device?action=create",
    "repo:blue.catbird.chat.deviceRevocation?action=create",
    labyrinthMailboxScope,
    labyrinthConversationScope,
  ]

  /// Resolves the active sign-in profile from runtime overrides or `defaultSignInProfile`.
  public static func activeSignInProfile(
    defaults: UserDefaults = .standard,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> SignInProfile {
    if let rawEnv = environment[granularScopesEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
       !rawEnv.isEmpty {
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
    let base: [String] = switch profile {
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
    grantedScopes.contains(permission.rawValue)
  }
}
