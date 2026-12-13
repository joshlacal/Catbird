import CatbirdMLS
import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Security
import SwiftData
import os

/// Ephemeral, non-persisting direct PDS XRPC client for App Store Guideline 5.1.1(v) account deletion.
///
/// Upstream AT Protocol PDS implementations (`com.atproto.server.requestAccountDelete` &
/// `com.atproto.server.deleteAccount`) reject OAuth tokens (`403 Forbidden: OAuth credentials are not supported`).
/// This client exchanges `(identifier, password)` directly with the user's resolved HTTPS PDS via
/// `com.atproto.server.createSession` over an ephemeral `URLSession` (`urlCache = nil`,
/// `httpCookieStorage = nil`, `urlCredentialStorage = nil`), holding the returned `accessJwt`
/// strictly in local call-frame memory and discarding `refreshJwt` immediately.
struct PDSDirectDeletionClient: Sendable {
  private let sessionOverride: URLSession?
  private let timeoutSeconds: TimeInterval

  init(session: URLSession? = nil, timeoutSeconds: TimeInterval = 20.0) {
    self.sessionOverride = session
    self.timeoutSeconds = timeoutSeconds
  }

  private func withSession<T>(_ body: (URLSession) async throws -> T) async throws -> T {
    if let sessionOverride {
      return try await body(sessionOverride)
    }
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    let ephemeral = URLSession(configuration: config)
    defer { ephemeral.finishTasksAndInvalidate() }
    return try await body(ephemeral)
  }

  func createEphemeralSession(
    pdsURL: URL,
    identifier: String,
    password: String,
    authFactorToken: String? = nil
  ) async throws -> String {
    guard AccountDeletionFlow.isSafeDirectPDSEndpoint(pdsURL) else {
      throw PDSDirectDeletionError.invalidPDSEndpoint
    }
    guard !password.isEmpty else {
      throw PDSDirectDeletionError.missingPassword
    }

    let endpoint = pdsURL.appendingPathComponent("xrpc/com.atproto.server.createSession")
    var payload: [String: String] = [
      "identifier": identifier,
      "password": password,
    ]
    if let factor = authFactorToken?.trimmingCharacters(in: .whitespacesAndNewlines), !factor.isEmpty {
      payload["authFactorToken"] = factor
    }

    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.httpBody = try JSONSerialization.data(withJSONObject: payload)

    return try await withSession { session in
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else {
        throw PDSDirectDeletionError.pdsRejected(statusCode: 0, errorCode: nil, message: nil)
      }
      if (200..<300).contains(http.statusCode) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessJwt = json["accessJwt"] as? String,
              !accessJwt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
          throw PDSDirectDeletionError.pdsRejected(
            statusCode: http.statusCode,
            errorCode: "MalformedCreateSessionResponse",
            message: "PDS did not return an access token"
          )
        }
        return accessJwt
      }

      let (errCode, errMsg) = Self.parseXrpcError(from: data)
      if errCode == "AuthFactorTokenRequired" {
        throw PDSDirectDeletionError.authFactorTokenRequired(message: errMsg ?? "Email 2FA code required")
      }
      if http.statusCode == 400 || http.statusCode == 401 {
        throw PDSDirectDeletionError.invalidCredentials(
          statusCode: http.statusCode,
          errorCode: errCode,
          message: errMsg
        )
      }
      throw PDSDirectDeletionError.pdsRejected(
        statusCode: http.statusCode,
        errorCode: errCode,
        message: errMsg
      )
    }
  }

  func requestAccountDelete(pdsURL: URL, accessJwt: String) async throws {
    guard AccountDeletionFlow.isSafeDirectPDSEndpoint(pdsURL) else {
      throw PDSDirectDeletionError.invalidPDSEndpoint
    }
    let endpoint = pdsURL.appendingPathComponent("xrpc/com.atproto.server.requestAccountDelete")
    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
    request.httpMethod = "POST"
    request.setValue("Bearer \(accessJwt)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")

    try await withSession { session in
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else {
        throw PDSDirectDeletionError.pdsRejected(statusCode: 0, errorCode: nil, message: nil)
      }
      guard (200..<300).contains(http.statusCode) else {
        let (errCode, errMsg) = Self.parseXrpcError(from: data)
        throw PDSDirectDeletionError.pdsRejected(
          statusCode: http.statusCode,
          errorCode: errCode,
          message: errMsg
        )
      }
    }
  }

  func deleteAccount(
    pdsURL: URL,
    did: String,
    password: String,
    token: String,
    accessJwt: String
  ) async throws {
    guard AccountDeletionFlow.isSafeDirectPDSEndpoint(pdsURL) else {
      throw PDSDirectDeletionError.invalidPDSEndpoint
    }
    let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedToken.isEmpty else {
      throw PDSDirectDeletionError.missingConfirmationToken
    }
    guard !password.isEmpty else {
      throw PDSDirectDeletionError.missingPassword
    }

    let endpoint = pdsURL.appendingPathComponent("xrpc/com.atproto.server.deleteAccount")
    let payload: [String: String] = [
      "did": did,
      "password": password,
      "token": trimmedToken,
    ]
    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
    request.httpMethod = "POST"
    request.setValue("Bearer \(accessJwt)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.httpBody = try JSONSerialization.data(withJSONObject: payload)

    try await withSession { session in
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else {
        throw PDSDirectDeletionError.pdsRejected(statusCode: 0, errorCode: nil, message: nil)
      }
      guard (200..<300).contains(http.statusCode) else {
        let (errCode, errMsg) = Self.parseXrpcError(from: data)
        if errCode == "ExpiredToken" {
          throw PDSDirectDeletionError.expiredToken(message: errMsg)
        }
        if errCode == "InvalidToken" {
          throw PDSDirectDeletionError.invalidToken(message: errMsg)
        }
        if http.statusCode == 401 || errCode == "AuthenticationRequired" {
          throw PDSDirectDeletionError.invalidCredentials(
            statusCode: http.statusCode,
            errorCode: errCode,
            message: errMsg
          )
        }
        throw PDSDirectDeletionError.pdsRejected(
          statusCode: http.statusCode,
          errorCode: errCode,
          message: errMsg
        )
      }
    }
  }

  private static func parseXrpcError(from data: Data) -> (String?, String?) {
    guard !data.isEmpty,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      return (nil, nil)
    }
    return (json["error"] as? String, json["message"] as? String)
  }
}

struct AccountErasureRecoveryRequired: LocalizedError {
  var errorDescription: String? {
    String(localized: "Catbird could not confirm erasure of your encrypted chat history. Sign in to this account on a device authorized for encrypted chat, or open Encrypted Chat to enroll and approve this device, then retry. Your hosted account remains active.", comment: "Account deletion error when encrypted chat erasure needs an authorized device.")
  }
}

enum HostedPeerErasureError: LocalizedError {
  case pending
  case unverified

  var errorDescription: String? {
    switch self {
    case .pending:
      String(localized: "Other chat services are still processing the request to erase your encrypted history. Keep this device signed in and retry. Your hosted account is still active.", comment: "Account deletion error while peer chat services process erasure.")
    case .unverified:
      String(localized: "Catbird could not verify that every chat service erased your encrypted history. Your hosted account is still active. Keep this device signed in and retry after the chat services can confirm erasure.", comment: "Account deletion error when peer chat erasure cannot yet be verified.")
    }
  }
}

protocol PendingLabyrinthErasureStoring: Sendable {
  func save(_ capability: LabyrinthErasureCapability) throws
  func loadAll() -> [LabyrinthErasureCapability]
  func remove(forAccountDid accountDid: String)
}

/// Keychain-only storage for pending post-deletion Labyrinth erasure capabilities.
/// Receipts are purged immediately upon confirmation and never logged.
struct KeychainPendingLabyrinthErasureStore: PendingLabyrinthErasureStoring, Sendable {
  static let service = "blue.catbird.pending-labyrinth-erasure"

  private let accessGroup: String?

  init(accessGroup: String? = KeychainPendingLabyrinthErasureStore.defaultAccessGroup()) {
    self.accessGroup = accessGroup
  }

  private static func defaultAccessGroup() -> String? {
    #if targetEnvironment(simulator)
    return nil
    #else
    return KeychainPlatformKeyStore.resolvedAccessGroup(suffix: "blue.catbird.shared")
    #endif
  }

  func save(_ capability: LabyrinthErasureCapability) throws {
    let encoded = try JSONEncoder().encode(capability)
    remove(forAccountDid: capability.accountDid)

    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: capability.accountDid,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      kSecValueData as String: encoded,
    ]
    if let accessGroup, !accessGroup.isEmpty {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    #if os(macOS)
    query[kSecUseDataProtectionKeychain as String] = true
    #endif

    let status = SecItemAdd(query as CFDictionary, nil)
    guard status == errSecSuccess else {
      throw NSError(
        domain: NSOSStatusErrorDomain,
        code: Int(status),
        userInfo: [NSLocalizedDescriptionKey: "Failed to persist pending erasure receipt in Keychain."]
      )
    }
  }

  func loadAll() -> [LabyrinthErasureCapability] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    if let accessGroup, !accessGroup.isEmpty {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    #if os(macOS)
    query[kSecUseDataProtectionKeychain as String] = true
    #endif

    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess, let items = result as? [Data] else {
      if status == errSecSuccess, let single = result as? Data,
         let decoded = try? JSONDecoder().decode(LabyrinthErasureCapability.self, from: single)
      {
        return [decoded]
      }
      return []
    }
    let decoder = JSONDecoder()
    return items.compactMap { try? decoder.decode(LabyrinthErasureCapability.self, from: $0) }
  }

  func remove(forAccountDid accountDid: String) {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: accountDid,
    ]
    if let accessGroup, !accessGroup.isEmpty {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    #if os(macOS)
    query[kSecUseDataProtectionKeychain as String] = true
    #endif
    SecItemDelete(query as CFDictionary)
  }
}

/// Coordinates the deletion and erasure of Catbird-held account data to satisfy
/// App Store Review Guideline 5.1.1(v).
@MainActor
struct AccountDeletionCoordinator {
  private static let logger = Logger(subsystem: "blue.catbird", category: "AccountDeletionCoordinator")
  private static let remoteChatDeviceCollection = "blue.catbird.chat.device"
  private static let remoteMailboxKeysCollection = "blue.catbird.labyrinth.mailboxKeys"

  /// Classifies an account's Encrypted Chat enrollment status without initializing
  /// `MLSClientCoordinator`, opening SQLCipher storage, enabling Encrypted Chat, or
  /// publishing device key records.
  ///
  /// Offline, network, server, or missing-session lookup failures always classify as
  /// `.verificationUnavailable` (never `.notEnrolled`) so enrolled accounts remain fail-closed.
  static func resolveChatEnrollmentPreflight(
    forDID did: String,
    storageRoot: URL? = nil,
    appStateOverride: AppState? = nil,
    clientOverride: ATProtoClient? = nil,
    coordinatorOverride: MLSClientCoordinator? = nil,
    experimentalSettings: ExperimentalSettings = .shared,
    hasLocalMLSArtifactsCheck: ((String, URL?) -> Bool)? = nil,
    remoteDeviceCountLookup: (@MainActor @Sendable (String) async throws -> Int)? = nil
  ) async -> AccountDeletionChatPreflightState {
    guard !did.isEmpty else { return .verificationUnavailable }

    let resolvedAppState = erasureAppState(for: did, override: appStateOverride)
    var existingCoordinator = coordinatorOverride ?? resolvedAppState?.mlsCoordinator
    if existingCoordinator?.isClosedForSession == true {
      existingCoordinator = nil
    }
    if let coordinator = existingCoordinator, !coordinator.isHandleClosed {
      do {
        let isPending = try await coordinator.isDevicePendingApproval()
        return isPending ? .requiresDeviceApproval : .approvedOnThisDevice
      } catch {
        logger.warning(
          "Chat preflight could not verify coordinator approval state: \(error.localizedDescription)"
        )
        return .verificationUnavailable
      }
    }

    let hasLocalArtifacts =
      hasLocalMLSArtifactsCheck?(did, storageRoot)
      ?? hasLocalMLSArtifacts(forDID: did, storageRoot: storageRoot)
    let hasRecordedEnrollment = experimentalSettings.hasRecordedMLSEnrollment(for: did)

    if hasLocalArtifacts && hasRecordedEnrollment {
      return .approvedOnThisDevice
    }
    if hasLocalArtifacts || hasRecordedEnrollment {
      return .requiresDeviceApproval
    }

    do {
      let remoteRecordCount: Int
      if let remoteDeviceCountLookup {
        remoteRecordCount = try await remoteDeviceCountLookup(did)
      } else {
        let resolvedClient =
          clientOverride
          ?? resolvedAppState?.atProtoClient
          ?? AppStateManager.shared.authentication.client
        guard let client = resolvedClient,
          (await client.getCurrentAccount())?.did == did
        else {
          return .verificationUnavailable
        }
        remoteRecordCount = try await fetchRemoteRegisteredChatDeviceCount(
          forDID: did,
          client: client
        )
      }
      return remoteRecordCount > 0 ? .requiresDeviceApproval : .notEnrolled
    } catch {
      logger.warning(
        "Chat enrollment preflight verification unavailable: \(error.localizedDescription)"
      )
      return .verificationUnavailable
    }
  }

  /// Queries remote registered Encrypted Chat device and mailbox key records via `atProtoClient`
  /// without touching `MLSClientCoordinator` or SQLCipher storage.
  private static func fetchRemoteRegisteredChatDeviceCount(
    forDID did: String,
    client: ATProtoClient
  ) async throws -> Int {
    let repo = try ATIdentifier(string: did)
    let deviceCollection = try NSID(nsidString: remoteChatDeviceCollection)
    let (deviceStatus, deviceOutput) = try await client.com.atproto.repo.listRecords(
      input: ComAtprotoRepoListRecords.Parameters(
        repo: repo,
        collection: deviceCollection,
        limit: 1
      )
    )
    guard (200..<300).contains(deviceStatus), let deviceOutput else {
      throw URLError(.badServerResponse)
    }
    if !deviceOutput.records.isEmpty {
      return deviceOutput.records.count
    }

    let mailboxKeysCollection = try NSID(nsidString: remoteMailboxKeysCollection)
    let (mailboxStatus, mailboxOutput) = try await client.com.atproto.repo.listRecords(
      input: ComAtprotoRepoListRecords.Parameters(
        repo: repo,
        collection: mailboxKeysCollection,
        limit: 1
      )
    )
    guard (200..<300).contains(mailboxStatus), let mailboxOutput else {
      throw URLError(.badServerResponse)
    }
    return mailboxOutput.records.count
  }

  /// Exchanges `(did, password)` for an in-memory-only PDS Bearer JWT and calls
  /// `com.atproto.server.requestAccountDelete` directly against `pdsURL`.
  static func requestHostedAccountDeletionCode(
    forDID did: String,
    password: String,
    authFactorToken: String? = nil,
    pdsURL: URL,
    directClient: PDSDirectDeletionClient = PDSDirectDeletionClient()
  ) async throws {
    let accessJwt = try await directClient.createEphemeralSession(
      pdsURL: pdsURL,
      identifier: did,
      password: password,
      authFactorToken: authFactorToken
    )
    try await directClient.requestAccountDelete(pdsURL: pdsURL, accessJwt: accessJwt)
  }

  /// Executes permanent hosted PDS account deletion in safe destructive order:
  /// 1. Pre-validates `(did, password)` via ephemeral `com.atproto.server.createSession`.
  /// 2. Obtains a short-lived, single-use Labyrinth erasure capability while the OAuth session
  ///    is live, without modifying any remote encrypted chat backups.
  /// 3. Best effort, removes the account's Circles from its PDS (`CircleAccountErasure`).
  /// 4. Calls `com.atproto.server.deleteAccount` directly on `pdsURL`. If the confirmation code
  ///    is rejected (`InvalidToken`, `ExpiredToken`) or fails transiently, revokes/discards the
  ///    unused capability and leaves all remote encrypted chat backups and local data intact.
  /// 5. Only after PDS HTTP 2xx, persists the erasure receipt in the Keychain, redeems it to
  ///    erase remote encrypted chat backups (purging the Keychain receipt upon confirmation, or
  ///    retaining it for next-launch retry if connectivity drops), and wipes remaining local data.
  @discardableResult
  static func performHostedAccountDeletion(
    forDID did: String,
    password: String,
    confirmationToken: String,
    authFactorToken: String? = nil,
    pdsURL: URL,
    storageRoot: URL? = nil,
    keystore: any PlatformKeyStore = KeychainPlatformKeyStore(),
    circleKeychain: any CircleKeychain = SystemCircleKeychain(),
    modelContext: ModelContext? = nil,
    appStateOverride: AppState? = nil,
    clientOverride: ATProtoClient? = nil,
    coordinatorOverride: MLSClientCoordinator? = nil,
    chatPreflightState: AccountDeletionChatPreflightState? = nil,
    experimentalSettings: ExperimentalSettings = .shared,
    remoteDeviceCountLookup: (@MainActor @Sendable (String) async throws -> Int)? = nil,
    pendingErasureStore: any PendingLabyrinthErasureStoring = KeychainPendingLabyrinthErasureStore(),
    mintRemoteErasureCapability: (@MainActor @Sendable (String) async throws -> LabyrinthErasureCapability)? = nil,
    revokeRemoteErasureCapability: (@MainActor @Sendable (LabyrinthErasureCapability) async -> Void)? = nil,
    remoteMLSErasure: (@MainActor @Sendable (String) async throws -> Void)? = nil,
    localErasureOverride: (@MainActor @Sendable (String) async throws -> Void)? = nil,
    circleErasureTransport: (any CircleAccountErasureTransport)? = nil,
    directClient: PDSDirectDeletionClient = PDSDirectDeletionClient()
  ) async throws -> HostedAccountDeletionOutcome {
    var resolvedCoordinatorForSession: MLSClientCoordinator?
    var openedTransientCoordinator = false

    defer {
      if openedTransientCoordinator, let coordinator = resolvedCoordinatorForSession {
        Task { await coordinator.close() }
      }
    }

    let hasExplicitRemoteOverride =
      mintRemoteErasureCapability != nil
      || remoteMLSErasure != nil
      || coordinatorOverride != nil
    let hasLocalArtifacts = hasLocalMLSArtifacts(forDID: did, storageRoot: storageRoot)
    let hasRecordedEnrollment = experimentalSettings.hasRecordedMLSEnrollment(for: did)
    let resolvedPreflight: AccountDeletionChatPreflightState?
    if hasExplicitRemoteOverride {
      resolvedPreflight = nil
    } else if let chatPreflightState, !hasLocalArtifacts, !hasRecordedEnrollment {
      resolvedPreflight = chatPreflightState
    } else {
      resolvedPreflight = await resolveChatEnrollmentPreflight(
        forDID: did,
        storageRoot: storageRoot,
        appStateOverride: appStateOverride,
        clientOverride: clientOverride,
        coordinatorOverride: coordinatorOverride,
        experimentalSettings: experimentalSettings,
        remoteDeviceCountLookup: remoteDeviceCountLookup
      )
    }
    let requiresRemoteErasure =
      hasExplicitRemoteOverride
      || hasLocalArtifacts
      || hasRecordedEnrollment
      || resolvedPreflight != .notEnrolled

    return try await HostedAccountDeletionSequence.run(
      password: password,
      confirmationToken: confirmationToken,
      requiresRemoteErasure: requiresRemoteErasure,
      authenticateHostedAccount: {
        try await directClient.createEphemeralSession(
          pdsURL: pdsURL,
          identifier: did,
          password: password,
          authFactorToken: authFactorToken
        )
      },
      prepareRemoteErasure: { () async throws -> LabyrinthErasureCapability? in
        if let mintRemoteErasureCapability {
          return try await mintRemoteErasureCapability(did)
        }
        if remoteMLSErasure != nil {
          return LabyrinthErasureCapability(
            accountDid: did,
            capabilityToken: "override-erasure-capability",
            deliveryServiceEndpoint: MLSEnvironment.production.endpointURL,
            deliveryServiceDid: MLSEnvironment.production.bareServiceDID,
            expiresAt: Date().addingTimeInterval(300),
            kind: .deliveryServiceCapability
          )
        }
        if resolvedPreflight == .requiresDeviceApproval || resolvedPreflight == .verificationUnavailable {
          throw AccountErasureRecoveryRequired()
        }
        let (coordinator, isTransient) = try await resolveCoordinatorForErasure(
          forDID: did,
          storageRoot: storageRoot,
          keystore: keystore,
          appStateOverride: appStateOverride,
          clientOverride: clientOverride,
          coordinatorOverride: coordinatorOverride
        )
        resolvedCoordinatorForSession = coordinator
        openedTransientCoordinator = isTransient
        return try await mintCapabilityWithApprovedDevice(coordinator)
      },
      revokeRemoteErasure: { capability in
        if let revokeRemoteErasureCapability {
          await revokeRemoteErasureCapability(capability)
          return
        }
        if let coordinator = resolvedCoordinatorForSession {
          await coordinator.revokeHostedAccountErasureCapability(capability)
        }
      },
      eraseCircles: {
        await eraseCirclesIfAuthenticated(
          forDID: did,
          appStateOverride: appStateOverride,
          clientOverride: clientOverride,
          transportOverride: circleErasureTransport
        )
      },
      deleteHostedAccount: { accessJwt, normalizedToken in
        try await directClient.deleteAccount(
          pdsURL: pdsURL,
          did: did,
          password: password,
          token: normalizedToken,
          accessJwt: accessJwt
        )
      },
      persistPendingErasure: { capability in
        try pendingErasureStore.save(capability)
      },
      eraseRemoteEncryptedData: { capability in
        if let remoteMLSErasure {
          try await remoteMLSErasure(did)
          return
        }
        if let coordinator = resolvedCoordinatorForSession {
          try await redeemCapabilityWithCoordinator(coordinator, capability: capability)
        } else {
          try await redeemCapabilityStandalone(capability)
        }
      },
      clearPendingErasure: { capability in
        pendingErasureStore.remove(forAccountDid: capability.accountDid)
      },
      eraseRemainingLocalData: {
        let state = erasureAppState(for: did, override: appStateOverride)
        if let coordinator = coordinatorOverride ?? resolvedCoordinatorForSession ?? state?.mlsCoordinator {
          await coordinator.close()
        }
        if let localErasureOverride {
          try await localErasureOverride(did)
        } else {
          try await eraseCatbirdData(
            forDID: did,
            storageRoot: storageRoot,
            keystore: keystore,
            circleKeychain: circleKeychain,
            modelContext: modelContext,
            skipRemoteMLSErasure: true
          )
        }
      }
    )
  }

  /// Retries any pending post-deletion Labyrinth erasure capabilities persisted in the Keychain
  /// (for example when connectivity dropped after `com.atproto.server.deleteAccount` succeeded).
  /// Purges each receipt immediately once every participating delivery service confirms erasure.
  @discardableResult
  static func retryPendingRemoteErasures(
    store: any PendingLabyrinthErasureStoring = KeychainPendingLabyrinthErasureStore(),
    redeemer: (@Sendable (LabyrinthErasureCapability) async throws -> Void)? = nil
  ) async -> Int {
    let pending = store.loadAll()
    guard !pending.isEmpty else { return 0 }

    var confirmedCount = 0
    for capability in pending {
      do {
        if let redeemer {
          try await redeemer(capability)
        } else {
          try await redeemCapabilityStandalone(capability)
        }
        store.remove(forAccountDid: capability.accountDid)
        confirmedCount += 1
        logger.info("🗑️ Confirmed pending post-deletion Labyrinth erasure and cleared Keychain receipt")
      } catch {
        if capability.isExpired {
          let nsError = error as NSError
          let isTerminalHTTP = [401, 403, 410].contains(nsError.code)
          let desc = error.localizedDescription
          let isTerminalStatus = isTerminalHTTP
            || desc.contains("401")
            || desc.contains("403")
            || desc.contains("410")
          if isTerminalStatus {
            store.remove(forAccountDid: capability.accountDid)
            logger.info("🗑️ Pruned expired pending Labyrinth erasure capability after terminal failure")
            continue
          }
        }
        logger.warning("Pending post-deletion Labyrinth erasure retry deferred: \(error.localizedDescription)")
      }
    }
    return confirmedCount
  }

  /// Temporarily deactivates the hosted AT Protocol account via `com.atproto.server.deactivateAccount`
  /// while enforcing `SettingsAccountBoundary` checks before and after the XRPC call.
  static func deactivateHostedAccount(
    forDID did: String,
    accountRevision: UInt64,
    client: ATProtoClient,
    appState: AppState
  ) async throws {
    try await appState.performSettingsAccountOperation {
      try Task.checkCancellation()
      guard (await client.getCurrentAccount())?.did == did,
            SettingsAccountBoundary.isCurrent(did, revision: accountRevision)
      else {
        throw CancellationError()
      }
      let statusCode = try await client.com.atproto.server.deactivateAccount(
        input: .init(deleteAfter: nil)
      )
      guard (200..<300).contains(statusCode) else {
        throw NSError(
          domain: "blue.catbird.server",
          code: statusCode,
          userInfo: [
            NSLocalizedDescriptionKey: String(
              localized: "Couldn’t deactivate your account (server responded with code \(statusCode)).",
              comment: "Error when com.atproto.server.deactivateAccount returns non-2xx."
            )
          ]
        )
      }
    }
  }

  /// Erases all account data held by Catbird:
  /// 1. Remote: Server-side Labyrinth/MLS erasure (`blue.catbird.labyrinth.deleteAccountData`) while
  ///    authenticated (unless explicitly performing a local-only wipe), plus Nest
  ///    gateway session/push revocation via `POST /auth/logout` using tokens resolved *before*
  ///    `removeAccount` wipes credentials.
  /// 2. Local SwiftData: `modelContext.delete` for `AppSettingsModel`, `Preferences`, `DraftPost` matching DID.
  /// 3. Filesystem & MLS Caches: purge draft/widget/spotlight caches + `MLSImageCache` + unconditional
  ///    local MLS SQLCipher DB (`<did_hash>.db*` + legacy `mls-state*`/`MLS*`) and Keychain key wipe.
  /// 4. Keychain & State: sign out and remove account from Petrel/Keychain and AppState.
  static func eraseCatbirdData(
    forDID did: String,
    token: String? = nil,
    storageRoot: URL? = nil,
    keystore: any PlatformKeyStore = KeychainPlatformKeyStore(),
    circleKeychain: any CircleKeychain = SystemCircleKeychain(),
    modelContext: ModelContext? = nil,
    skipRemoteMLSErasure: Bool = false,
    appStateOverride: AppState? = nil,
    clientOverride: ATProtoClient? = nil,
    coordinatorOverride: MLSClientCoordinator? = nil,
    chatPreflightState: AccountDeletionChatPreflightState? = nil,
    experimentalSettings: ExperimentalSettings = .shared,
    remoteDeviceCountLookup: (@MainActor @Sendable (String) async throws -> Int)? = nil,
    remoteMLSErasure: (@MainActor @Sendable (String) async throws -> Void)? = nil,
    accountRemovalOverride: (@MainActor @Sendable (String) async throws -> Void)? = nil
  ) async throws {
    guard !did.isEmpty else { return }
    logger.info("🗑️ Starting Catbird data erasure for account: \(did)")

    // 1a. Resolve active/stored auth tokens BEFORE removeAccount wipes Keychain credentials.
    let resolvedTokens = await resolveAuthTokensForRevocation(forDID: did, explicitToken: token)

    // 1b. D-3 / 5.1.1(v) fail-closed remote MLS & Labyrinth erasure while credentials are live.
    //     If remote deletion fails, throw BEFORE wiping local SQLCipher DB, Keychain keys,
    //     SwiftData, or the OAuth session so the user can retry without orphaning server state.
    if !skipRemoteMLSErasure {
      try await eraseServerSideLabyrinthDataIfAuthenticated(
        forDID: did,
        storageRoot: storageRoot,
        keystore: keystore,
        appStateOverride: appStateOverride,
        clientOverride: clientOverride,
        coordinatorOverride: coordinatorOverride,
        chatPreflightState: chatPreflightState,
        experimentalSettings: experimentalSettings,
        remoteDeviceCountLookup: remoteDeviceCountLookup,
        remoteMLSErasure: remoteMLSErasure
      )
    }

    // 1c. Remote: Revoke Nest gateway session and push registrations.
    await revokeNestGatewaySession(forDID: did, tokens: resolvedTokens)

    // 2. Local SwiftData: Purge account-scoped models.
    if let context = modelContext {
      purgeSwiftData(forDID: did, in: context)
    }

    // 3. Filesystem & MLS artifacts: Purge local caches, image cache, SQLCipher DB, and Keychain keys
    // unconditionally (even when mlsCoordinator == nil).
    await purgeFilesystemData(forDID: did)
    await MLSImageCache.shared.purge(for: did)
    try? CircleKeyStore.wipe(accountDID: did, keychain: circleKeychain)
    AppState.wipeLocalMLSArtifacts(for: did, storageRoot: storageRoot, keystore: keystore)
    AppState.clearPendingMLSDeviceRetirements(forDID: did)

    // 4 & 5. Keychain & State: Sign out and remove account from Petrel/Keychain and AppState.
    do {
      if let accountRemovalOverride {
        try await accountRemovalOverride(did)
      } else {
        try await AppStateManager.shared.authentication.removeAccount(did: did)
      }
      try? CircleKeyStore.wipe(accountDID: did, keychain: circleKeychain)
      AppState.wipeLocalMLSArtifacts(for: did, storageRoot: storageRoot, keystore: keystore)
      await MLSImageCache.shared.purge(for: did)
      logger.info("✅ Finished Catbird data erasure for account: \(did)")
    } catch {
      try? CircleKeyStore.wipe(accountDID: did, keychain: circleKeychain)
      AppState.wipeLocalMLSArtifacts(for: did, storageRoot: storageRoot, keystore: keystore)
      await MLSImageCache.shared.purge(for: did)
      logger.error("Failed to remove account from AuthManager: \(error.localizedDescription)")
      throw error
    }
  }

  /// Removes the account's Circles from its PDS while its session is live. Best effort: logs and
  /// returns when the session is missing or belongs to another account, because deleting the PDS
  /// account removes the same data and the Circle AppView purges its copy when it sees the deletion.
  @discardableResult
  static func eraseCirclesIfAuthenticated(
    forDID did: String,
    appStateOverride: AppState? = nil,
    clientOverride: ATProtoClient? = nil,
    transportOverride: (any CircleAccountErasureTransport)? = nil
  ) async -> CircleAccountErasureReport? {
    if let transportOverride {
      return await CircleAccountErasure.run(accountDID: did, transport: transportOverride)
    }
    let resolvedAppState = erasureAppState(for: did, override: appStateOverride)
    let resolvedClient = clientOverride ?? resolvedAppState?.atProtoClient ?? AppStateManager.shared.authentication.client
    guard let client = resolvedClient,
          (await client.getCurrentAccount())?.did == did
    else {
      logger.info("No live session for the deleted account; leaving Circles to the PDS deletion")
      return nil
    }
    return await CircleAccountErasure.run(
      accountDID: did,
      transport: PetrelCircleAccountErasureTransport(client: client, accountDID: did)
    )
  }

  static func eraseServerSideLabyrinthDataIfAuthenticated(
    forDID did: String,
    storageRoot: URL? = nil,
    keystore: any PlatformKeyStore = KeychainPlatformKeyStore(),
    appStateOverride: AppState? = nil,
    clientOverride: ATProtoClient? = nil,
    coordinatorOverride: MLSClientCoordinator? = nil,
    requirePeerErasureConfirmation: Bool = false,
    chatPreflightState: AccountDeletionChatPreflightState? = nil,
    experimentalSettings: ExperimentalSettings = .shared,
    remoteDeviceCountLookup: (@MainActor @Sendable (String) async throws -> Int)? = nil,
    remoteMLSErasure: (@MainActor @Sendable (String) async throws -> Void)? = nil
  ) async throws {
    if let remoteMLSErasure {
      try await remoteMLSErasure(did)
      return
    }

    if let coordinatorOverride {
      try await eraseWithApprovedDevice(coordinatorOverride, requirePeerErasureConfirmation: requirePeerErasureConfirmation)
      return
    }

    let hasLocalArtifacts = hasLocalMLSArtifacts(forDID: did, storageRoot: storageRoot)
    let hasRecordedEnrollment = experimentalSettings.hasRecordedMLSEnrollment(for: did)
    if !hasLocalArtifacts && !hasRecordedEnrollment {
      let resolvedPreflight: AccountDeletionChatPreflightState
      if let chatPreflightState {
        resolvedPreflight = chatPreflightState
      } else {
        resolvedPreflight = await resolveChatEnrollmentPreflight(
          forDID: did,
          storageRoot: storageRoot,
          appStateOverride: appStateOverride,
          clientOverride: clientOverride,
          coordinatorOverride: coordinatorOverride,
          experimentalSettings: experimentalSettings,
          remoteDeviceCountLookup: remoteDeviceCountLookup
        )
      }
      if resolvedPreflight == .notEnrolled {
        logger.info("🗑️ Verified no local or remote Encrypted Chat enrollment; skipping Labyrinth erasure")
        return
      }
      if resolvedPreflight == .requiresDeviceApproval || resolvedPreflight == .verificationUnavailable {
        throw AccountErasureRecoveryRequired()
      }
    }

    let resolvedAppState = erasureAppState(for: did, override: appStateOverride)

    let resolvedClient = clientOverride ?? resolvedAppState?.atProtoClient ?? AppStateManager.shared.authentication.client
    guard let client = resolvedClient,
          (await client.getCurrentAccount())?.did == did
    else {
      throw AccountErasureRecoveryRequired()
    }

    var coordinator = resolvedAppState?.mlsCoordinator
    if coordinator?.isClosedForSession == true { coordinator = nil }
    if coordinator == nil, let appState = resolvedAppState {
      coordinator = await appState.getOrOpenMLSCoordinator()
    }

    var openedTransientCoordinator = false
    if coordinator == nil, hasLocalMLSArtifacts(forDID: did, storageRoot: storageRoot) {
      coordinator = try await openTransientCoordinatorForErasure(
        forDID: did,
        client: client,
        appState: resolvedAppState,
        storageRoot: storageRoot,
        keystore: keystore
      )
      openedTransientCoordinator = true
    }

    if let coordinator {
      defer {
        if openedTransientCoordinator {
          Task { await coordinator.close() }
        }
      }
      let erasingDeviceID = AppState.existingMLSDeviceID(for: did)
      try await eraseWithApprovedDevice(coordinator, requirePeerErasureConfirmation: requirePeerErasureConfirmation)
      if requirePeerErasureConfirmation { return }
      await coordinator.close()
      if let erasingDeviceID {
        AppState.clearErasedMLSDeviceID(for: did, expected: erasingDeviceID)
      }
      logger.info("🗑️ Erased server-side & local MLS/Labyrinth account data via MLSClientCoordinator")
      return
    }

    throw AccountErasureRecoveryRequired()
  }

  private static func erasureAppState(for did: String, override: AppState?) -> AppState? {
    if let override, override.userDID == did { return override }
    if let current = AppStateManager.shared.lifecycle.appState, current.userDID == did { return current }
    return AppStateManager.shared.getState(for: did)
  }

  private static func eraseWithApprovedDevice(
    _ coordinator: MLSClientCoordinator,
    requirePeerErasureConfirmation: Bool
  ) async throws {
    if coordinator.isHandleClosed {
      try await coordinator.resumeFromBackground()
    }
    guard try await !coordinator.isDevicePendingApproval() else {
      throw AccountErasureRecoveryRequired()
    }
    do {
      if requirePeerErasureConfirmation {
        try await coordinator.deleteAccountDataForHostedAccount()
      } else {
        try await coordinator.deleteAccountData()
      }
    } catch CatbirdMLS.MlsError.InvalidState(let message) where message.contains("PeerErasurePending") {
      throw HostedPeerErasureError.pending
    } catch CatbirdMLS.MlsError.InvalidState(let message) where message.contains("PeerErasureUnverified") {
      throw HostedPeerErasureError.unverified
    } catch CatbirdMLS.MlsError.InvalidState(let message) where message.localizedCaseInsensitiveContains("enroll") {
      throw AccountErasureRecoveryRequired()
    }
  }

  private static func resolveCoordinatorForErasure(
    forDID did: String,
    storageRoot: URL?,
    keystore: any PlatformKeyStore,
    appStateOverride: AppState?,
    clientOverride: ATProtoClient?,
    coordinatorOverride: MLSClientCoordinator?
  ) async throws -> (coordinator: MLSClientCoordinator, isTransient: Bool) {
    if let coordinatorOverride {
      return (coordinatorOverride, false)
    }

    let resolvedAppState = erasureAppState(for: did, override: appStateOverride)
    let resolvedClient = clientOverride ?? resolvedAppState?.atProtoClient ?? AppStateManager.shared.authentication.client
    guard let client = resolvedClient,
          (await client.getCurrentAccount())?.did == did
    else {
      throw AccountErasureRecoveryRequired()
    }

    var coordinator = resolvedAppState?.mlsCoordinator
    if coordinator?.isClosedForSession == true { coordinator = nil }
    if coordinator == nil, let appState = resolvedAppState {
      coordinator = await appState.getOrOpenMLSCoordinator()
    }

    if let coordinator {
      return (coordinator, false)
    }

    if hasLocalMLSArtifacts(forDID: did, storageRoot: storageRoot) {
      let transient = try await openTransientCoordinatorForErasure(
        forDID: did,
        client: client,
        appState: resolvedAppState,
        storageRoot: storageRoot,
        keystore: keystore
      )
      return (transient, true)
    }

    throw AccountErasureRecoveryRequired()
  }

  private static func mintCapabilityWithApprovedDevice(
    _ coordinator: MLSClientCoordinator
  ) async throws -> LabyrinthErasureCapability {
    if coordinator.isHandleClosed {
      try await coordinator.resumeFromBackground()
    }
    guard try await !coordinator.isDevicePendingApproval() else {
      throw AccountErasureRecoveryRequired()
    }
    do {
      return try await coordinator.mintHostedAccountErasureCapability()
    } catch CatbirdMLS.MlsError.InvalidState(let message) where message.localizedCaseInsensitiveContains("enroll") {
      throw AccountErasureRecoveryRequired()
    }
  }

  private static func redeemCapabilityWithCoordinator(
    _ coordinator: MLSClientCoordinator,
    capability: LabyrinthErasureCapability
  ) async throws {
    do {
      try await coordinator.redeemHostedAccountErasureCapability(capability)
    } catch CatbirdMLS.MlsError.InvalidState(let message) where message.contains("PeerErasurePending") {
      throw HostedPeerErasureError.pending
    } catch CatbirdMLS.MlsError.InvalidState(let message) where message.contains("PeerErasureUnverified") {
      throw HostedPeerErasureError.unverified
    }
  }

  private static func redeemCapabilityStandalone(
    _ capability: LabyrinthErasureCapability
  ) async throws {
    do {
      try await PetrelPlatformTransport.redeemLabyrinthErasureCapabilityStandalone(capability)
    } catch CatbirdMLS.MlsError.InvalidState(let message) where message.contains("PeerErasurePending") {
      throw HostedPeerErasureError.pending
    } catch CatbirdMLS.MlsError.InvalidState(let message) where message.contains("PeerErasureUnverified") {
      throw HostedPeerErasureError.unverified
    }
  }

  nonisolated static func hasLocalMLSArtifacts(forDID did: String, storageRoot: URL?) -> Bool {
    guard let root = try? (storageRoot ?? MLSAppGroupStorage.defaultStorageRoot()),
          let dbURL = try? MLSAppGroupStorage.databaseURL(storageRoot: root, accountDid: did)
    else {
      return false
    }
    for suffix in ["", "-wal", "-shm", "-journal"] {
      if FileManager.default.fileExists(atPath: dbURL.path + suffix) {
        return true
      }
    }
    return AppState.hasLegacyMLSDatabaseFiles(storageRoot: root, accountDid: did)
  }

  static func openTransientCoordinatorForErasure(
    forDID did: String,
    client: ATProtoClient,
    appState: AppState?,
    storageRoot: URL?,
    keystore: any PlatformKeyStore
  ) async throws -> MLSClientCoordinator {
    let resolvedRoot = try storageRoot ?? MLSAppGroupStorage.defaultStorageRoot()
    let mlsServiceDID = CatbirdGatewayConfiguration.current.mlsServiceDID(for: did)
    let environment: MLSEnvironment = if let mlsServiceDID {
      .custom(serviceDID: mlsServiceDID)
    } else {
      .production
    }
    let clientBaseURL = await client.networkService.baseURL
    let pdsEndpoint = clientBaseURL.absoluteString
    let deviceId = appState?.resolvedMLSDeviceID()
      ?? AppState.existingMLSDeviceID(for: did)
      ?? UUID().uuidString.lowercased()
    guard deviceId != AppState.unpersistedLockedDeviceID else {
      throw HostedPeerErasureError.unverified
    }
    let config = CatbirdMlsClientConfig(
      storageRoot: resolvedRoot.path,
      accountDid: did,
      deviceId: deviceId,
      homeDsDid: environment.bareServiceDID,
      homeDsEndpoint: environment.endpointURL.absoluteString,
      pdsEndpoint: pdsEndpoint
    )
    let transport = PetrelPlatformTransport(
      atProtoClient: client,
      boundAccountDid: did,
      homeDsEndpoint: environment.endpointURL,
      homeDsDid: environment.bareServiceDID,
      ownPdsEndpoint: clientBaseURL,
      actorDeviceId: deviceId
    )
    return try await MLSClientCoordinator.open(
      config: config,
      keystore: keystore,
      transport: transport
    )
  }

  static func resolveAuthTokensForRevocation(
    forDID did: String,
    explicitToken: String?
  ) async -> [String] {
    var tokens: [String] = []
    func appendUnique(_ candidate: String?) {
      guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty,
            !tokens.contains(trimmed) else { return }
      tokens.append(trimmed)
    }

    appendUnique(explicitToken)

    #if targetEnvironment(simulator)
    let accessGroup: String? = nil
    #else
    let accessGroup: String? = KeychainPlatformKeyStore.resolvedAccessGroup(suffix: "blue.catbird.shared")
    #endif

    let storage = KeychainStorage(namespace: "blue.catbird", accessGroup: accessGroup)
    if let session = try? await storage.getSession(for: did) {
      appendUnique(session.accessToken)
    }

    for accountKey in ["blue.catbird.gatewaySession.\(did)", "gatewaySession.\(did)"] {
      appendUnique(readGenericPasswordUTF8(account: accountKey, accessGroup: accessGroup))
      if accessGroup != nil {
        appendUnique(readGenericPasswordUTF8(account: accountKey, accessGroup: nil))
      }
    }

    return tokens
  }

  private static func readGenericPasswordUTF8(account: String, accessGroup: String?) -> String? {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    if let accessGroup, !accessGroup.isEmpty {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    #if os(macOS)
    query[kSecUseDataProtectionKeychain as String] = true
    #endif
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess,
          let data = item as? Data,
          let text = String(data: data, encoding: .utf8) else {
      return nil
    }
    return text
  }

  private static func revokeNestGatewaySession(forDID did: String, tokens: [String]) async {
    guard !tokens.isEmpty else { return }
    let gatewayURL = CatbirdGatewayConfiguration.current.origin
    let logoutURL = gatewayURL.appendingPathComponent("auth/logout")

    for token in tokens {
      var request = URLRequest(url: logoutURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
      request.httpMethod = "POST"
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")

      let session = URLSession(configuration: .ephemeral)
      defer { session.finishTasksAndInvalidate() }
      do {
        let (_, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
          logger.info("🚪 Gateway logout for \(did, privacy: .private) returned status \(http.statusCode)")
        }
      } catch {
        logger.warning("🚪 Gateway logout request failed (continuing erasure): \(error.localizedDescription)")
      }
    }
  }

  private static func purgeSwiftData(forDID did: String, in context: ModelContext) {
    let settingsId = AppSettingsModel.settingsId(for: did)
    do {
      try context.delete(model: AppSettingsModel.self, where: #Predicate { $0.id == settingsId })
      try context.delete(model: Preferences.self, where: #Predicate { $0.accountDID == did })
      try context.delete(model: DraftPost.self, where: #Predicate { $0.accountDID == did })
      try context.save()
      logger.info("✅ SwiftData purged for account \(did)")
    } catch {
      logger.error("Failed to purge SwiftData for account \(did): \(error.localizedDescription)")
    }
  }

  private static func purgeFilesystemData(forDID did: String) async {
    await AccountLocalDataPurger.purge(accountDID: did, scope: .allLocalData)
    SensitiveTempFileStore.purgeAll()
    LabelerDefinitionsDiskCache.remove(accountDID: did)
    TrendingTopicsDiskCache.remove(accountDID: did)
    FeedWidgetDataProvider.shared.clearWidgetData(for: did)
    await SpotlightEntityDonator.shared.removeAll()
    ThreadManager.clearPrefillCache()
  }
}
