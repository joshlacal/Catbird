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

enum MultiAccountSessionError: LocalizedError, Sendable, Equatable {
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
  typealias ActiveClientLookup = @Sendable (String) async -> ATProtoClient?
  typealias ClientFactory = @Sendable (String) async throws -> ATProtoClient

  static let shared = MultiAccountSessionClientProvider()

  private static let logger = Logger(subsystem: "blue.catbird", category: "MultiAccountSessionClient")
  private let activeClientLookup: ActiveClientLookup
  private let clientFactory: ClientFactory
  private var pinnedClientsByDID: [String: ATProtoClient] = [:]
  private var inFlightByDID: [String: Task<ATProtoClient, Error>] = [:]
  private var invalidationEpochByDID: [String: UInt64] = [:]
  private var globalInvalidationEpoch: UInt64 = 0

  init(
    activeClientLookup: @escaping ActiveClientLookup = { did in
      await MultiAccountSessionClientProvider.defaultActiveAppClient(matching: did)
    },
    clientFactory: @escaping ClientFactory = { did in
      try await MultiAccountSessionClientProvider.defaultMakePinnedGatewayClient(for: did)
    }
  ) {
    self.activeClientLookup = activeClientLookup
    self.clientFactory = clientFactory
  }

  /// Returns the active AppState's client when `did` matches the active account, or an
  /// isolated DID-pinned gateway ATProtoClient for an authenticated secondary account.
  func client(for did: String) async throws -> ATProtoClient {
    let trimmedDID = did.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty else {
      throw MultiAccountSessionError.accountUnavailable(did: did)
    }

    if let activeClient = await activeClientLookup(trimmedDID) {
      return activeClient
    }

    if let cached = pinnedClientsByDID[trimmedDID] {
      return cached
    }

    let startEpoch = invalidationEpochByDID[trimmedDID] ?? 0
    let startGlobalEpoch = globalInvalidationEpoch

    if let inFlight = inFlightByDID[trimmedDID] {
      return try await awaitBootstrap(
        inFlight,
        did: trimmedDID,
        startEpoch: startEpoch,
        startGlobalEpoch: startGlobalEpoch
      )
    }

    let factory = clientFactory
    let bootstrap = Task {
      try await factory(trimmedDID)
    }
    inFlightByDID[trimmedDID] = bootstrap
    defer {
      if inFlightByDID[trimmedDID] == bootstrap {
        inFlightByDID.removeValue(forKey: trimmedDID)
      }
    }

    return try await awaitBootstrap(
      bootstrap,
      did: trimmedDID,
      startEpoch: startEpoch,
      startGlobalEpoch: startGlobalEpoch
    )
  }

  /// Evicts any cached pinned client and cancels any in-flight bootstrap for `accountDID`.
  func invalidate(accountDID: String) {
    let trimmedDID = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty else { return }
    invalidationEpochByDID[trimmedDID, default: 0] &+= 1
    inFlightByDID.removeValue(forKey: trimmedDID)?.cancel()
    pinnedClientsByDID.removeValue(forKey: trimmedDID)
  }

  /// Evicts all cached pinned clients and cancels all in-flight bootstraps.
  func invalidateAll() {
    globalInvalidationEpoch &+= 1
    for task in inFlightByDID.values {
      task.cancel()
    }
    inFlightByDID.removeAll()
    pinnedClientsByDID.removeAll()
  }

  private func awaitBootstrap(
    _ task: Task<ATProtoClient, Error>,
    did: String,
    startEpoch: UInt64,
    startGlobalEpoch: UInt64
  ) async throws -> ATProtoClient {
    let created: ATProtoClient
    do {
      created = try await task.value
    } catch {
      if isInvalidated(did: did, startEpoch: startEpoch, startGlobalEpoch: startGlobalEpoch) {
        throw MultiAccountSessionError.accountUnavailable(did: did)
      }
      throw error
    }

    guard !Task.isCancelled,
      !isInvalidated(did: did, startEpoch: startEpoch, startGlobalEpoch: startGlobalEpoch)
    else {
      throw MultiAccountSessionError.accountUnavailable(did: did)
    }

    pinnedClientsByDID[did] = created
    return created
  }

  private func isInvalidated(did: String, startEpoch: UInt64, startGlobalEpoch: UInt64) -> Bool {
    (invalidationEpochByDID[did] ?? 0) != startEpoch || globalInvalidationEpoch != startGlobalEpoch
  }

  private static func defaultActiveAppClient(matching did: String) async -> ATProtoClient? {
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

  private static func defaultMakePinnedGatewayClient(for did: String) async throws -> ATProtoClient {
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
