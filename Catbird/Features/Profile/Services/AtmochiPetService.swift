import Foundation
import OSLog
import Petrel

// MARK: - Verified Profile Pet Model

struct VerifiedAtmochiPet: Equatable, Sendable {
  let ownerDID: String
  let uri: String
  let recordCID: String?
  let name: String
  let form: AtmochiForm
  let color: AtmochiColor?
  let spriteDescriptor: AtmochiSpriteSheetDescriptor?
  let decodedSprite: AtmochiDecodedSprite?

  var spriteCID: String? { decodedSprite?.cid }

  var animationSpeedMs: Int {
    spriteDescriptor?.animationSpeedMs ?? AtmochiConstants.defaultAnimationSpeedMs
  }
}

enum AtmochiLookupOutcome: Equatable, Sendable {
  case present(VerifiedAtmochiPet)
  case notFound
  case invalid(AtmochiValidationError)
}

// MARK: - Bounded In-Memory LRU Store

private struct AtmochiLRUCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
  private let capacity: Int
  private var entries: [Key: Value] = [:]
  private var accessOrder: [Key] = []

  init(capacity: Int) {
    self.capacity = max(1, capacity)
  }

  mutating func get(_ key: Key) -> Value? {
    guard let value = entries[key] else { return nil }
    touch(key)
    return value
  }

  func peek(_ key: Key) -> Value? {
    entries[key]
  }

  mutating func set(_ value: Value, for key: Key) {
    entries[key] = value
    touch(key)
    while accessOrder.count > capacity {
      entries.removeValue(forKey: accessOrder.removeFirst())
    }
  }

  mutating func touch(_ key: Key) {
    guard entries[key] != nil else { return }
    accessOrder.removeAll { $0 == key }
    accessOrder.append(key)
  }

  mutating func remove(_ key: Key) {
    entries.removeValue(forKey: key)
    accessOrder.removeAll { $0 == key }
  }

  mutating func removeAll() {
    entries.removeAll()
    accessOrder.removeAll()
  }
}

private actor AtmochiFallbackIdentityClientBox {
  private var cached: ATProtoClient?

  func resolve(did: String, provided: ATProtoClient?) async throws -> URL {
    if let provided { return try await provided.resolveDIDToPDSURL(did: did) }
    if let cached { return try await cached.resolveDIDToPDSURL(did: did) }
    let created = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    cached = created
    return try await created.resolveDIDToPDSURL(did: did)
  }
}

// MARK: - Read-Only Atmochi Pet Service

actor AtmochiPetService {
  typealias PDSResolver = @Sendable (_ did: String, _ client: ATProtoClient?) async throws -> URL

  static let shared = AtmochiPetService(
    diskStorage: TileBlobDiskCache(
      directory: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)
        .first?
        .appendingPathComponent("AtmochiSpriteCache", isDirectory: true)
    )
  )

  private struct CachedOwnerRecord: Sendable {
    let recordCID: String?
    let pet: VerifiedAtmochiPet
  }

  private enum RecordStepResult {
    case record(VerifiedAtmochiRecord)
    case outcome(AtmochiLookupOutcome)
  }

  private static let fallbackIdentityBox = AtmochiFallbackIdentityClientBox()

  private let logger = Logger(subsystem: "blue.catbird", category: "AtmochiPetService")
  private let resolvePDS: PDSResolver
  private let fetcher: HardenedURLFetcher
  private let limits: AtmochiValidationLimits
  private let diskStorage: (any TileBlobDiskStoring)?

  private var ownerCache: AtmochiLRUCache<String, CachedOwnerRecord>
  private var spriteCache: AtmochiLRUCache<String, AtmochiDecodedSprite>

  init(
    resolvePDS: PDSResolver? = nil,
    fetcher: HardenedURLFetcher = .shared,
    limits: AtmochiValidationLimits = .init(),
    diskStorage: (any TileBlobDiskStoring)? = nil,
    maxCachedOwners: Int = 128,
    maxCachedSprites: Int = 64
  ) {
    self.resolvePDS =
      resolvePDS ?? { did, client in
        try await AtmochiPetService.fallbackIdentityBox.resolve(did: did, provided: client)
      }
    self.fetcher = fetcher
    self.limits = limits
    self.diskStorage = diskStorage
    self.ownerCache = AtmochiLRUCache(capacity: maxCachedOwners)
    self.spriteCache = AtmochiLRUCache(capacity: maxCachedSprites)
  }

  func cachedPet(for ownerDID: String) -> VerifiedAtmochiPet? {
    ownerCache.get(ownerDID)?.pet
  }

  func cachedSprite(forCID cid: String) -> AtmochiDecodedSprite? {
    spriteCache.get(cid)
  }

  func clearCache() async {
    ownerCache.removeAll()
    spriteCache.removeAll()
    await diskStorage?.clear()
  }

  func refreshPet(for ownerDID: String, client: ATProtoClient?) async throws -> AtmochiLookupOutcome {
    try Task.checkCancellation()
    guard (try? DID(didString: ownerDID)) != nil else {
      ownerCache.remove(ownerDID)
      return .invalid(.invalidOwnerDID)
    }

    let pdsURL = try await resolveValidatedPDS(for: ownerDID, client: client)
    try Task.checkCancellation()

    switch try await fetchVerifiedRecord(ownerDID: ownerDID, pdsURL: pdsURL) {
    case .outcome(let terminal):
      return terminal
    case .record(let verifiedRecord):
      return try await materializePet(verifiedRecord, ownerDID: ownerDID, pdsURL: pdsURL)
    }
  }

  private func fetchVerifiedRecord(ownerDID: String, pdsURL: URL) async throws -> RecordStepResult {
    let recordURL: URL
    do {
      recordURL = try AtmochiEndpointBuilder.getRecordURL(pdsURL: pdsURL, ownerDID: ownerDID)
    } catch let error as AtmochiValidationError {
      ownerCache.remove(ownerDID)
      return .outcome(.invalid(error))
    }

    let recordData: Data
    do {
      let policy = AtmochiEndpointBuilder.recordFetchPolicy(maxRecordBytes: limits.maxRecordBytes)
      recordData = try await fetcher.fetch(recordURL, policy: policy).data
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as HardenedFetchError {
      return .outcome(handleRecordFetchError(error, ownerDID: ownerDID))
    }

    try Task.checkCancellation()
    do {
      let verified = try AtmochiRecordValidator.validate(
        data: recordData,
        expectedOwnerDID: ownerDID,
        limits: limits
      )
      return .record(verified)
    } catch let validationError as AtmochiValidationError {
      ownerCache.remove(ownerDID)
      return .outcome(.invalid(validationError))
    }
  }

  private func materializePet(
    _ verifiedRecord: VerifiedAtmochiRecord,
    ownerDID: String,
    pdsURL: URL
  ) async throws -> AtmochiLookupOutcome {
    if let recordCID = verifiedRecord.recordCID,
      let cached = ownerCache.peek(ownerDID),
      cached.recordCID == recordCID,
      cached.pet.spriteDescriptor == verifiedRecord.spriteDescriptor
    {
      ownerCache.touch(ownerDID)
      if let spriteCID = cached.pet.spriteCID { spriteCache.touch(spriteCID) }
      return .present(cached.pet)
    }

    let decodedSprite: AtmochiDecodedSprite?
    if let descriptor = verifiedRecord.spriteDescriptor {
      do {
        decodedSprite = try await resolveSprite(descriptor: descriptor, ownerDID: ownerDID, pdsURL: pdsURL)
      } catch is CancellationError {
        throw CancellationError()
      } catch let validationError as AtmochiValidationError {
        ownerCache.remove(ownerDID)
        return .invalid(validationError)
      } catch {
        logger.debug("Atmochi sprite fetch failed: \(error.localizedDescription)")
        throw error
      }
    } else {
      decodedSprite = nil
    }

    try Task.checkCancellation()
    let verifiedPet = VerifiedAtmochiPet(
      ownerDID: verifiedRecord.ownerDID,
      uri: verifiedRecord.uri,
      recordCID: verifiedRecord.recordCID,
      name: verifiedRecord.name,
      form: verifiedRecord.form,
      color: verifiedRecord.color,
      spriteDescriptor: verifiedRecord.spriteDescriptor,
      decodedSprite: decodedSprite
    )
    ownerCache.set(CachedOwnerRecord(recordCID: verifiedRecord.recordCID, pet: verifiedPet), for: ownerDID)
    return .present(verifiedPet)
  }

  private func resolveValidatedPDS(for ownerDID: String, client: ATProtoClient?) async throws -> URL {
    let resolved: URL
    do {
      resolved = try await resolvePDS(ownerDID, client)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as IdentityError {
      if Self.isDefinitiveIdentityError(error) { ownerCache.remove(ownerDID) }
      throw error
    }
    guard AtmochiEndpointBuilder.validatedHTTPSBaseComponents(for: resolved) != nil else {
      ownerCache.remove(ownerDID)
      throw AtmochiValidationError.unsafePDSURL
    }
    return resolved
  }

  private static func isDefinitiveIdentityError(_ error: IdentityError) -> Bool {
    switch error {
    case .didNotFound, .didTombstoned, .invalidDIDSyntax, .unsupportedDIDMethod,
      .invalidServiceEndpoint, .blockedByNetworkPolicy, .missingService:
      return true
    default:
      return false
    }
  }

  private func handleRecordFetchError(_ error: HardenedFetchError, ownerDID: String) -> AtmochiLookupOutcome {
    switch error {
    case .httpStatus(400), .httpStatus(404):
      ownerCache.remove(ownerDID)
      return .notFound
    case .tooLarge(let limit):
      ownerCache.remove(ownerDID)
      return .invalid(.oversizedRecord(limit: limit))
    case .rejected, .tooManyRedirects:
      ownerCache.remove(ownerDID)
      return .invalid(.unsafePDSURL)
    case .unsupportedContent:
      ownerCache.remove(ownerDID)
      return .invalid(.malformedRecordJSON)
    case .httpStatus, .timedOut, .network:
      return ownerCache.peek(ownerDID).map { .present($0.pet) } ?? .notFound
    }
  }

  private func resolveSprite(
    descriptor: AtmochiSpriteSheetDescriptor,
    ownerDID: String,
    pdsURL: URL
  ) async throws -> AtmochiDecodedSprite {
    let cid = descriptor.blobCID
    let maxBytes = min(limits.maxSpritePNGBytes, AtmochiConstants.lexiconMaxBlobBytes)

    if let cached = cachedMemorySprite(for: descriptor, maxBytes: maxBytes) { return cached }
    if let diskDecoded = try await readValidatedDiskSprite(for: descriptor) { return diskDecoded }

    let blobURL = try AtmochiEndpointBuilder.getBlobURL(pdsURL: pdsURL, ownerDID: ownerDID, cid: cid)
    let fetchedData = try await downloadSpriteData(from: blobURL, maxBytes: maxBytes)
    try Task.checkCancellation()

    let decoded = try AtmochiSpriteValidator.validateAndDecode(
      pngData: fetchedData,
      descriptor: descriptor,
      limits: limits
    )
    spriteCache.set(decoded, for: cid)
    await diskStorage?.write(fetchedData, cid: cid)
    return decoded
  }

  private func cachedMemorySprite(
    for descriptor: AtmochiSpriteSheetDescriptor,
    maxBytes: Int
  ) -> AtmochiDecodedSprite? {
    let cid = descriptor.blobCID
    guard let inMemory = spriteCache.peek(cid) else { return nil }
    if inMemory.pngData.count == descriptor.declaredSize, inMemory.pngData.count <= maxBytes {
      spriteCache.touch(cid)
      return inMemory
    }
    spriteCache.remove(cid)
    return nil
  }

  private func readValidatedDiskSprite(
    for descriptor: AtmochiSpriteSheetDescriptor
  ) async throws -> AtmochiDecodedSprite? {
    let cid = descriptor.blobCID
    guard let diskData = await diskStorage?.read(cid: cid) else { return nil }
    try Task.checkCancellation()
    if let validated = try? AtmochiSpriteValidator.validateAndDecode(
      pngData: diskData,
      descriptor: descriptor,
      limits: limits
    ) {
      spriteCache.set(validated, for: cid)
      return validated
    }
    await diskStorage?.remove(cid: cid)
    return nil
  }

  private func downloadSpriteData(from blobURL: URL, maxBytes: Int) async throws -> Data {
    do {
      let policy = AtmochiEndpointBuilder.blobFetchPolicy(maxSpritePNGBytes: maxBytes)
      return try await fetcher.fetch(blobURL, policy: policy).data
    } catch is CancellationError {
      throw CancellationError()
    } catch let fetchError as HardenedFetchError {
      throw AtmochiEndpointBuilder.mapBlobFetchError(fetchError)
    }
  }
}
