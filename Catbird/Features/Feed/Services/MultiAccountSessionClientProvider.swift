//
//  MultiAccountSessionClientProvider.swift
//  Catbird
//
//  Provides isolated, DID-pinned Petrel ATProtoClient instances for secondary
//  authenticated accounts without switching AppStateManager's active account or
//  touching the active timeline's PostShadowManager.
//

import CatbirdMLSCore
import Foundation
import OSLog
import Petrel

enum MultiAccountSessionError: LocalizedError, Sendable {
  case accountUnavailable(did: String)
  case clientCreationFailed(did: String)

  var errorDescription: String? {
    switch self {
    case .accountUnavailable:
      String(
        localized: "That account’s session is unavailable. Sign in to it again from Accounts.",
        comment: "Error shown when a secondary account has no active saved session"
      )
    case .clientCreationFailed:
      String(
        localized: "Couldn’t connect to that account right now. Try again.",
        comment: "Error shown when creating a pinned client for a secondary account fails"
      )
    }
  }
}

actor MultiAccountSessionClientProvider {
  static let shared = MultiAccountSessionClientProvider()

  private let logger = Logger(subsystem: "blue.catbird", category: "MultiAccountSessionClient")
  private var pinnedClientsByDID: [String: ATProtoClient] = [:]
  private var inFlightByDID: [String: Task<ATProtoClient, Error>] = [:]

  init() {}

  /// Returns the active AppState's client when `did` matches the active account, or an
  /// isolated DID-pinned gateway ATProtoClient for an authenticated secondary account.
  func client(for did: String) async throws -> ATProtoClient {
    let trimmedDID = did.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty else {
      throw MultiAccountSessionError.accountUnavailable(did: did)
    }

    if let activeClient = await activeAppClient(matching: trimmedDID) {
      return activeClient
    }

    if let cached = pinnedClientsByDID[trimmedDID] {
      return cached
    }

    if let inFlight = inFlightByDID[trimmedDID] {
      return try await inFlight.value
    }

    let bootstrap = Task {
      try await self.makePinnedGatewayClient(for: trimmedDID)
    }
    inFlightByDID[trimmedDID] = bootstrap
    defer { inFlightByDID.removeValue(forKey: trimmedDID) }

    let created = try await bootstrap.value
    pinnedClientsByDID[trimmedDID] = created
    return created
  }

  func invalidate(did: String) {
    pinnedClientsByDID.removeValue(forKey: did)
    inFlightByDID[did]?.cancel()
    inFlightByDID.removeValue(forKey: did)
  }

  func invalidateAll() {
    pinnedClientsByDID.removeAll()
    for task in inFlightByDID.values {
      task.cancel()
    }
    inFlightByDID.removeAll()
  }

  private func activeAppClient(matching did: String) async -> ATProtoClient? {
    await MainActor.run {
      guard let active = AppStateManager.shared.lifecycle.appState,
        active.userDID == did,
        !active.isAccountSwitchSuspended,
        let client = active.atProtoClient
      else {
        return nil
      }
      return client
    }
  }

  private func makePinnedGatewayClient(for did: String) async throws -> ATProtoClient {
    #if targetEnvironment(simulator)
      let accessGroup: String? = nil
    #else
      let accessGroup: String? = KeychainPlatformKeyStore.resolvedAccessGroup(
        suffix: "blue.catbird.shared"
      )
    #endif

    let oauthConfig = CatbirdOAuthScopes.makeConfiguration()

    let client: ATProtoClient
    do {
      client = try await ATProtoClient(
        oauthConfig: oauthConfig,
        namespace: "blue.catbird",
        authMode: .gateway(
          try CatbirdGatewayConfiguration.petrelGateway(
            origin: CatbirdGatewayConfiguration.current.origin
          )
        ),
        userAgent: "Catbird/1.0",
        bskyAppViewDID: "did:web:api.bsky.app#bsky_appview",
        bskyChatDID: "did:web:api.bsky.chat#bsky_chat",
        accessGroup: accessGroup,
        accountSelectionMode: .pinned(did: did)
      )
      await client.networkService.setRequestIDHeader(name: "X-Catbird-Request-Id")
    } catch {
      logger.error(
        "Failed to create pinned client for secondary account: \(error.localizedDescription, privacy: .public)")
      throw MultiAccountSessionError.clientCreationFailed(did: did)
    }

    guard await client.getCurrentAccount()?.did == did else {
      throw MultiAccountSessionError.accountUnavailable(did: did)
    }
    return client
  }
}
