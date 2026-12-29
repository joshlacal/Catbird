//
//  ATProtoRecordInspectorService.swift
//  Catbird
//
//  100% native Petrel record & DID document resolution service for
//  `ATProtoRecordInspectorSheet`. Resolves author DID documents via Petrel's
//  `IdentityResolver` and queries the hosting PDS directly with an unauthenticated
//  `ATProtoClient` (`com.atproto.repo.getRecord` + `com.atproto.repo.describeRepo`).
//

import Foundation
import OSLog
import Petrel

// MARK: - Inspected Payloads

/// Full envelope + structured/raw payload for a single ATProto record.
struct ATProtoInspectedRecord: Sendable {
  let resolvedURI: ATProtocolURI
  let collection: String
  let rkey: String
  let authorDID: String
  let authorHandle: String?
  let handleVerified: Bool?
  let liveCID: String?
  let pinnedCID: String?
  let pdsEndpoint: URL?
  let collections: [String]
  let rawData: ATProtoData
  let prettyJSON: String
  let treeNodes: [ATProtoRecordTreeNode]
  let postText: String?
  let viaClient: String?
  let extensionFieldKeys: [String]

  var hasCIDMismatch: Bool {
    guard let pinnedCID, !pinnedCID.isEmpty,
      let liveCID, !liveCID.isEmpty
    else {
      return false
    }
    return pinnedCID != liveCID
  }
}

/// Full envelope + structured/raw payload for a DID document and repository metadata.
struct ATProtoInspectedDIDDocument: Sendable {
  let did: String
  let handle: String?
  let handleVerified: Bool?
  let pdsEndpoint: URL?
  let document: DIDDocument
  let collections: [String]
  let prettyJSON: String
  let treeNodes: [ATProtoRecordTreeNode]
}

enum ATProtoRecordInspectorError: LocalizedError, Sendable {
  case missingCollectionOrRecordKey
  case invalidRecordIdentifier(String)
  case recordNotFound
  case unavailable

  var errorDescription: String? {
    switch self {
    case .missingCollectionOrRecordKey:
      return String(
        localized: "This AT-URI does not identify a specific collection and record key.",
        comment: "Error when an AT-URI passed to the record inspector lacks collection or rkey."
      )
    case .invalidRecordIdentifier(let detail):
      return String(
        localized: "Invalid ATProto identifier: \(detail)",
        comment: "Error when parsing an ATProto authority, collection, or rkey fails."
      )
    case .recordNotFound:
      return String(
        localized: "Record not found on the author’s Personal Data Server.",
        comment: "Error when com.atproto.repo.getRecord returns RecordNotFound or empty output."
      )
    case .unavailable:
      return String(
        localized: "Couldn’t fetch this record from the Personal Data Server. Try again.",
        comment: "Generic error when fetching an ATProto record or DID document fails."
      )
    }
  }
}

// MARK: - Service

/// Fetches canonical ATProto records and DID documents strictly through Petrel.
actor ATProtoRecordInspectorService {
  static let shared = ATProtoRecordInspectorService()

  private let logger = Logger(subsystem: "blue.catbird", category: "ATProtoRecordInspector")
  private let identityResolver = IdentityResolver()
  private var pdsClients: [URL: ATProtoClient] = [:]

  /// Resolves the author's DID + PDS and fetches `getRecord` + `describeRepo` via Petrel.
  func fetchRecord(
    uri: ATProtocolURI,
    pinnedCID: String? = nil,
    fallbackLiveCID: String? = nil,
    authenticatedClient: ATProtoClient?
  ) async throws -> ATProtoInspectedRecord {
    let coords = try parseRecordCoordinates(uri: uri)
    let identity = await resolveIdentityBestEffort(
      authority: uri.authority,
      authenticatedClient: authenticatedClient
    )
    let resolvedDID = identity?.did.didString() ?? uri.authority
    let queryClient = await clientForRepository(
      pdsURL: identity?.pdsEndpoint,
      authenticatedClient: authenticatedClient
    )
    let repoIdentifier = try parseRepoIdentifier(resolvedDID)

    async let recordOutputTask = fetchRecordOutput(
      params: ComAtprotoRepoGetRecord.Parameters(
        repo: repoIdentifier,
        collection: coords.collectionNSID,
        rkey: coords.recordKey
      ),
      primaryClient: queryClient,
      fallbackClient: authenticatedClient
    )
    async let describeTask = fetchDescribeRepo(repo: repoIdentifier, client: queryClient)

    guard let recordOutput = try await recordOutputTask else {
      throw ATProtoRecordInspectorError.recordNotFound
    }
    let assembly = RecordAssembly(
      output: recordOutput,
      description: await describeTask,
      identity: identity,
      resolvedDID: resolvedDID,
      coords: coords,
      pinnedCID: pinnedCID,
      fallbackLiveCID: fallbackLiveCID
    )
    return try buildInspectedRecord(assembly)
  }

  /// Resolves a `did:plc:`/`did:web:` DID or handle into its `DIDDocument` and repo summary.
  func fetchDIDDocument(
    identifier: String,
    authenticatedClient: ATProtoClient?
  ) async throws -> ATProtoInspectedDIDDocument {
    let resolved = try await resolveIdentityStrict(
      identifier: identifier,
      authenticatedClient: authenticatedClient
    )
    let didString = resolved.did.didString()
    let queryClient = await clientForRepository(
      pdsURL: resolved.pdsEndpoint,
      authenticatedClient: authenticatedClient
    )
    let repoDescription: ComAtprotoRepoDescribeRepo.Output?
    if let repoID = try? ATIdentifier(string: didString) {
      repoDescription = await fetchDescribeRepo(repo: repoID, client: queryClient)
    } else {
      repoDescription = nil
    }

    let document = repoDescription?.didDoc ?? resolved.document
    let documentData = encodeDIDDocumentToData(document)
    let handleDisplay =
      repoDescription?.handle.description
      ?? (resolved.isHandleVerified ? resolved.handle.description : resolved.claimedHandle?.description)

    return ATProtoInspectedDIDDocument(
      did: didString,
      handle: handleDisplay,
      handleVerified: repoDescription?.handleIsCorrect ?? resolved.isHandleVerified,
      pdsEndpoint: resolved.pdsEndpoint ?? document.pdsEndpoint,
      document: document,
      collections: repoDescription?.collections.map(\.description) ?? [],
      prettyJSON: ATProtoRecordTreeBuilder.prettyJSON(from: documentData),
      treeNodes: ATProtoRecordTreeBuilder.buildNodes(from: documentData)
    )
  }
}

// MARK: - Resolution & Assembly Helpers

extension ATProtoRecordInspectorService {
  private struct RecordCoordinates {
    let collectionString: String
    let rkeyString: String
    let collectionNSID: NSID
    let recordKey: RecordKey
  }

  private struct RecordAssembly {
    let output: ComAtprotoRepoGetRecord.Output
    let description: ComAtprotoRepoDescribeRepo.Output?
    let identity: ResolvedIdentity?
    let resolvedDID: String
    let coords: RecordCoordinates
    let pinnedCID: String?
    let fallbackLiveCID: String?
  }

  private func parseRecordCoordinates(uri: ATProtocolURI) throws -> RecordCoordinates {
    guard let collectionString = uri.collection, !collectionString.isEmpty,
      let rkeyString = uri.recordKey, !rkeyString.isEmpty
    else {
      throw ATProtoRecordInspectorError.missingCollectionOrRecordKey
    }
    guard let collectionNSID = try? NSID(nsidString: collectionString) else {
      throw ATProtoRecordInspectorError.invalidRecordIdentifier(collectionString)
    }
    guard let recordKey = try? RecordKey(keyString: rkeyString) else {
      throw ATProtoRecordInspectorError.invalidRecordIdentifier(rkeyString)
    }
    return RecordCoordinates(
      collectionString: collectionString,
      rkeyString: rkeyString,
      collectionNSID: collectionNSID,
      recordKey: recordKey
    )
  }

  private func parseRepoIdentifier(_ resolvedDID: String) throws -> ATIdentifier {
    guard let repoIdentifier = try? ATIdentifier(string: resolvedDID) else {
      throw ATProtoRecordInspectorError.invalidRecordIdentifier(resolvedDID)
    }
    return repoIdentifier
  }

  private func buildInspectedRecord(_ assembly: RecordAssembly) throws -> ATProtoInspectedRecord {
    let rawData = try assembly.output.value.toData()
    let collection = assembly.coords.collectionString
    let rkey = assembly.coords.rkeyString
    let canonicalURI =
      (try? ATProtocolURI(uriString: "at://\(assembly.resolvedDID)/\(collection)/\(rkey)"))
      ?? assembly.output.uri
    let resolvedHandle =
      assembly.description?.handle.description
      ?? assembly.identity?.claimedHandle?.description
      ?? (assembly.identity?.isHandleVerified == true ? assembly.identity?.handle.description : nil)
    let postText = rawData["text"]?.stringValue
    let extensionKeys = ATProtoPostMetadataExtractor.extensionFields(
      from: rawData,
      collection: collection
    ).keys.sorted()

    return ATProtoInspectedRecord(
      resolvedURI: canonicalURI,
      collection: collection,
      rkey: rkey,
      authorDID: assembly.description?.did.didString() ?? assembly.resolvedDID,
      authorHandle: resolvedHandle,
      handleVerified: assembly.description?.handleIsCorrect ?? assembly.identity?.isHandleVerified,
      liveCID: assembly.output.cid?.string ?? assembly.fallbackLiveCID,
      pinnedCID: assembly.pinnedCID,
      pdsEndpoint: assembly.identity?.pdsEndpoint ?? assembly.description?.didDoc.pdsEndpoint,
      collections: assembly.description?.collections.map(\.description) ?? [],
      rawData: rawData,
      prettyJSON: ATProtoRecordTreeBuilder.prettyJSON(from: rawData),
      treeNodes: ATProtoRecordTreeBuilder.buildNodes(
        from: rawData,
        collection: collection,
        postText: postText
      ),
      postText: postText,
      viaClient: ATProtoPostMetadataExtractor.extractVia(from: rawData),
      extensionFieldKeys: extensionKeys
    )
  }

  private func resolveIdentityStrict(
    identifier: String,
    authenticatedClient: ATProtoClient?
  ) async throws -> ResolvedIdentity {
    let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      return try await identityResolver.resolveIdentity(trimmed)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      if !trimmed.hasPrefix("did:"),
        let didString = await resolveHandleFallback(trimmed, client: authenticatedClient)
      {
        return try await identityResolver.resolveIdentity(didString)
      }
      logger.error("Failed to resolve DID identity: \(error.localizedDescription)")
      throw ATProtoRecordInspectorError.unavailable
    }
  }

  private func resolveIdentityBestEffort(
    authority: String,
    authenticatedClient: ATProtoClient?
  ) async -> ResolvedIdentity? {
    if let resolved = try? await identityResolver.resolveIdentity(authority) {
      return resolved
    }
    if !authority.hasPrefix("did:"),
      let didString = await resolveHandleFallback(authority, client: authenticatedClient)
    {
      return try? await identityResolver.resolveIdentity(didString)
    }
    return nil
  }

  private func resolveHandleFallback(_ handleString: String, client: ATProtoClient?) async -> String? {
    guard let client, let handle = try? Handle(handleString: handleString) else {
      return nil
    }
    let params = ComAtprotoIdentityResolveHandle.Parameters(handle: handle)
    let result = try? await client.com.atproto.identity.resolveHandle(input: params)
    return result?.data?.did.didString()
  }

  private func clientForRepository(
    pdsURL: URL?,
    authenticatedClient: ATProtoClient?
  ) async -> ATProtoClient {
    if let pdsURL {
      return await cachedClient(for: pdsURL)
    }
    if let authenticatedClient {
      return authenticatedClient
    }
    return await cachedClient(for: URL(string: "https://public.api.bsky.app")!)
  }

  private func cachedClient(for url: URL) async -> ATProtoClient {
    if let existing = pdsClients[url] {
      return existing
    }
    let client = await ATProtoClient(baseURL: url)
    pdsClients[url] = client
    return client
  }

  private func fetchRecordOutput(
    params: ComAtprotoRepoGetRecord.Parameters,
    primaryClient: ATProtoClient,
    fallbackClient: ATProtoClient?
  ) async throws -> ComAtprotoRepoGetRecord.Output? {
    do {
      let (code, output) = try await primaryClient.com.atproto.repo.getRecord(input: params)
      if (200...299).contains(code), let output { return output }
      if code == 400 || code == 404 { throw ATProtoRecordInspectorError.recordNotFound }
    } catch let error as ATProtoError<ComAtprotoRepoGetRecord.Error> where error.error == .recordNotFound {
      throw ATProtoRecordInspectorError.recordNotFound
    } catch is CancellationError {
      throw CancellationError()
    } catch let inspectorError as ATProtoRecordInspectorError {
      throw inspectorError
    } catch {
      logger.debug("Primary PDS getRecord failed, attempting fallback: \(error.localizedDescription)")
      if let fallbackClient, fallbackClient !== primaryClient,
        let output = await fetchRecordFallback(params: params, client: fallbackClient)
      {
        return output
      }
      throw ATProtoRecordInspectorError.unavailable
    }
    return nil
  }

  private func fetchRecordFallback(
    params: ComAtprotoRepoGetRecord.Parameters,
    client: ATProtoClient
  ) async -> ComAtprotoRepoGetRecord.Output? {
    guard let (code, output) = try? await client.com.atproto.repo.getRecord(input: params),
      (200...299).contains(code)
    else { return nil }
    return output
  }

  private func fetchDescribeRepo(
    repo: ATIdentifier,
    client: ATProtoClient
  ) async -> ComAtprotoRepoDescribeRepo.Output? {
    let params = ComAtprotoRepoDescribeRepo.Parameters(repo: repo)
    guard let (code, output) = try? await client.com.atproto.repo.describeRepo(input: params),
      (200...299).contains(code)
    else { return nil }
    return output
  }

  private func encodeDIDDocumentToData(_ document: DIDDocument) -> ATProtoData {
    if let encoded = try? JSONEncoder().encode(document),
      let decoded = try? JSONDecoder().decode(ATProtoData.self, from: encoded)
    {
      return decoded
    }
    return .object(["id": .string(document.id), "alsoKnownAs": .array(document.alsoKnownAs.map { .string($0) })])
  }
}
