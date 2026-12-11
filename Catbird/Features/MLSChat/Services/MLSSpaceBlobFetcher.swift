//
//  MLSSpaceBlobFetcher.swift
//  Catbird
//
//  D1-private Space-credentialed blob fetcher for encrypted MLS attachments.
//  Conversation-Space blobs are fetched through the home delivery service's
//  `blue.catbird.chat.relaySpaceCredential` + `blue.catbird.chat.relaySpaceRead`
//  endpoints with RFC 9421 Proof-of-Possession signatures bound to the writer's DID,
//  so cross-PDS and cross-user reads succeed without revealing membership to the PDS.
//

import CatbirdMLSCore
import CryptoKit
import Foundation
import OSLog
import Petrel

/// Transport hooks for `MLSSpaceBlobFetcher` so unit tests can exercise the full
/// credential exchange, RFC 9421 PoP signing, caching, 401 retry, and CID verification
/// without hitting live servers.
struct MLSSpaceBlobRelayTransport: Sendable {
  struct HTTPResponse: Sendable {
    let statusCode: Int
    let data: Data
  }

  let getAccountDID: @Sendable () async throws -> String
  let getDelegationToken: @Sendable (_ space: SpaceRef) async throws -> String
  let mintServiceAuth: @Sendable (_ aud: String, _ lxm: String) async throws -> String
  let performRelayRequest: @Sendable (_ request: URLRequest, _ maxBytes: Int) async throws -> HTTPResponse
  let fetchPersonalMailboxBlob: @Sendable (_ space: SpaceRef, _ repo: DID, _ cid: CID) async throws -> (responseCode: Int, data: Data?)
}

/// Fetches encrypted attachment blobs referenced by `MLSSpaceBlobLocator` strings.
///
/// - Personal mailbox Spaces (`blue.catbird.labyrinth.mailbox`) read from the signed-in
///   account's own PDS with a 16 MiB response limit.
/// - Conversation Spaces (`blue.catbird.labyrinth.conversation`) obtain a Space credential
///   via `com.atproto.space.getDelegationToken` + `blue.catbird.chat.relaySpaceCredential`,
///   sign an RFC 9421 Proof-of-Possession header bound to the writer's DID, and read the
///   ciphertext through `blue.catbird.chat.relaySpaceRead` (`nsid = com.atproto.space.getBlob`).
/// - Every `2xx` payload is verified against the locator's raw blob CID (`CID.fromBlob(data)`).
actor MLSSpaceBlobFetcher {
  static let shared = MLSSpaceBlobFetcher()

  static let maxBlobResponseBytes = 16 * 1024 * 1024
  static let maxCredentialResponseBytes = 256 * 1024
  static let credentialExpirySafetyMargin: TimeInterval = 30
  static let defaultCredentialLifetime: TimeInterval = 240
  /// Maximum age (`38s`, strictly `< 40s`) for a single-use pre-warmed `relaySpaceRead`
  /// service-auth token, matching `PetrelPlatformTransport` and keeping `>20s` skew margin
  /// inside the standard `60s` PDS `exp`.
  static let maxPrewarmedReadAuthAge: TimeInterval = 38
  static let relaySpaceCredentialNSID = "blue.catbird.chat.relaySpaceCredential"
  static let relaySpaceReadNSID = "blue.catbird.chat.relaySpaceRead"
  static let spaceGetBlobNSID = "com.atproto.space.getBlob"
  static let conversationSpaceType = "blue.catbird.labyrinth.conversation"
  static let personalMailboxSpaceType = "blue.catbird.labyrinth.mailbox"

  static let blobResponseLimits = NetworkResponseLimits(
    maximumWireBytes: maxBlobResponseBytes,
    maximumDecodedBytes: maxBlobResponseBytes
  )

  private struct CredentialCacheKey: Hashable, Sendable {
    let accountDID: String
    let spaceURI: String
    let homeDsEndpoint: String
  }

  private struct CachedSpaceCredential: Sendable {
    let jwt: String
    let popKey: P256.Signing.PrivateKey
    let expiresAt: Date
  }

  private struct PrewarmedReadAuthKey: Hashable, Sendable {
    let accountDID: String
    let bareServiceDID: String
  }

  private struct PrewarmedReadAuthSlot: Sendable {
    let token: String
    let mintedAt: Date
  }

  private struct InFlightReadAuthWarm {
    let task: Task<Void, Never>
    var claimed: Bool
  }

  private struct RelaySpaceCredentialRequest: Encodable, Sendable {
    let actorDeviceId: String
    let authorityDid: String
    let space: String
    let delegationToken: String
    let cnfKey: String
  }

  private struct RelaySpaceCredentialResponse: Decodable, Sendable {
    let credential: String
    let expiresAt: String?
  }

  private struct RelaySpaceReadRequest: Encodable, Sendable {
    let actorDeviceId: String
    let targetDid: String
    let nsid: String
    let query: String
    let credential: String
    let spaceAudience: String
    let signatureInput: String
    let signature: String
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "MLSSpaceBlobFetcher")
  private let nowProvider: @Sendable () -> Date
  private let allowInsecureEndpointForTesting: Bool
  private var credentialCache: [CredentialCacheKey: CachedSpaceCredential] = [:]
  private var inFlightCredentials: [CredentialCacheKey: Task<CachedSpaceCredential, Error>] = [:]
  private var prewarmedReadAuth: [PrewarmedReadAuthKey: PrewarmedReadAuthSlot] = [:]
  private var inFlightReadAuthWarms: [PrewarmedReadAuthKey: InFlightReadAuthWarm] = [:]
  private var cacheGeneration: UInt64 = 0

  init(
    nowProvider: @escaping @Sendable () -> Date = { Date() },
    allowInsecureEndpointForTesting: Bool = false
  ) {
    self.nowProvider = nowProvider
    self.allowInsecureEndpointForTesting = allowInsecureEndpointForTesting
  }

  /// Drops all cached Space credentials, cancels in-flight exchanges, and clears pre-warmed
  /// single-use read service-auth tokens (e.g. on account switch or sign-out).
  func invalidateAllCredentials() {
    cacheGeneration &+= 1
    credentialCache.removeAll()
    let credentialTasks = Array(inFlightCredentials.values)
    inFlightCredentials.removeAll()
    prewarmedReadAuth.removeAll()
    let warmTasks = inFlightReadAuthWarms.values.map(\.task)
    inFlightReadAuthWarms.removeAll()
    for task in credentialTasks {
      task.cancel()
    }
    for task in warmTasks {
      task.cancel()
    }
  }

  /// Pre-warms a single-use (`<38s`, atomic pop, zero reuse) `relaySpaceRead` service-auth token
  /// for conversation entry so the first attachment read can skip a PDS `getServiceAuth` round trip.
  func warmReadServiceAuthIfNeeded(
    using client: ATProtoClient,
    authorizedAccountDID: String,
    environment: MLSEnvironment
  ) {
    let transport = Self.makeLiveTransport(client: client, accountDID: authorizedAccountDID)
    warmReadServiceAuthIfNeeded(
      accountDID: authorizedAccountDID,
      environment: environment,
      transport: transport
    )
  }

  /// Pre-warms a single-use `relaySpaceRead` service-auth token using an injectable transport.
  @discardableResult
  func warmReadServiceAuthIfNeeded(
    accountDID: String,
    environment: MLSEnvironment,
    transport: MLSSpaceBlobRelayTransport
  ) -> Task<Void, Never>? {
    let key = PrewarmedReadAuthKey(
      accountDID: accountDID.lowercased(),
      bareServiceDID: environment.bareServiceDID
    )
    let now = nowProvider()
    if let existing = prewarmedReadAuth[key] {
      let age = now.timeIntervalSince(existing.mintedAt)
      if age >= 0, age < Self.maxPrewarmedReadAuthAge {
        return nil
      }
      prewarmedReadAuth.removeValue(forKey: key)
    }
    if let inFlight = inFlightReadAuthWarms[key] {
      return inFlight.task
    }

    let capturedGeneration = cacheGeneration
    let mintStartedAt = now
    let bareServiceDID = environment.bareServiceDID
    let task = Task.detached(priority: .userInitiated) { [weak self] in
      guard !Task.isCancelled else {
        await self?.clearInFlightReadAuthWarm(for: key, generation: capturedGeneration)
        return
      }
      do {
        let token = try await transport.mintServiceAuth(bareServiceDID, Self.relaySpaceReadNSID)
        await self?.finishReadAuthWarm(
          key: key,
          token: token,
          mintStartedAt: mintStartedAt,
          generation: capturedGeneration
        )
      } catch {
        await self?.clearInFlightReadAuthWarm(for: key, generation: capturedGeneration)
      }
    }
    inFlightReadAuthWarms[key] = InFlightReadAuthWarm(task: task, claimed: false)
    return task
  }

  /// Fetches an encrypted Space blob using a live `ATProtoClient`.
  func fetchEncryptedBlob(
    blobId: String,
    using client: ATProtoClient,
    authorizedAccountDID: String,
    actorDeviceId: String?,
    environment: MLSEnvironment
  ) async throws -> (responseCode: Int, data: Data?) {
    let transport = Self.makeLiveTransport(client: client, accountDID: authorizedAccountDID)
    return try await fetchEncryptedBlob(
      blobId: blobId,
      actorDeviceId: actorDeviceId,
      environment: environment,
      transport: transport
    )
  }

  /// Fetches an encrypted Space blob using an injectable transport (used by both live calls and tests).
  func fetchEncryptedBlob(
    blobId: String,
    actorDeviceId: String?,
    environment: MLSEnvironment,
    transport: MLSSpaceBlobRelayTransport
  ) async throws -> (responseCode: Int, data: Data?) {
    let parsed = try MLSSpaceBlobLocator.parse(blobId)

    // Personal mailbox Spaces live on the signed-in user's own PDS.
    if parsed.space.spaceType == Self.personalMailboxSpaceType {
      let (code, data) = try await transport.fetchPersonalMailboxBlob(
        parsed.space,
        parsed.repo,
        parsed.cid
      )
      guard (200..<300).contains(code), let data else {
        return (code, nil)
      }
      try Self.verifyBlobCID(data: data, expected: parsed.cid)
      return (code, data)
    }

    // Conversation Spaces must route through the home DS's D1-private read relay.
    let trimmedDeviceId = actorDeviceId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !trimmedDeviceId.isEmpty else {
      throw MLSSpaceBlobLocatorError.missingDeviceId
    }

    let endpointURL = environment.endpointURL
    try validateRelayEndpoint(endpointURL)

    let accountDID = try await transport.getAccountDID()
    let normalizedAccountDID = accountDID.lowercased()
    let spaceURI = parsed.space.uriString()
    let cacheKey = CredentialCacheKey(
      accountDID: normalizedAccountDID,
      spaceURI: spaceURI,
      homeDsEndpoint: endpointURL.absoluteString
    )
    let readAuthKey = PrewarmedReadAuthKey(
      accountDID: normalizedAccountDID,
      bareServiceDID: environment.bareServiceDID
    )

    let credential: CachedSpaceCredential
    let wasCached: Bool
    let readServiceAuth: String

    if let cached = cachedSpaceCredential(for: cacheKey) {
      credential = cached
      wasCached = true
      readServiceAuth = try await acquireReadServiceAuth(for: readAuthKey, transport: transport)
    } else {
      // Cold-cache path: overlap the coalesced Space credential exchange with this caller's
      // single-use `relaySpaceRead` service-auth acquisition.
      async let credentialTask = acquireSpaceCredential(
        cacheKey: cacheKey,
        space: parsed.space,
        actorDeviceId: trimmedDeviceId,
        environment: environment,
        transport: transport
      )
      async let readAuthTask = acquireReadServiceAuth(
        for: readAuthKey,
        transport: transport
      )
      let (credentialResult, mintedReadAuth) = try await (credentialTask, readAuthTask)
      credential = credentialResult.credential
      wasCached = credentialResult.wasCached
      readServiceAuth = mintedReadAuth
    }

    var response = try await Self.executeRelayBlobRead(
      parsed: parsed,
      actorDeviceId: trimmedDeviceId,
      environment: environment,
      credential: credential,
      serviceAuth: readServiceAuth,
      transport: transport
    )

    // If a cached Space credential was rejected with 401 (expired or rotated), refresh once.
    if response.statusCode == 401 && wasCached {
      Self.logger.info("Cached Space credential rejected with 401 for \(spaceURI, privacy: .private); refreshing once")
      async let refreshedCredentialTask = refreshSpaceCredential(
        cacheKey: cacheKey,
        rejectedJWT: credential.jwt,
        space: parsed.space,
        actorDeviceId: trimmedDeviceId,
        environment: environment,
        transport: transport
      )
      async let retryReadAuthTask = acquireReadServiceAuth(
        for: readAuthKey,
        transport: transport
      )
      let (refreshedCredential, retryReadAuth) = try await (refreshedCredentialTask, retryReadAuthTask)
      response = try await Self.executeRelayBlobRead(
        parsed: parsed,
        actorDeviceId: trimmedDeviceId,
        environment: environment,
        credential: refreshedCredential,
        serviceAuth: retryReadAuth,
        transport: transport
      )
    }

    guard (200..<300).contains(response.statusCode) else {
      Self.logger.warning(
        "relaySpaceRead(getBlob) failed: HTTP \(response.statusCode) space=\(spaceURI, privacy: .private) repo=\(parsed.repo.description, privacy: .private)"
      )
      return (response.statusCode, nil)
    }

    guard response.data.count <= Self.maxBlobResponseBytes else {
      throw MLSSpaceBlobLocatorError.responseTooLarge
    }

    try Self.verifyBlobCID(data: response.data, expected: parsed.cid)
    return (response.statusCode, response.data)
  }

  // MARK: - Single-Use Read Service Auth

  /// Atomically removes and validates the pre-warmed `relaySpaceRead` service-auth token.
  /// Unconditionally clears the slot on first touch so a `jti` can never be returned twice.
  private func popPrewarmedReadAuth(for key: PrewarmedReadAuthKey) -> String? {
    guard let slot = prewarmedReadAuth.removeValue(forKey: key) else {
      return nil
    }
    let age = nowProvider().timeIntervalSince(slot.mintedAt)
    guard !slot.token.isEmpty, age >= 0, age < Self.maxPrewarmedReadAuthAge else {
      return nil
    }
    return slot.token
  }

  private func finishReadAuthWarm(
    key: PrewarmedReadAuthKey,
    token: String,
    mintStartedAt: Date,
    generation: UInt64
  ) {
    guard cacheGeneration == generation else { return }
    inFlightReadAuthWarms.removeValue(forKey: key)
    guard !Task.isCancelled, !token.isEmpty else { return }
    let age = nowProvider().timeIntervalSince(mintStartedAt)
    guard age >= 0, age < Self.maxPrewarmedReadAuthAge else { return }
    if prewarmedReadAuth[key] == nil {
      prewarmedReadAuth[key] = PrewarmedReadAuthSlot(token: token, mintedAt: mintStartedAt)
    }
  }

  private func clearInFlightReadAuthWarm(for key: PrewarmedReadAuthKey, generation: UInt64) {
    guard cacheGeneration == generation else { return }
    inFlightReadAuthWarms.removeValue(forKey: key)
  }

  private func claimInFlightReadAuthWarm(for key: PrewarmedReadAuthKey) -> Task<Void, Never>? {
    guard var inFlight = inFlightReadAuthWarms[key], !inFlight.claimed else {
      return nil
    }
    inFlight.claimed = true
    inFlightReadAuthWarms[key] = inFlight
    return inFlight.task
  }

  private func acquireReadServiceAuth(
    for key: PrewarmedReadAuthKey,
    transport: MLSSpaceBlobRelayTransport
  ) async throws -> String {
    try Task.checkCancellation()
    if let prewarmed = popPrewarmedReadAuth(for: key) {
      return prewarmed
    }
    if let warmTask = claimInFlightReadAuthWarm(for: key) {
      try await Self.awaitWithCallerCancellation(warmTask)
      if let prewarmed = popPrewarmedReadAuth(for: key) {
        return prewarmed
      }
    }
    try Task.checkCancellation()
    return try await transport.mintServiceAuth(key.bareServiceDID, Self.relaySpaceReadNSID)
  }

  // MARK: - Credential Exchange

  private func cachedSpaceCredential(for cacheKey: CredentialCacheKey) -> CachedSpaceCredential? {
    guard let cached = credentialCache[cacheKey] else { return nil }
    if cached.expiresAt.timeIntervalSince(nowProvider()) > Self.credentialExpirySafetyMargin {
      return cached
    }
    credentialCache.removeValue(forKey: cacheKey)
    return nil
  }

  private func acquireSpaceCredential(
    cacheKey: CredentialCacheKey,
    space: SpaceRef,
    actorDeviceId: String,
    environment: MLSEnvironment,
    transport: MLSSpaceBlobRelayTransport
  ) async throws -> (credential: CachedSpaceCredential, wasCached: Bool) {
    if let cached = cachedSpaceCredential(for: cacheKey) {
      return (cached, true)
    }

    let task = getOrStartCredentialExchangeTask(
      cacheKey: cacheKey,
      space: space,
      actorDeviceId: actorDeviceId,
      environment: environment,
      transport: transport
    )
    let credential = try await Self.awaitWithCallerCancellation(task)
    return (credential, false)
  }

  private func refreshSpaceCredential(
    cacheKey: CredentialCacheKey,
    rejectedJWT: String,
    space: SpaceRef,
    actorDeviceId: String,
    environment: MLSEnvironment,
    transport: MLSSpaceBlobRelayTransport
  ) async throws -> CachedSpaceCredential {
    let now = nowProvider()
    if let cached = credentialCache[cacheKey] {
      if cached.jwt != rejectedJWT,
         cached.expiresAt.timeIntervalSince(now) > Self.credentialExpirySafetyMargin
      {
        return cached
      }
      credentialCache.removeValue(forKey: cacheKey)
    }

    let task = getOrStartCredentialExchangeTask(
      cacheKey: cacheKey,
      space: space,
      actorDeviceId: actorDeviceId,
      environment: environment,
      transport: transport
    )
    return try await Self.awaitWithCallerCancellation(task)
  }

  private func getOrStartCredentialExchangeTask(
    cacheKey: CredentialCacheKey,
    space: SpaceRef,
    actorDeviceId: String,
    environment: MLSEnvironment,
    transport: MLSSpaceBlobRelayTransport
  ) -> Task<CachedSpaceCredential, Error> {
    if let existing = inFlightCredentials[cacheKey] {
      return existing
    }

    let capturedGeneration = cacheGeneration
    let nowProvider = self.nowProvider
    let task = Task.detached(priority: .userInitiated) { [weak self] () async throws -> CachedSpaceCredential in
      do {
        let fresh = try await Self.performSpaceCredentialExchange(
          space: space,
          actorDeviceId: actorDeviceId,
          environment: environment,
          transport: transport,
          nowProvider: nowProvider
        )
        guard let self else {
          throw CancellationError()
        }
        try await self.recordCredentialExchangeSuccess(
          fresh,
          for: cacheKey,
          generation: capturedGeneration
        )
        return fresh
      } catch {
        await self?.recordCredentialExchangeFailure(
          for: cacheKey,
          generation: capturedGeneration
        )
        throw error
      }
    }
    inFlightCredentials[cacheKey] = task
    return task
  }

  private func recordCredentialExchangeSuccess(
    _ credential: CachedSpaceCredential,
    for cacheKey: CredentialCacheKey,
    generation: UInt64
  ) throws {
    guard cacheGeneration == generation else {
      throw CancellationError()
    }
    inFlightCredentials.removeValue(forKey: cacheKey)
    guard !Task.isCancelled else {
      throw CancellationError()
    }
    credentialCache[cacheKey] = credential
  }

  private func recordCredentialExchangeFailure(
    for cacheKey: CredentialCacheKey,
    generation: UInt64
  ) {
    guard cacheGeneration == generation else { return }
    inFlightCredentials.removeValue(forKey: cacheKey)
  }

  private static func performSpaceCredentialExchange(
    space: SpaceRef,
    actorDeviceId: String,
    environment: MLSEnvironment,
    transport: MLSSpaceBlobRelayTransport,
    nowProvider: @Sendable () -> Date
  ) async throws -> CachedSpaceCredential {
    try Task.checkCancellation()
    let now = nowProvider()

    async let delegationTokenTask = transport.getDelegationToken(space)
    async let serviceAuthTask = transport.mintServiceAuth(
      environment.bareServiceDID,
      Self.relaySpaceCredentialNSID
    )
    let popKey = P256.Signing.PrivateKey()
    let cnfKey = P256DIDKey(publicKey: popKey.publicKey).value
    let (delegationToken, serviceAuth) = try await (delegationTokenTask, serviceAuthTask)

    try Task.checkCancellation()

    let requestURL = try makeEndpointURL(
      base: environment.endpointURL,
      path: "/xrpc/\(Self.relaySpaceCredentialNSID)"
    )
    let payload = RelaySpaceCredentialRequest(
      actorDeviceId: actorDeviceId,
      authorityDid: space.spaceDID,
      space: space.uriString(),
      delegationToken: delegationToken,
      cnfKey: cnfKey
    )
    var request = URLRequest(url: requestURL)
    request.httpMethod = "POST"
    request.httpBody = try JSONEncoder().encode(payload)
    request.timeoutInterval = 20
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Bearer \(serviceAuth)", forHTTPHeaderField: "Authorization")

    let response = try await transport.performRelayRequest(request, Self.maxCredentialResponseBytes)
    guard (200..<300).contains(response.statusCode) else {
      logger.error("relaySpaceCredential failed with HTTP \(response.statusCode) for \(space.uriString(), privacy: .private)")
      throw MLSSpaceBlobLocatorError.credentialExchangeFailed(response.statusCode)
    }

    let decoded = try JSONDecoder().decode(RelaySpaceCredentialResponse.self, from: response.data)
    guard !decoded.credential.isEmpty else {
      throw MLSSpaceBlobLocatorError.credentialExchangeFailed(response.statusCode)
    }

    let expiresAt = Self.resolveCredentialExpiry(
      expiresAtString: decoded.expiresAt,
      jwt: decoded.credential,
      fallbackNow: now
    )
    return CachedSpaceCredential(
      jwt: decoded.credential,
      popKey: popKey,
      expiresAt: expiresAt
    )
  }

  // MARK: - Caller Cancellation Isolation

  private final class CancellationWaiter<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var pendingResult: Result<Value, Error>?
    private var hasResumed = false

    func setContinuation(_ continuation: CheckedContinuation<Value, Error>) {
      let immediateResult: Result<Value, Error>? = lock.withLock {
        if hasResumed {
          return nil
        }
        if let pending = pendingResult {
          pendingResult = nil
          hasResumed = true
          return pending
        }
        self.continuation = continuation
        return nil
      }
      if let immediateResult {
        continuation.resume(with: immediateResult)
      }
    }

    func resume(with result: Result<Value, Error>) {
      let cont: CheckedContinuation<Value, Error>? = lock.withLock {
        if hasResumed {
          return nil
        }
        if let existing = continuation {
          continuation = nil
          hasResumed = true
          return existing
        }
        if pendingResult == nil {
          pendingResult = result
        }
        return nil
      }
      cont?.resume(with: result)
    }
  }

  /// Awaits a shared `Task` while observing only the caller's own task cancellation.
  /// If the caller cancels, it throws `CancellationError` immediately without cancelling `sharedTask`.
  private static func awaitWithCallerCancellation<Value: Sendable>(
    _ sharedTask: Task<Value, Error>
  ) async throws -> Value {
    try Task.checkCancellation()
    let waiter = CancellationWaiter<Value>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        waiter.setContinuation(continuation)
        Task {
          do {
            let value = try await sharedTask.value
            waiter.resume(with: .success(value))
          } catch {
            waiter.resume(with: .failure(error))
          }
        }
      }
    } onCancel: {
      waiter.resume(with: .failure(CancellationError()))
    }
  }

  private static func awaitWithCallerCancellation(
    _ sharedTask: Task<Void, Never>
  ) async throws {
    try Task.checkCancellation()
    let waiter = CancellationWaiter<Bool>()
    _ = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        waiter.setContinuation(continuation)
        Task {
          await sharedTask.value
          waiter.resume(with: .success(true))
        }
      }
    } onCancel: {
      waiter.resume(with: .failure(CancellationError()))
    }
  }

  // MARK: - Relayed Blob Read

  private static func executeRelayBlobRead(
    parsed: (space: SpaceRef, repo: DID, cid: CID),
    actorDeviceId: String,
    environment: MLSEnvironment,
    credential: CachedSpaceCredential,
    serviceAuth: String,
    transport: MLSSpaceBlobRelayTransport
  ) async throws -> MLSSpaceBlobRelayTransport.HTTPResponse {
    let audience = parsed.repo.description
    let signedHeaders = try Self.signSpaceCredentialPoP(
      credentialJWT: credential.jwt,
      popKey: credential.popKey,
      audience: audience
    )
    let query = Self.encodeGetBlobQuery(
      cid: parsed.cid.string,
      repo: audience,
      space: parsed.space.uriString()
    )

    let requestURL = try makeEndpointURL(
      base: environment.endpointURL,
      path: "/xrpc/\(Self.relaySpaceReadNSID)"
    )

    let payload = RelaySpaceReadRequest(
      actorDeviceId: actorDeviceId,
      targetDid: audience,
      nsid: Self.spaceGetBlobNSID,
      query: query,
      credential: credential.jwt,
      spaceAudience: audience,
      signatureInput: signedHeaders.signatureInput,
      signature: signedHeaders.signature
    )
    var request = URLRequest(url: requestURL)
    request.httpMethod = "POST"
    request.httpBody = try JSONEncoder().encode(payload)
    request.timeoutInterval = 30
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("*/*", forHTTPHeaderField: "Accept")
    request.setValue("Bearer \(serviceAuth)", forHTTPHeaderField: "Authorization")

    return try await transport.performRelayRequest(request, Self.maxBlobResponseBytes)
  }

  // MARK: - Pure Protocol Helpers

  struct SignedSpacePoPHeaders: Sendable, Equatable {
    let signatureInput: String
    let signature: String
  }

  /// Signs RFC 9421 Proof-of-Possession headers matching Petrel `SpaceHTTPSignature`
  /// and `mls-ds` `relaySpaceRead` verification.
  static func signSpaceCredentialPoP(
    credentialJWT: String,
    popKey: P256.Signing.PrivateKey,
    audience: String
  ) throws -> SignedSpacePoPHeaders {
    guard DID.isValidDID(audience),
          !credentialJWT.isEmpty,
          !credentialJWT.contains("\r"),
          !credentialJWT.contains("\n")
    else {
      throw MLSSpaceBlobLocatorError.invalidLocator("Invalid Space credential PoP context")
    }
    let label = "atproto-space-credential"
    let params = #"("authorization" "atproto-space-audience");tag="atproto-space-credential""#
    let authorization = "Atproto-Space-Credential \(credentialJWT)"
    let signatureBase =
      #""authorization": "# + authorization + "\n"
      + #""atproto-space-audience": "# + audience + "\n"
      + #""@signature-params": "# + params
    let signatureBytes = try P256WireSignature.sign(Data(signatureBase.utf8), using: popKey)
    return SignedSpacePoPHeaders(
      signatureInput: "\(label)=\(params)",
      signature: "\(label)=:\(signatureBytes.base64EncodedString()):"
    )
  }

  /// Percent-encodes `cid`, `repo`, and `space` query parameters using RFC 3986 unreserved characters.
  static func encodeGetBlobQuery(cid: String, repo: String, space: String) -> String {
    "cid=\(percentEncodeQueryValue(cid))&repo=\(percentEncodeQueryValue(repo))&space=\(percentEncodeQueryValue(space))"
  }

  private static let rfc3986Unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
  )

  private static func percentEncodeQueryValue(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? value
  }

  static func verifyBlobCID(data: Data, expected: CID) throws {
    let actual = CID.fromBlob(data)
    guard actual == expected else {
      throw MLSSpaceBlobLocatorError.cidMismatch(expected: expected.string, actual: actual.string)
    }
  }

  static func resolveCredentialExpiry(
    expiresAtString: String?,
    jwt: String,
    fallbackNow: Date
  ) -> Date {
    if let expiresAtString, !expiresAtString.isEmpty {
      let fractional = ISO8601DateFormatter()
      fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      if let date = fractional.date(from: expiresAtString) {
        return date
      }
      let whole = ISO8601DateFormatter()
      whole.formatOptions = [.withInternetDateTime]
      if let date = whole.date(from: expiresAtString) {
        return date
      }
    }

    let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
    if parts.count == 3 {
      var base64 = String(parts[1])
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
      while base64.count % 4 != 0 {
        base64 += "="
      }
      if let payloadData = Data(base64Encoded: base64),
         let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
         let exp = json["exp"] as? TimeInterval
      {
        return Date(timeIntervalSince1970: exp)
      }
    }

    return fallbackNow.addingTimeInterval(defaultCredentialLifetime)
  }

  private func validateRelayEndpoint(_ url: URL) throws {
    guard let host = url.host, !host.isEmpty else {
      throw MLSSpaceBlobLocatorError.invalidEndpoint(url.absoluteString)
    }
    if allowInsecureEndpointForTesting {
      guard url.scheme == "https" || url.scheme == "http" else {
        throw MLSSpaceBlobLocatorError.invalidEndpoint(url.absoluteString)
      }
      return
    }
    guard url.scheme == "https" else {
      throw MLSSpaceBlobLocatorError.invalidEndpoint(url.absoluteString)
    }
  }

  private static func makeEndpointURL(base: URL, path: String) throws -> URL {
    var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
    components?.path = path
    components?.query = nil
    components?.fragment = nil
    guard let url = components?.url else {
      throw MLSSpaceBlobLocatorError.invalidEndpoint(base.absoluteString)
    }
    return url
  }

  // MARK: - Live Transport

  private static func makeLiveTransport(client: ATProtoClient, accountDID: String) -> MLSSpaceBlobRelayTransport {
    let requireAccount: @Sendable () async throws -> String = {
      guard try await client.getDid() == accountDID else {
        throw MLSSpaceBlobLocatorError.unauthorizedSpace
      }
      return accountDID
    }
    return MLSSpaceBlobRelayTransport(
      getAccountDID: requireAccount,
      getDelegationToken: { space in
        _ = try await requireAccount()
        let (code, output) = try await client.com.atproto.space.getDelegationToken(
          input: ComAtprotoSpaceGetDelegationToken.Parameters(space: space)
        )
        guard (200..<300).contains(code), let token = output?.token, !token.isEmpty else {
          throw MLSSpaceBlobLocatorError.delegationTokenFailed(code)
        }
        return token
      },
      mintServiceAuth: { aud, lxm in
        _ = try await requireAccount()
        let (code, output) = try await client.com.atproto.server.getServiceAuth(
          input: .init(
            aud: aud,
            exp: nil,
            lxm: try NSID(nsidString: lxm)
          )
        )
        guard (200..<300).contains(code), let token = output?.token, !token.isEmpty else {
          throw MLSSpaceBlobLocatorError.serviceAuthFailed(lxm: lxm, statusCode: code)
        }
        return token
      },
      performRelayRequest: { request, maxBytes in
        try await performBoundedRequest(request, maxBytes: maxBytes)
      },
      fetchPersonalMailboxBlob: { space, repo, cid in
        _ = try await requireAccount()
        return try await NetworkService.withResponseLimits(Self.blobResponseLimits) {
          let (code, output) = try await client.com.atproto.space.getBlob(
            input: ComAtprotoSpaceGetBlob.Parameters(
              space: space,
              repo: repo,
              cid: CIDString(cid)
            )
          )
          return (code, output?.data)
        }
      }
    )
  }

  private static func performBoundedRequest(
    _ request: URLRequest,
    maxBytes: Int
  ) async throws -> MLSSpaceBlobRelayTransport.HTTPResponse {
    try await BoundedRelayHTTPClient.shared.perform(request, maxBytes: maxBytes)
  }
}

/// Chunked, redirect-blocking ephemeral `URLSession` client that enforces a strict
/// maximum response byte cap without per-byte async iteration overhead.
private final class BoundedRelayHTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  static let shared = BoundedRelayHTTPClient()

  private final class TaskState {
    let maxBytes: Int
    var response: HTTPURLResponse?
    var data = Data()
    var failure: Error?
    var continuation: CheckedContinuation<MLSSpaceBlobRelayTransport.HTTPResponse, Error>?

    init(maxBytes: Int) {
      self.maxBytes = maxBytes
    }
  }

  private let lock = NSLock()
  private var states: [Int: TaskState] = [:]
  private var session: URLSession!

  private override init() {
    super.init()
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
  }

  func perform(
    _ request: URLRequest,
    maxBytes: Int
  ) async throws -> MLSSpaceBlobRelayTransport.HTTPResponse {
    let task = session.dataTask(with: request)
    let taskId = task.taskIdentifier
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let state = TaskState(maxBytes: maxBytes)
        state.continuation = continuation
        lock.withLock {
          states[taskId] = state
        }
        task.resume()
        if Task.isCancelled {
          task.cancel()
        }
      }
    } onCancel: {
      task.cancel()
    }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    lock.withLock {
      states[task.taskIdentifier]?.failure = MLSSpaceBlobLocatorError.unexpectedRedirect(response.statusCode)
    }
    completionHandler(nil)
    task.cancel()
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      lock.withLock {
        states[dataTask.taskIdentifier]?.failure = URLError(.badServerResponse)
      }
      completionHandler(.cancel)
      return
    }
    if (300..<400).contains(http.statusCode) {
      lock.withLock {
        states[dataTask.taskIdentifier]?.failure = MLSSpaceBlobLocatorError.unexpectedRedirect(http.statusCode)
      }
      completionHandler(.cancel)
      return
    }
    let tooLarge: Bool = lock.withLock {
      guard let state = states[dataTask.taskIdentifier] else { return false }
      state.response = http
      if http.expectedContentLength > Int64(state.maxBytes) {
        state.failure = MLSSpaceBlobLocatorError.responseTooLarge
        return true
      }
      if http.expectedContentLength > 0 {
        state.data.reserveCapacity(min(Int(http.expectedContentLength), state.maxBytes))
      }
      return false
    }
    completionHandler(tooLarge ? .cancel : .allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let exceeded: Bool = lock.withLock {
      guard let state = states[dataTask.taskIdentifier] else { return false }
      if state.data.count + data.count > state.maxBytes {
        state.failure = MLSSpaceBlobLocatorError.responseTooLarge
        return true
      }
      state.data.append(data)
      return false
    }
    if exceeded {
      dataTask.cancel()
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let finished: (CheckedContinuation<MLSSpaceBlobRelayTransport.HTTPResponse, Error>?, Result<MLSSpaceBlobRelayTransport.HTTPResponse, Error>) = lock.withLock {
      guard let state = states.removeValue(forKey: task.taskIdentifier) else {
        return (nil, .failure(URLError(.unknown)))
      }
      let cont = state.continuation
      state.continuation = nil
      if let failure = state.failure {
        return (cont, .failure(failure))
      }
      if let error {
        return (cont, .failure(error))
      }
      guard let http = state.response else {
        return (cont, .failure(URLError(.badServerResponse)))
      }
      return (cont, .success(MLSSpaceBlobRelayTransport.HTTPResponse(statusCode: http.statusCode, data: state.data)))
    }
    if let continuation = finished.0 {
      continuation.resume(with: finished.1)
    }
  }
}
