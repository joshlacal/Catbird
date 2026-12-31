import AuthenticationServices
import Foundation
import Petrel
import SwiftUI

/// The account permissions Workspaces and `#channels` need on top of encrypted chat.
///
/// The strings match the client metadata at `CatbirdOAuthScopes.clientID` and Nest's upgrade
/// allowlist byte for byte. They stay out of `CatbirdOAuthScopes.requiredSpacesScopes`, so an
/// account that never opens a workspace keeps encrypted chat without being asked for more.
enum WorkspacePermissions {
  /// Permission set for taking part in Atmosphere Groups as the member, not as the group.
  static let participateScope = "include:org.atgrp.authParticipate"

  /// Reads a group's workspace configuration.
  static let workspaceReadScope = "space:blue.catbird.chat.workspace?action=read&authority=*&skey=self"

  /// Reads a group's channel list.
  static let channelsReadScope = "space:blue.catbird.chat.channels?action=read&authority=*"

  /// The encrypted chat mailbox with the `channelKeyring` collection added.
  static let channelMailboxScope = CatbirdOAuthScopes.partridgeMailboxScope.replacingOccurrences(
    of: "&collection=blue.catbird.partridge.circleOwnerState",
    with: "&collection=blue.catbird.partridge.channelKeyring&collection=blue.catbird.partridge.circleOwnerState"
  )

  /// The conversation archive with the `eraLink` collection added.
  static let channelConversationScope = CatbirdOAuthScopes.partridgeConversationScope.replacingOccurrences(
    of: "&collection=blue.catbird.partridge.mek",
    with: "&collection=blue.catbird.partridge.eraLink&collection=blue.catbird.partridge.mek"
  )

  /// Everything a workspace needs, including the encrypted chat permissions it is built on.
  static let required = EncryptedSpacePermissions.chat.union([
    participateScope,
    workspaceReadScope,
    channelsReadScope,
    channelMailboxScope,
    channelConversationScope
  ])

  static func missing(in granted: Set<String>, for did: String) -> Set<String> {
    var missing = EncryptedSpacePermissions.missing(required, in: granted, for: did)
    if missing.contains(participateScope), coversParticipation(granted, for: did) {
      missing.remove(participateScope)
    }
    return missing
  }

  // MARK: - Expanded Permission Set

  /// The Space permissions `org.atgrp.authParticipate` stands for.
  static let participateSpaceScopes: Set<String> = [
    "space:org.atgrp.meta?action=read&authority=*&skey=self",
    "space:org.atgrp.members?action=create&action=delete&action=read&action=update&authority=*&collection=org.atgrp.confirmation&skey=self",
    "space:org.atgrp.inbox?action=read&manage=create&skey=self"
  ]

  /// The service methods `org.atgrp.authParticipate` stands for, each for any audience.
  static let participateMethods: Set<String> = [
    "org.atgrp.requestJoin",
    "org.atgrp.cancelJoinRequest",
    "org.atgrp.internal.getJoinRequest",
    "org.atgrp.leaveGroup",
    "org.atgrp.internal.getActorInvites",
    "org.atgrp.internal.declineInvite",
    "org.atgrp.mod.submitReport",
    "org.atgrp.mod.submitAppeal",
    "org.atgrp.mod.querySelfHistory"
  ]

  /// A server may report a permission set as the permissions inside it instead of the
  /// `include:` string that was requested. Every part has to be present to count.
  private static func coversParticipation(_ granted: Set<String>, for did: String) -> Bool {
    let methods = granted.reduce(into: Set<String>()) { $0.formUnion(methodsForAnyAudience(in: $1)) }
    return methods.isSuperset(of: participateMethods)
      && GatewayScopeGrantMatching.grants(granted, coverAll: participateSpaceScopes, accountDID: did)
  }

  /// Methods an `rpc:` scope allows for every audience: `rpc:<method>?aud=*` or
  /// `rpc?aud=*&lxm=<method>&lxm=<method>`.
  private static func methodsForAnyAudience(in scope: String) -> Set<String> {
    let parts = scope.split(separator: "?", maxSplits: 1)
    guard parts.count == 2, parts[0] == "rpc" || parts[0].hasPrefix("rpc:") else { return [] }
    let parameters = parts[1].split(separator: "&")
    guard parameters.contains("aud=*") || parameters.contains("aud=%2A") else { return [] }
    var methods = Set(parameters.filter { $0.hasPrefix("lxm=") }.map { String($0.dropFirst("lxm=".count)) })
    let named = parts[0].dropFirst("rpc:".count)
    if !named.isEmpty { methods.insert(String(named)) }
    return methods
  }
}

/// Why Catbird cannot ask for workspace permissions from the current session.
enum WorkspacePermissionError: UserFacingLocalizedError, Equatable, Sendable {
  /// The session acts as a group, but its workspaces open with the member's own account.
  case memberAccountRequired

  var errorDescription: String? {
    switch self {
    case .memberAccountRequired:
      return String(
        localized: "Switch to your own account to allow access to workspaces, then come back to this group.",
        comment: "Error when a group session needs workspace permissions that only the member's own account can give."
      )
    }
  }
}

// MARK: - Account Checks

extension AppState {
  /// Read-only check before workspaces load by themselves. Only a tap may start OAuth.
  @MainActor
  func hasWorkspacePermissions() async -> Bool {
    let account = effectiveMLSAppState
    let granted = Set(await account.resolveGrantedOAuthScopes())
    return WorkspacePermissions.missing(in: granted, for: account.userDID).isEmpty
  }

  /// Asks the account's server for any workspace permission it has not granted yet.
  @MainActor
  func ensureWorkspacePermissions(present: @escaping WorkspaceOperations.PermissionPage) async throws {
    // Never ask on behalf of the group: its account does not hold the member's channel keys.
    guard !workspaceSessionIdentityResolution().isGroupSession else {
      guard await hasWorkspacePermissions() else { throw WorkspacePermissionError.memberAccountRequired }
      return
    }
    try await AppStateManager.shared.authentication.ensureWorkspacePermissions(present: present)
  }
}

// MARK: - Operations

extension WorkspaceOperations {
  /// Shows the server's permission page and returns the URL it finished on.
  typealias PermissionPage = @MainActor (URL) async throws -> URL

  /// Runs before workspaces load by themselves, so it never starts OAuth.
  @MainActor
  static func liveHasPermissions(appState: AppState) async -> Bool {
    await appState.hasWorkspacePermissions()
  }

  @MainActor
  static func liveEnsurePermissions(appState: AppState, present: @escaping PermissionPage) async throws {
    try await appState.ensureWorkspacePermissions(present: present)
  }
}

// MARK: - Store

extension WorkspaceStore {
  /// Call from a tap, before the first workspace request it leads to. Returns whether to go on.
  /// Closing the permission page is a choice, so it leaves no error behind.
  func requestPermissions(
    appState: AppState,
    present: @escaping WorkspaceOperations.PermissionPage
  ) async -> Bool {
    guard !isSubmitting else { return false }
    isSubmitting = true
    statusBannerError = nil
    defer { isSubmitting = false }

    do {
      try await operations.ensurePermissions(appState, present)
      needsPermissions = false
      return true
    } catch GatewayPermissionError.cancelled {
      return false
    } catch let error as GatewayPermissionError {
      statusBannerError = error.errorDescription
      return false
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(
          localized: "get access to workspaces",
          comment: "Error action when asking for workspace permissions fails."
        )
      )
      return false
    }
  }

  func requestPermissions(appState: AppState, using session: WebAuthenticationSession) async -> Bool {
    await requestPermissions(appState: appState) { authURL in
      try await session.presentEncryptedChatConsent(authURL)
    }
  }
}
