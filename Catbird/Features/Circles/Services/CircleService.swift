import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelCatbird

/// Sends an XRPC procedure whose JSON body is given as exact bytes. Records
/// produced by the FFI go through this seam so they reach the PDS verbatim
/// (spec §7 raw-bytes contract): Petrel's typed encoders add nested `$type`
/// fields that the Rust record parsers reject.
protocol CircleRawXRPC: Sendable {
  /// POSTs `body` unchanged to procedure `nsid`; returns the 2xx response body.
  func procedure(_ nsid: String, body: Data) async throws -> Data
}

/// `CircleRawXRPC` over the client's network service: the same request,
/// auth, headers and service proxy as Petrel's generated procedure calls.
struct NetworkServiceRawXRPC: CircleRawXRPC {
  let client: ATProtoClient

  func procedure(_ nsid: String, body: Data) async throws -> Data {
    let network = await client.networkService
    let request = try await network.createURLRequest(
      endpoint: nsid,
      method: "POST",
      headers: ["Content-Type": "application/json", "Accept": "application/json"],
      body: body,
      queryItems: nil
    )
    let proxy = await network.getServiceDID(for: nsid).map { ["atproto-proxy": $0] }
    let (data, response) = try await network.performRequestReturningHTTPErrorResponses(
      request, skipTokenRefresh: false, additionalHeaders: proxy
    )
    guard (200...299).contains(response.statusCode) else {
      if let generic = ATProtoErrorParser.parseGeneric(data: data, statusCode: response.statusCode) {
        throw generic
      }
      throw CircleError.spaceWriteRejected("HTTP \(response.statusCode)")
    }
    return data
  }
}

/// Production Circle transport.
///
/// Public capability discovery calls the standalone AppView directly.
/// Authenticated Circle reads use Petrel's service map; Space administration
/// and permissioned writes stay on the owner's PDS. No raw session token or
/// PDS DPoP material is exposed to the device.
actor GatewayCircleTransport: CircleTransport {
  let client: ATProtoClient
  /// The DID of the repo this transport writes (the client's account); tests
  /// inject one.
  let repoDID: @Sendable () async throws -> String
  /// Raw procedure calls for FFI-produced records; tests inject a recorder.
  let rawXRPC: any CircleRawXRPC

  init(
    client: ATProtoClient,
    repoDID: (@Sendable () async throws -> String)? = nil,
    rawXRPC: (any CircleRawXRPC)? = nil
  ) {
    self.client = client
    self.repoDID = repoDID ?? { try await client.getDid() }
    self.rawXRPC = rawXRPC ?? NetworkServiceRawXRPC(client: client)
  }

  /// `getFeed` parameters. The AppView omits encrypted items unless asked
  /// (`includeEncrypted`), so a client that can open them always asks.
  static func feedParameters(space: SpaceRef?, cursor: String?) -> BlueCatbirdCircleGetFeed.Parameters {
    BlueCatbirdCircleGetFeed.Parameters(space: space, cursor: cursor, includeEncrypted: true)
  }

  /// `getPostThread` parameters (encrypted nodes included, as for `getFeed`).
  static func threadParameters(uri: ATProtocolURI, space: SpaceRef) -> BlueCatbirdCircleGetPostThread.Parameters {
    BlueCatbirdCircleGetPostThread.Parameters(uri: uri, space: space, includeEncrypted: true)
  }

  /// A procedure body whose `rawMember` is `rawJSON` spliced in byte for byte;
  /// `fields` are ordinary JSON values. `rawJSON` must parse as a JSON object
  /// or array (it is never re-encoded, only checked).
  static func rawBody(fields: [(String, Any)], rawMember: String, rawJSON: String) throws -> Data {
    let raw = Data(rawJSON.utf8)
    let parsed = try? JSONSerialization.jsonObject(with: raw)
    guard parsed is [String: Any] || parsed is [Any] else {
      throw CircleError.invalidParameter("Malformed Circle record.")
    }
    var body = Data("{".utf8)
    for (name, value) in fields {
      body.append(try JSONSerialization.data(withJSONObject: name, options: .fragmentsAllowed))
      body.append(Data(":".utf8))
      body.append(try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
      body.append(Data(",".utf8))
    }
    body.append(try JSONSerialization.data(withJSONObject: rawMember, options: .fragmentsAllowed))
    body.append(Data(":".utf8))
    body.append(raw)
    body.append(Data("}".utf8))
    return body
  }

  let publicEndpointCallCount: Int = 0

  func capabilities() async throws -> CircleCapability {
    // The AppView's global switch says nothing about this account's PDS.
    // listSpaces is an authenticated, read-only PDS query; an empty list is valid.
    let spaceType = try NSID(nsidString: CircleConfiguration.spaceType)
    async let pdsCheck: Void = Self.verifyPDSSpacesSupport(client: client, spaceType: spaceType)
    async let appViewCapabilities = Self.fetchAppViewCapabilities()

    try await pdsCheck
    return try await appViewCapabilities
  }

  private static func verifyPDSSpacesSupport(client: ATProtoClient, spaceType: NSID) async throws {
    do {
      let (status, output) = try await client.com.atproto.space.listSpaces(
        input: ComAtprotoSpaceListSpaces.Parameters(spaceType: spaceType, limit: 1)
      )
      guard status == 200, output != nil else { throw CircleError.invalidResponse }
    } catch {
      if isUnsupportedSpacesError(error) { throw CircleError.unsupportedPDS }
      throw error
    }
  }

  private static func fetchAppViewCapabilities() async throws -> CircleCapability {
    let endpoint = CircleConfiguration.appViewBaseURL
      .appendingPathComponent("xrpc/blue.catbird.circle.getCapabilities")
    let data: Data
    let response: URLResponse
    do {
      var request = URLRequest(url: endpoint)
      request.timeoutInterval = capabilityRequestTimeout
      (data, response) = try await URLSession.shared.data(for: request)
    } catch {
      throw CircleError.networkError(error.localizedDescription)
    }
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw CircleError.upstreamUnavailable
    }
    guard let output = try? JSONDecoder().decode(
      BlueCatbirdCircleGetCapabilities.Output.self,
      from: data
    ) else {
      throw CircleError.invalidResponse
    }
    return CircleCapability(
      enabled: output.enabled,
      protocolRevision: output.protocolRevision,
      supportsImages: output.supportsImages,
      supportsEncryptedPosts: output.supportsEncryptedPosts ?? false,
      supportsStories: output.supportsStories ?? false
    )
  }

  /// The public capability probe answers from one small row; a server that
  /// takes longer is treated as unavailable instead of holding every caller
  /// for URLSession's default minute.
  static let capabilityRequestTimeout: TimeInterval = 8

  static func isUnsupportedSpacesError(_ error: Error) -> Bool {
    guard let error = error as? ATProtoXRPCError else { return false }
    return (error.statusCode == 501 && error.error == "MethodNotImplemented")
      || (error.statusCode == 404 && error.error == "permissioned_endpoint_unavailable")
  }

  func listCircles(cursor: String?) async throws -> CircleListPage {
    let (_, output) = try await client.blue.catbird.circle.listCircles(
      input: BlueCatbirdCircleListCircles.Parameters(cursor: cursor)
    )
    guard let output else { throw CircleError.invalidResponse }
    return CircleListPage(circles: output.circles, cursor: output.cursor)
  }

  /// Issued raw (same request, auth and proxy as the generated call) so the
  /// encrypted records can be sliced byte-exactly for the opener
  /// (`CircleRawRecordCache`); the typed decode is for Swift only.
  func getFeed(space: SpaceRef?, cursor: String?) async throws -> CircleFeedPage {
    let data = try await rawQuery(
      BlueCatbirdCircleGetFeed.typeIdentifier,
      queryItems: Self.feedParameters(space: space, cursor: cursor).asQueryItems(),
      errorType: BlueCatbirdCircleGetFeed.Error.self
    )
    guard let output = try? JSONDecoder().decode(BlueCatbirdCircleGetFeed.Output.self, from: data) else {
      throw CircleError.invalidResponse
    }
    CircleRawRecordCache.shared.register(feedResponse: data)
    return CircleFeedPage(items: output.feed, cursor: output.cursor)
  }

  /// Raw for the same reason as `getFeed`.
  func getPostThread(uri: ATProtocolURI, space: SpaceRef) async throws -> CircleThreadPage {
    let data = try await rawQuery(
      BlueCatbirdCircleGetPostThread.typeIdentifier,
      queryItems: Self.threadParameters(uri: uri, space: space).asQueryItems(),
      errorType: BlueCatbirdCircleGetPostThread.Error.self
    )
    guard let output = try? JSONDecoder().decode(BlueCatbirdCircleGetPostThread.Output.self, from: data) else {
      throw CircleError.invalidResponse
    }
    CircleRawRecordCache.shared.register(threadResponse: data)
    return CircleThreadPage(thread: output.thread, circle: output.circle)
  }

  /// A GET query through the client's network service; the 2xx body. Errors
  /// surface as the generated call's would: a declared lexicon error, else
  /// `invalidResponse`.
  private func rawQuery<E: ATProtoErrorType>(
    _ endpoint: String, queryItems: [URLQueryItem]?, errorType: E.Type
  ) async throws -> Data {
    let network = await client.networkService
    let request = try await network.createURLRequest(
      endpoint: endpoint,
      method: "GET",
      headers: ["Accept": "application/json"],
      body: nil,
      queryItems: queryItems
    )
    let proxy = await network.getServiceDID(for: endpoint).map { ["atproto-proxy": $0] }
    let (data, response) = try await network.performRequestReturningHTTPErrorResponses(
      request, skipTokenRefresh: false, additionalHeaders: proxy
    )
    guard (200...299).contains(response.statusCode) else {
      if let declared = ATProtoErrorParser.parse(data: data, statusCode: response.statusCode, errorType: errorType) {
        throw declared
      }
      throw CircleError.invalidResponse
    }
    return data
  }

  func listNotifications(cursor: String?) async throws -> CircleNotificationPage {
    let (_, output) = try await client.blue.catbird.circle.listNotifications(
      input: BlueCatbirdCircleListNotifications.Parameters(cursor: cursor)
    )
    guard let output else { throw CircleError.invalidResponse }
    return CircleNotificationPage(notifications: output.notifications, cursor: output.cursor)
  }

  func media(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data {
    let (_, output) = try await client.blue.catbird.circle.getMedia(
      input: BlueCatbirdCircleGetMedia.Parameters(space: space, did: authorDID, cid: CIDString(cid))
    )
    guard let output else { throw CircleError.invalidResponse }
    return output.data
  }

  /// Creates the Circle Space on the owner's own PDS and writes its metadata.
  ///
  /// The memberspace policy's `allowedApps` names only the AppView's OAuth
  /// `client_id`, so no other app can mint a credential for this Space. The returned summary is provisional:
  /// `activateCircle` replaces it with the AppView's authoritative view.
  func createSpace(skey: String, circleId: String, name: String, memberDIDs: [DID]) async throws -> CircleSummary {
    let summary = try await createSpaceWithMetadata(
      skey: skey, circleId: circleId, name: name,
      spaceType: CircleConfiguration.spaceType, encrypted: false
    )
    if !memberDIDs.isEmpty {
      try await addMembers(space: summary.uri, dids: memberDIDs)
    }
    return CircleSummary(
      uri: summary.uri,
      circleId: summary.circleId,
      name: summary.name,
      owner: summary.owner,
      memberCount: memberDIDs.count,
      muted: false
    )
  }

  /// Creates an encrypted Circle Space (D17) with `metadata.encryption =
  /// circle-v1`. Members are added by `CircleService` only after the first key
  /// record is written.
  func createEncryptedSpace(skey: String, circleId: String, name: String) async throws -> CircleSummary {
    try await createEncryptedSpace(
      skey: skey, circleId: circleId, name: name, migratedFrom: nil
    )
  }

  /// Encrypted Space with, for an upgrade from a plaintext Circle (D17),
  /// `metadata.migratedFrom` naming the old Space.
  func createEncryptedSpace(
    skey: String, circleId: String, name: String, migratedFrom: SpaceRef?
  ) async throws -> CircleSummary {
    try await createSpaceWithMetadata(
      skey: skey, circleId: circleId, name: name,
      spaceType: CircleConfiguration.encryptedSpaceType, encrypted: true,
      migratedFrom: migratedFrom
    )
  }

  func getMetadata(space: SpaceRef) async throws -> BlueCatbirdCircleMetadata? {
    let ownerDID = try DID(didString: try await client.getDid())
    let output: ComAtprotoSpaceGetRecord.Output?
    do {
      (_, output) = try await client.com.atproto.space.getRecord(
        input: ComAtprotoSpaceGetRecord.Parameters(
          space: space,
          repo: ownerDID,
          collection: try NSID(nsidString: CircleConfiguration.metadataCollection),
          rkey: RecordKey.selfKey
        )
      )
    } catch let error as ATProtoError<ComAtprotoSpaceGetRecord.Error> where error.error == .recordNotFound {
      return nil
    }
    guard let output else { throw CircleError.invalidResponse }
    if let metadata = output.value.decoded(BlueCatbirdCircleMetadata.self) {
      return metadata
    }
    // Third-party lexicon the container did not resolve: decode its JSON form.
    let json = try JSONEncoder().encode(output.value)
    return try JSONDecoder().decode(BlueCatbirdCircleMetadata.self, from: json)
  }

  func putMetadata(space: SpaceRef, metadata: BlueCatbirdCircleMetadata) async throws {
    let ownerDID = try DID(didString: try await client.getDid())
    let (_, output) = try await client.com.atproto.space.putRecord(
      input: ComAtprotoSpacePutRecord.Input(
        space: space,
        repo: ownerDID,
        collection: try NSID(nsidString: CircleConfiguration.metadataCollection),
        rkey: RecordKey.selfKey,
        // Third-party lexicon: see `createSpaceWithMetadata`.
        validate: false,
        record: ATProtocolUnknown.record(metadata)
      )
    )
    guard output != nil else { throw CircleError.spaceWriteRejected("metadata record rejected") }
  }

  private func createSpaceWithMetadata(
    skey: String, circleId: String, name: String, spaceType: String, encrypted: Bool,
    migratedFrom: SpaceRef? = nil
  ) async throws -> CircleSummary {
    let ownerDID = try DID(didString: try await client.getDid())
    let tid = try TID(tidString: circleId)

    let (_, created) = try await client.com.atproto.space.createSpace(
      input: ComAtprotoSpaceCreateSpace.Input(
        spaceType: try NSID(nsidString: spaceType),
        skey: try RecordKey(keyString: skey),
        policy: ComAtprotoSpaceCreateSpace.InputPolicyUnion(
          ComAtprotoMemberspacePolicy(allowedApps: [try URI(uriString: CircleConfiguration.clientID)])
        )
      )
    )
    guard let created else { throw CircleError.invalidResponse }
    let space = created.space

    let metadata = BlueCatbirdCircleMetadata(
      circleId: tid,
      name: name,
      createdAt: ATProtocolDate(date: Date()),
      migratedFrom: migratedFrom,
      migratedTo: nil,
      encryption: encrypted ? BlueCatbirdCircleMetadata.Encryption(scheme: .value_circle_u2d_v1) : nil
    )
    let (_, putOutput) = try await client.com.atproto.space.putRecord(
      input: ComAtprotoSpacePutRecord.Input(
        space: space,
        repo: ownerDID,
        collection: try NSID(nsidString: CircleConfiguration.metadataCollection),
        rkey: RecordKey.selfKey,
        // `validate: false` is required, not a shortcut. A PDS validates records
        // against lexicons it knows, and `blue.catbird.circle.metadata` is a
        // third-party lexicon it does not; the live Spaces PDS rejects this write
        // with "Unknown lexicon type" under validation. Nothing is lost: the
        // AppView validates metadata on ingest. Records in known namespaces
        // (app.bsky.feed.post/like) keep validation on.
        validate: false,
        record: ATProtocolUnknown.record(metadata)
      )
    )
    guard putOutput != nil else {
      throw CircleError.spaceWriteRejected("metadata record rejected")
    }

    return CircleSummary(
      uri: space,
      circleId: tid,
      name: name,
      owner: ownerDID,
      memberCount: 0,
      muted: false
    )
  }

  /// Issued raw (same request, headers and service proxy as Petrel's generated
  /// call) so each key record reaches the FFI exactly as the AppView stored it.
  func getKeys(space: SpaceRef, sinceVersion: Int?) async throws -> CircleKeysResponse {
    let endpoint = BlueCatbirdCircleGetKeys.typeIdentifier
    let network = await client.networkService
    let request = try await network.createURLRequest(
      endpoint: endpoint,
      method: "GET",
      headers: ["Accept": "application/json"],
      body: nil,
      queryItems: BlueCatbirdCircleGetKeys.Parameters(space: space, sinceVersion: sinceVersion).asQueryItems()
    )
    let proxy = await network.getServiceDID(for: endpoint).map { ["atproto-proxy": $0] }
    let (data, response) = try await network.performRequestReturningHTTPErrorResponses(
      request, skipTokenRefresh: false, additionalHeaders: proxy
    )
    guard (200...299).contains(response.statusCode) else {
      // Same error surface as the generated call: a declared lexicon error, else invalidResponse.
      if let declared = ATProtoErrorParser.parse(
        data: data, statusCode: response.statusCode, errorType: BlueCatbirdCircleGetKeys.Error.self
      ) {
        throw declared
      }
      throw CircleError.invalidResponse
    }
    return try CircleKeysResponse(responseBody: data)
  }

  /// Writes a wrapped key record produced by the FFI as its exact bytes
  /// (`com.atproto.space.putRecord` issued raw): a Petrel re-encoding would add
  /// `senderEpoch.$type`, which members' Rust parsers reject. `validate: false`
  /// for the same third-party-lexicon reason as the metadata record; the
  /// AppView validates key records on ingest.
  func putKeyRecord(space: SpaceRef, rkey: String, recordJSON: String) async throws -> ATProtocolURI {
    let ownerDID = try DID(didString: try await repoDID())
    _ = try RecordKey(keyString: rkey)
    let body = try Self.rawBody(
      fields: [
        ("space", space.uriString()),
        ("repo", ownerDID.didString()),
        ("collection", CircleConfiguration.keyCollection),
        ("rkey", rkey),
        ("validate", false)
      ],
      rawMember: "record",
      rawJSON: recordJSON
    )
    let data = try await rawXRPC.procedure("com.atproto.space.putRecord", body: body)
    guard let output = try? JSONDecoder().decode(ComAtprotoSpacePutRecord.Output.self, from: data) else {
      throw CircleError.spaceWriteRejected("key record rejected")
    }
    return output.uri
  }

  /// Read from the owner's own server, which has the write at once (the
  /// AppView may lag), and raw, so the FFI sees the stored bytes.
  func getKeyRecord(space: SpaceRef, rkey: String) async throws -> CircleStoredKeyRecord? {
    let input = ComAtprotoSpaceGetRecord.Parameters(
      space: space,
      repo: try DID(didString: try await repoDID()),
      collection: try NSID(nsidString: CircleConfiguration.keyCollection),
      rkey: try RecordKey(keyString: rkey)
    )
    let data: Data
    do {
      data = try await rawQuery(
        ComAtprotoSpaceGetRecord.typeIdentifier, queryItems: input.asQueryItems(),
        errorType: ComAtprotoSpaceGetRecord.Error.self)
    } catch let error as ATProtoError<ComAtprotoSpaceGetRecord.Error> where error.error == .recordNotFound {
      return nil
    }
    guard let recordJSON = RawJSON.memberString("value", in: data) else { throw CircleError.invalidResponse }
    let cid = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["cid"] as? String
    return CircleStoredKeyRecord(recordJSON: recordJSON, cid: cid)
  }

  /// Writes a sealed post at the canonical `postURI` bound into its AAD. The
  /// URI's author must be this repo: a post sealed as one account must never
  /// land in another's repo (an account switch mid-post), so a mismatch is
  /// refused before anything is written. `validate: false` for the same
  /// third-party-lexicon reason as the key record; the AppView validates
  /// envelopes on ingest. The record is sent as the FFI's exact bytes
  /// (`applyWrites` issued raw), so every attachment, the AAD's `createdAt`
  /// string and the reply refs reach the PDS unchanged.
  func publishEncryptedPost(destination: CircleSummary, postURI: ATProtocolURI, recordJSON: String) async throws -> ATProtocolURI {
    let did = try DID(didString: try await repoDID())
    guard !postURI.isSpace,
          postURI.collection == CirclePostSealer.postCollection,
          let author = try? DID(didString: postURI.authority),
          author == did,
          let rkey = postURI.recordKey
    else {
      throw CircleError.encryptionUnavailable
    }
    _ = try RecordKey(keyString: rkey)
    let create: Data
    do {
      create = try Self.rawBody(
        fields: [
          ("$type", "com.atproto.space.applyWrites#create"),
          ("collection", CirclePostSealer.postCollection),
          ("rkey", rkey)
        ],
        rawMember: "value",
        rawJSON: recordJSON
      )
    } catch {
      throw CircleError.encryptionUnavailable
    }
    let body = try Self.rawBody(
      fields: [("space", destination.uri.uriString()), ("repo", did.didString()), ("validate", false)],
      rawMember: "writes",
      rawJSON: "[" + String(decoding: create, as: UTF8.self) + "]"
    )
    let data = try await rawXRPC.procedure("com.atproto.space.applyWrites", body: body)
    let output = try? JSONDecoder().decode(ComAtprotoSpaceApplyWrites.Output.self, from: data)
    guard let result = output?.results?.first else { throw CircleError.spaceWriteRejected("no result") }
    switch result {
    case .comAtprotoSpaceApplyWritesCreateResult(let createResult):
      return createResult.uri
    case .comAtprotoSpaceApplyWritesUpdateResult, .comAtprotoSpaceApplyWritesDeleteResult:
      throw CircleError.spaceWriteRejected("unexpected applyWrites result")
    }
  }

  func deleteEncryptedPost(uri: ATProtocolURI, circle: CircleSummary) async throws {
    let did = try DID(didString: try await repoDID())
    guard !uri.isSpace,
          uri.collection == CirclePostSealer.postCollection,
          let author = try? DID(didString: uri.authority),
          author == did,
          let rkey = uri.recordKey
    else {
      throw CircleError.invalidParameter("Only your own encrypted posts can be deleted.")
    }
    let delete = ComAtprotoSpaceApplyWrites.Delete(
      collection: try NSID(nsidString: CirclePostSealer.postCollection),
      rkey: try RecordKey(keyString: rkey)
    )
    let input = ComAtprotoSpaceApplyWrites.Input(
      space: circle.uri, repo: did, validate: false,
      writes: [ComAtprotoSpaceApplyWrites.InputWritesUnion(delete)]
    )
    let (_, output) = try await client.com.atproto.space.applyWrites(input: input)
    guard let result = output?.results?.first else { throw CircleError.spaceWriteRejected("no result") }
    guard case .comAtprotoSpaceApplyWritesDeleteResult = result else {
      throw CircleError.spaceWriteRejected("unexpected applyWrites result")
    }
  }

  func deleteSpace(space: SpaceRef) async throws {
    _ = try await client.com.atproto.space.deleteSpace(
      input: ComAtprotoSpaceDeleteSpace.Input(space: space)
    )
  }

  func addMember(space: SpaceRef, did: DID) async throws {
    try await addMembers(space: space, dids: [did])
  }

  func addMembers(space: SpaceRef, dids: [DID]) async throws {
    guard !dids.isEmpty else { return }
    _ = try await client.com.atproto.memberspace.putMembers(
      input: ComAtprotoMemberspacePutMembers.Input(
        space: space,
        members: dids.map { ComAtprotoMemberspaceDefs.Member(did: $0, read: true, write: true) }
      )
    )
  }

  func removeMember(space: SpaceRef, did: DID) async throws {
    try await removeMembers(space: space, dids: [did])
  }

  func removeMembers(space: SpaceRef, dids: [DID]) async throws {
    guard !dids.isEmpty else { return }
    _ = try await client.com.atproto.memberspace.removeMembers(
      input: ComAtprotoMemberspaceRemoveMembers.Input(space: space, dids: dids)
    )
  }

  /// Full member roster from the owner's own PDS. Paginates to completion so a
  /// truncated page can never read as a shrunken Circle.
  func listMembers(space: SpaceRef) async throws -> [CircleMember] {
    var members: [CircleMember] = []
    var cursor: String?
    var seenCursors: Set<String> = []
    repeat {
      let (_, output) = try await client.com.atproto.memberspace.listMembers(
        input: ComAtprotoMemberspaceListMembers.Parameters(
          space: space, limit: nil, cursor: cursor
        )
      )
      guard let output else { throw CircleError.invalidResponse }
      members.append(contentsOf: output.members.map { CircleMember(did: $0.did, read: $0.read, write: $0.write) })
      if let next = output.cursor {
        guard seenCursors.insert(next).inserted else { throw CircleError.invalidResponse }
        cursor = next
      } else {
        cursor = nil
      }
    } while cursor != nil
    return members
  }

  func updatePreferences(space: SpaceRef, muted: Bool) async throws -> Bool {
    let (_, output) = try await client.blue.catbird.circle.updatePreferences(
      input: BlueCatbirdCircleUpdatePreferences.Input(space: space, muted: muted)
    )
    guard let output else { throw CircleError.invalidResponse }
    return output.muted
  }

  func report(
    post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?
  ) async throws -> UUID {
    try await report(post: post, circle: circle, reason: reason, details: details, disclosure: nil)
  }

  func report(
    post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?,
    disclosure: CircleReportDisclosure?
  ) async throws -> UUID {
    let input = try Self.reportInput(
      post: post, circle: circle, reason: reason, details: details, disclosure: disclosure
    )
    let (_, output) = try await client.blue.catbird.circle.reportRecord(input: input)
    guard let output else { throw CircleError.invalidResponse }
    guard let uuid = UUID(uuidString: output.id) else { throw CircleError.invalidResponse }
    return uuid
  }

  /// The `reportRecord` input; a disclosure becomes `disclosedPostKey` and
  /// `disclosedMedia` (lexicon bound: 32 entries).
  static func reportInput(
    post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?,
    disclosure: CircleReportDisclosure?
  ) throws -> BlueCatbirdCircleReportRecord.Input {
    if let disclosure, disclosure.media.count > CircleReportDisclosure.maxMedia {
      throw CircleError.invalidParameter("Too many attachments to report.")
    }
    return BlueCatbirdCircleReportRecord.Input(
      space: circle.uri, uri: post, reason: reason.clientValue, details: details,
      disclosedPostKey: disclosure.map { Bytes(data: $0.postKey) },
      disclosedMedia: disclosure.map { value in
        value.media.map { .init(cid: $0.cid, key: Bytes(data: $0.key), iv: Bytes(data: $0.iv)) }
      }.flatMap { $0.isEmpty ? nil : $0 }
    )
  }

  func activateCircle(space: SpaceRef) async throws -> CircleSummary {
    let (_, output) = try await client.blue.catbird.circle.activateCircle(
      input: BlueCatbirdCircleActivateCircle.Input(space: space)
    )
    guard let output else { throw CircleError.invalidResponse }
    return output.circle
  }

  func publishPost(destination: CircleSummary, draft: CirclePostDraft) async throws -> ATProtocolURI {
    let did = try await client.getDid()
    let tid = await TIDGenerator.shared.nextTID()

    let post = AppBskyFeedPost(
      text: draft.text,
      entities: nil,
      facets: draft.facets,
      reply: draft.reply,
      embed: draft.embed,
      langs: draft.langs,
      labels: draft.labels,
      tags: nil,
      createdAt: draft.createdAt
    )

    let create = ComAtprotoSpaceApplyWrites.Create(
      collection: AppBskyFeedPost.typeNSID,
      rkey: try RecordKey(keyString: tid.description),
      value: ATProtocolUnknown.record(post)
    )

    let input = ComAtprotoSpaceApplyWrites.Input(
      space: destination.uri,
      repo: try DID(didString: did),
      validate: true,
      writes: [ComAtprotoSpaceApplyWrites.InputWritesUnion(create)]
    )

    let (_, output) = try await client.com.atproto.space.applyWrites(input: input)
    guard let result = output?.results?.first else { throw CircleError.spaceWriteRejected("no result") }
    switch result {
    case .comAtprotoSpaceApplyWritesCreateResult(let createResult):
      return createResult.uri
    case .comAtprotoSpaceApplyWritesUpdateResult, .comAtprotoSpaceApplyWritesDeleteResult:
      throw CircleError.spaceWriteRejected("unexpected applyWrites result")
    }
  }

  func like(post: AppBskyFeedDefs.PostView, circle: CircleSummary) async throws -> ATProtocolURI {
    let did = try await client.getDid()
    let tid = await TIDGenerator.shared.nextTID()
    let like = AppBskyFeedLike(
      subject: ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid),
      createdAt: ATProtocolDate(date: Date()),
      via: nil
    )

    let create = ComAtprotoSpaceApplyWrites.Create(
      collection: AppBskyFeedLike.typeNSID,
      rkey: try RecordKey(keyString: tid.description),
      value: ATProtocolUnknown.record(like)
    )

    let input = ComAtprotoSpaceApplyWrites.Input(
      space: circle.uri,
      repo: try DID(didString: did),
      validate: true,
      writes: [ComAtprotoSpaceApplyWrites.InputWritesUnion(create)]
    )

    let (_, output) = try await client.com.atproto.space.applyWrites(input: input)
    guard let result = output?.results?.first else { throw CircleError.spaceWriteRejected("no result") }
    switch result {
    case .comAtprotoSpaceApplyWritesCreateResult(let createResult):
      return createResult.uri
    case .comAtprotoSpaceApplyWritesUpdateResult, .comAtprotoSpaceApplyWritesDeleteResult:
      throw CircleError.spaceWriteRejected("unexpected applyWrites result")
    }
  }

  func deletePost(uri: ATProtocolURI, circle: CircleSummary) async throws {
    let did = try await client.getDid()
    let rkey = uri.recordKey ?? ""

    let delete = ComAtprotoSpaceApplyWrites.Delete(
      collection: AppBskyFeedPost.typeNSID,
      rkey: try RecordKey(keyString: rkey)
    )

    let input = ComAtprotoSpaceApplyWrites.Input(
      space: circle.uri,
      repo: try DID(didString: did),
      validate: true,
      writes: [ComAtprotoSpaceApplyWrites.InputWritesUnion(delete)]
    )

    let (_, output) = try await client.com.atproto.space.applyWrites(input: input)
    guard let result = output?.results?.first else { throw CircleError.spaceWriteRejected("no result") }
    switch result {
    case .comAtprotoSpaceApplyWritesDeleteResult:
      return
    case .comAtprotoSpaceApplyWritesCreateResult, .comAtprotoSpaceApplyWritesUpdateResult:
      throw CircleError.spaceWriteRejected("unexpected applyWrites result")
    }
  }

  func deleteLike(uri: ATProtocolURI, circle: CircleSummary) async throws {
    let did = try await client.getDid()
    let rkey = uri.recordKey ?? ""

    let delete = ComAtprotoSpaceApplyWrites.Delete(
      collection: AppBskyFeedLike.typeNSID,
      rkey: try RecordKey(keyString: rkey)
    )

    let input = ComAtprotoSpaceApplyWrites.Input(
      space: circle.uri,
      repo: try DID(didString: did),
      validate: true,
      writes: [ComAtprotoSpaceApplyWrites.InputWritesUnion(delete)]
    )

    let (_, output) = try await client.com.atproto.space.applyWrites(input: input)
    guard let result = output?.results?.first else { throw CircleError.spaceWriteRejected("no result") }
    switch result {
    case .comAtprotoSpaceApplyWritesDeleteResult:
      return
    case .comAtprotoSpaceApplyWritesCreateResult, .comAtprotoSpaceApplyWritesUpdateResult:
      throw CircleError.spaceWriteRejected("unexpected applyWrites result")
    }
  }
}

/// The active account's encrypted-Circle machinery (`AppState.circleEncryptionContext()`).
struct CircleEncryptionContext: Sendable {
  let keyManager: CircleKeyManager
  let crypto: any CircleOwnerCrypto
  let accountDID: DID
  /// Whether this account has an enrolled Labyrinth mailbox (D16), i.e. it has
  /// turned encrypted features on. Without one the FFI cannot self-wrap.
  /// Throws when enrollment cannot be determined (I9): the caller must not
  /// read that as "not enrolled".
  let mailboxEnrolled: @Sendable () async throws -> Bool
}

/// Whether this device may create or upgrade to an encrypted Circle now
/// (spec §9): an encryption context, an enrolled mailbox, and an AppView that
/// serves encrypted posts. Otherwise Circles are created plaintext.
enum CircleEncryptionAvailability: Equatable, Sendable {
  case available
  case noEncryptionContext
  case notEnrolled
  case serviceUnsupported
  /// Enrolled, but the service's capabilities could not be read. Creating
  /// must stop here (I9): a plaintext Circle would be a silent downgrade.
  case checkFailed

  var isAvailable: Bool { self == .available }
}

/// A D17 upgrade stopped after its new Space was created (key, ACL or the old
/// Space's `migratedTo` still missing). The new Space carries the
/// `__migration__` marker; calling `upgradeToEncrypted` again with `target`
/// resumes from the first unfinished step.
struct CircleUpgradeIncompleteError: Error, Sendable {
  let target: CircleSummary
  let underlying: CircleError
}

/// Typed Circle client boundary. Holds a transport (production gateway or test
/// double) and exposes the focused Circle API surface. Errors stay
/// `CircleError`-shaped and never fall back to public endpoints.
actor CircleService {
  private static let logger = Logger(subsystem: "blue.catbird", category: "CircleService")
  private let transport: any CircleTransport
  /// Opened (decrypted) payloads; read for report disclosures (spec §8).
  private let feedCache: CircleFeedCache = .shared
  /// Key lifecycle for encrypted Circles, fixed at init (tests); nil where
  /// encryption is unavailable or resolved lazily through `encryption`.
  private let fixedKeyManager: CircleKeyManager?
  /// Post sealing for encrypted Circles, fixed at init (tests).
  private let fixedSealing: (sealer: CirclePostSealer, accountDID: DID)?
  /// Member checks, fixed at init (tests).
  private let fixedCrypto: (any CircleOwnerCrypto)?
  /// Mailbox enrollment, fixed at init (tests); nil uses the encryption context.
  private let fixedMailboxEnrolled: (@Sendable () async throws -> Bool)?
  /// Resolves the active account's encryption context on demand (production:
  /// the MLS client may come up after this service was created).
  private let encryption: (@Sendable () async -> CircleEncryptionContext?)?
  /// Spaces whose lifecycle ended in this session. Reads of these are refused
  /// before any request until a fresh authoritative page lists them again.
  private var retiredSpaces: Set<SpaceRef> = []
  /// Spaces this account deleted. They never un-retire: the AppView learns of a
  /// deletion in the background, so its pages can still list one for a while.
  private var deletedSpaces: Set<SpaceRef> = []
  /// Epoch of each Space's latest retirement. It outlives a cleared retirement,
  /// so a result whose request started before that retirement stays rejected.
  private var retirementEpochs: [SpaceRef: UInt64] = [:]
  private var lifecycleEpoch: UInt64 = 0
  private struct CachedCapability {
    let value: CircleCapability
    let fetchedAt: ContinuousClock.Instant
  }

  static let defaultCapabilityCacheTTL: Duration = .seconds(300)

  private let capabilityCacheTTL: Duration
  /// TTL-bounded cache of the last compatible `CircleCapability` response.
  /// Cleared on `forceRefresh: true` and `refreshEncryptionKeys(circle:)`.
  private var cachedCapability: CachedCapability?
  /// Coalesces concurrent `capabilities()` probes into a single transport request.
  private var inFlightCapabilities: (generation: UInt64, task: Task<CircleCapability, any Error>)?
  private var capabilityGeneration: UInt64 = 0
  init(
    transport: any CircleTransport,
    keyManager: CircleKeyManager? = nil,
    crypto: (any CircleOwnerCrypto)? = nil,
    accountDID: DID? = nil,
    mailboxEnrolled: (@Sendable () async throws -> Bool)? = nil,
    capabilityCacheTTL: Duration = defaultCapabilityCacheTTL
  ) {
    self.transport = transport
    self.fixedKeyManager = keyManager
    self.fixedCrypto = crypto
    self.fixedMailboxEnrolled = keyManager == nil ? nil : (mailboxEnrolled ?? { true })
    if let keyManager, let crypto, let accountDID {
      self.fixedSealing = (CirclePostSealer(crypto: crypto, keys: keyManager), accountDID)
    } else {
      self.fixedSealing = nil
    }
    self.encryption = nil
    self.capabilityCacheTTL = capabilityCacheTTL
  }

  /// Production: the encryption context is resolved per call, so a service
  /// created before the MLS client was ready still seals once it is.
  init(
    transport: any CircleTransport,
    capabilityCacheTTL: Duration = defaultCapabilityCacheTTL,
    encryption: @escaping @Sendable () async -> CircleEncryptionContext?
  ) {
    self.transport = transport
    self.fixedKeyManager = nil
    self.fixedSealing = nil
    self.fixedCrypto = nil
    self.fixedMailboxEnrolled = nil
    self.encryption = encryption
    self.capabilityCacheTTL = capabilityCacheTTL
  }

  private func requireKeyManager() async throws -> CircleKeyManager {
    if let fixedKeyManager { return fixedKeyManager }
    guard let context = await encryption?() else {
      throw CircleError.invalidParameter("Encrypted Circles are unavailable on this device.")
    }
    return context.keyManager
  }

  /// Whether encrypted-Circle machinery exists on this device right now (no
  /// throw, no log): the MLS client may not be up yet.
  func encryptionContextAvailable() async -> Bool {
    if fixedKeyManager != nil { return true }
    return await encryption?() != nil
  }

  /// Spec §9 gate shared by the create flow and the upgrade row.
  func encryptionAvailability() async -> CircleEncryptionAvailability {
    let enrolled: Bool
    do {
      if fixedKeyManager != nil {
        enrolled = try await fixedMailboxEnrolled?() ?? true
      } else if let context = await encryption?() {
        enrolled = try await context.mailboxEnrolled()
      } else {
        return .noEncryptionContext
      }
    } catch {
      // I9: an enrollment check that throws is not "not enrolled"; creating
      // a plaintext Circle here would be a silent downgrade.
      return .checkFailed
    }
    guard enrolled else { return .notEnrolled }
    let capability: CircleCapability
    do {
      capability = try await capabilities()
    } catch {
      return .checkFailed
    }
    guard capability.supportsEncryptedPosts else { return .serviceUnsupported }
    return .available
  }

  /// Composer gate (spec §9): an encrypted Circle may be posted to only when
  /// the service serves encrypted posts and this device holds a key for it.
  /// The key read is local (no key fetch); a plaintext Circle is always ready.
  func canPostEncrypted(circle: CircleSummary) async -> Bool {
    guard circle.isEncrypted else { return true }
    guard let capability = try? await capabilities(),
          capability.isCompatible,
          capability.supportsEncryptedPosts,
          let manager = try? await requireKeyManager()
    else {
      return false
    }
    return ((try? await manager.currentKey(circle: circle)) ?? nil) != nil
  }

  /// Whether this account owns the encrypted `circle` and still has to confirm
  /// who is in it. A list that cannot be read is not a reason to stop: posting
  /// decides again on submit (`requireEncryptedPostingKey`).
  func memberListNeedsConfirmation(circle: CircleSummary) async -> Bool {
    guard circle.isEncrypted, let manager = try? await requireKeyManager(), circle.owner == manager.ownerDID
    else { return false }
    return (try? await manager.needsMemberConfirmation(circle: circle)) ?? false
  }

  /// The picker's Refresh: one key refresh for `circle`, then the gate again.
  func refreshEncryptionKeys(circle: CircleSummary) async -> Bool {
    guard circle.isEncrypted else { return true }
    invalidateCachedCapabilities()
    if let manager = try? await requireKeyManager() {
      _ = try? await manager.refreshKeys(circle: circle)
    }
    return await canPostEncrypted(circle: circle)
  }

  /// D13 before anything is uploaded for an encrypted post: the key the post
  /// would be sealed under exists and is the server's latest (and the
  /// summary's). Each failure class keeps its own user-facing error (I3,
  /// `postingKeyError`); none of them lets the post through.
  func requireEncryptedPostingKey(circle: CircleSummary) async throws {
    guard circle.isEncrypted else { return }
    do {
      let manager = try await requireKeyManager()
      let current = try await manager.keyForPosting(circle: circle)
      if let summaryLatest = circle.latestKeyVersion, summaryLatest > 0, UInt64(summaryLatest) > current.version {
        throw CircleError.encryptionUnavailable
      }
    } catch {
      throw Self.postingKeyError(error)
    }
  }

  /// I3: what the user is told when the posting key cannot be had.
  /// - Offline, directory or session trouble (retry): `keysTemporarilyUnavailable`.
  /// - This device's Keychain unreadable: `keyStoreUnavailable`.
  /// - The summary's owner is not the Space authority: `ownerMismatch`.
  /// - The owner has not confirmed the member list, or a device's key change is
  ///   not recorded yet: `memberListNeedsConfirmation`, `keyChangeUnrecorded`.
  /// - No key, an older key than the server's latest, or a rejected record:
  ///   `encryptionUnavailable`.
  static func postingKeyError(_ error: any Error) -> CircleError {
    if let memberListError = memberListError(from: error) { return memberListError }
    if let known = error as? CircleError,
      [.ownerMismatch, .memberListNeedsConfirmation, .keyChangeUnrecorded].contains(known)
    {
      return known
    }
    switch error {
    case CircleError.keysTemporarilyUnavailable, CircleError.networkError, CircleError.upstreamUnavailable:
      return .keysTemporarilyUnavailable
    case CircleError.keyStoreUnavailable, is CircleKeychainError:
      return .keyStoreUnavailable
    case is URLError:
      return .keysTemporarilyUnavailable
    case is CircleCryptoError:
      switch CircleOpenFailure(error) {
      case .transient: return .keysTemporarilyUnavailable
      case .ownerMismatch: return .ownerMismatch
      case .rejected, .untrusted: return .encryptionUnavailable
      }
    default:
      return .encryptionUnavailable
    }
  }

  private func requireCrypto() async throws -> any CircleOwnerCrypto {
    if let fixedCrypto { return fixedCrypto }
    guard let context = await encryption?() else {
      throw CircleError.invalidParameter("Encrypted Circles are unavailable on this device.")
    }
    return context.crypto
  }

  private func sealing() async -> (sealer: CirclePostSealer, accountDID: DID)? {
    if let fixedSealing { return fixedSealing }
    guard let context = await encryption?() else { return nil }
    return (CirclePostSealer(crypto: context.crypto, keys: context.keyManager), context.accountDID)
  }

  private func invalidateCachedCapabilities() {
    capabilityGeneration &+= 1
    cachedCapability = nil
    inFlightCapabilities = nil
  }

  func capabilities(forceRefresh: Bool = false) async throws -> CircleCapability {
    if forceRefresh {
      invalidateCachedCapabilities()
    } else {
      if let cached = cachedCapability,
         ContinuousClock.now - cached.fetchedAt < capabilityCacheTTL {
        return cached.value
      }
      if let existing = inFlightCapabilities {
        return try await existing.task.value
      }
    }

    let requestGeneration = capabilityGeneration
    let transport = self.transport
    let task = Task<CircleCapability, any Error> {
      let result = try await transport.capabilities()
      guard result.protocolRevision == CircleConfiguration.protocolRevision else {
        throw CircleError.protocolRevisionMismatch
      }
      return result
    }
    inFlightCapabilities = (generation: requestGeneration, task: task)

    do {
      let result = try await task.value
      if inFlightCapabilities?.generation == requestGeneration {
        inFlightCapabilities = nil
      }
      if capabilityGeneration == requestGeneration, result.isCompatible {
        cachedCapability = CachedCapability(value: result, fetchedAt: ContinuousClock.now)
      }
      return result
    } catch {
      if inFlightCapabilities?.generation == requestGeneration {
        inFlightCapabilities = nil
      }
      throw error
    }
  }

  func retireSpace(_ space: SpaceRef) {
    lifecycleEpoch += 1
    retiredSpaces.insert(space)
    retirementEpochs[space] = lifecycleEpoch
  }

  /// Whether a result for `space` from a request started at epoch `start`
  /// belongs to a retired lifecycle: the Space is retired now, or it was
  /// retired after the request started.
  private func isRetired(_ space: SpaceRef, since start: UInt64) -> Bool {
    retiredSpaces.contains(space) || retirementEpochs[space, default: 0] > start
  }

  /// A page requested after a Space's latest retirement is the AppView's
  /// current view, which lists only Circles this account may read. A Space it
  /// lists again (a member re-added) resumes; owner deletions never do.
  private func restore(_ spaces: [SpaceRef], since start: UInt64) {
    for space in spaces where !deletedSpaces.contains(space) && retirementEpochs[space, default: 0] <= start {
      retiredSpaces.remove(space)
    }
  }

  func requireImages() async throws {
    let result = try await capabilities()
    guard result.isCompatible, result.supportsImages else {
      throw CircleError.invalidParameter("Images are unavailable for this Circle service.")
    }
  }

  func listCircles(cursor: String? = nil) async throws -> CircleListPage {
    let start = lifecycleEpoch
    let page = try await transport.listCircles(cursor: cursor)
    restore(page.circles.map(\.uri), since: start)
    return page
  }

  func getFeed(space: SpaceRef?, cursor: String? = nil) async throws -> CircleFeedPage {
    if let space, retiredSpaces.contains(space) { throw CircleError.accessRemoved }
    let start = lifecycleEpoch
    let page = try await transport.getFeed(space: space, cursor: cursor)
    if let space, isRetired(space, since: start) { throw CircleError.accessRemoved }
    if space == nil { restore(page.items.map(\.circle.uri), since: start) }
    return CircleFeedPage(items: page.items.filter { !isRetired($0.circle.uri, since: start) }, cursor: page.cursor)
  }

  func getPostThread(uri: ATProtocolURI, space: SpaceRef) async throws -> CircleThreadPage {
    guard !retiredSpaces.contains(space) else { throw CircleError.accessRemoved }
    let start = lifecycleEpoch
    let page = try await transport.getPostThread(uri: uri, space: space)
    guard !isRetired(space, since: start) else { throw CircleError.accessRemoved }
    return page
  }

  func listNotifications(cursor: String? = nil) async throws -> CircleNotificationPage {
    let start = lifecycleEpoch
    let page = try await transport.listNotifications(cursor: cursor)
    // The AppView returns notifications only from Circles this account may read now.
    restore(page.notifications.map(\.circle.uri), since: start)
    return CircleNotificationPage(notifications: page.notifications.filter { !isRetired($0.circle.uri, since: start) }, cursor: page.cursor)
  }

  func media(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data {
    guard !retiredSpaces.contains(space) else { throw CircleError.accessRemoved }
    let start = lifecycleEpoch
    try await requireImages()
    let data = try await transport.media(space: space, authorDID: authorDID, cid: cid)
    guard !isRetired(space, since: start) else { throw CircleError.accessRemoved }
    return data
  }

  /// Creates a Circle. Encrypted: the Space is created empty, `memberDIDs`
  /// become the owner's approved list, `v1` is written wrapped to them (spec §6
  /// rule 1), and only then are they granted on the Space ACL, so no member is
  /// ever in a Space without a key.
  func createSpace(
    skey: String, circleId: String, name: String, memberDIDs: [DID], encrypted: Bool = false
  ) async throws -> CircleSummary {
    guard encrypted else {
      return try await transport.createSpace(skey: skey, circleId: circleId, name: name, memberDIDs: memberDIDs)
    }
    let keyManager = try await requireKeyManager()
    let summary = try await transport.createEncryptedSpace(
      skey: skey, circleId: circleId, name: name, migratedFrom: nil
    )
    try await keyManager.createCircle(summary, members: memberDIDs)
    return CircleSummary(
      uri: summary.uri,
      circleId: summary.circleId,
      name: summary.name,
      owner: summary.owner,
      memberCount: memberDIDs.count,
      muted: summary.muted
    )
  }

  func deleteSpace(space: SpaceRef) async throws {
    try await transport.deleteSpace(space: space)
    deletedSpaces.insert(space)
    retireSpace(space)
  }

  private static func deduplicatedDIDs(_ dids: [DID]) -> [DID] {
    var seen: Set<String> = []
    return dids.filter { seen.insert($0.didString()).inserted }
  }

  func addMember(space: SpaceRef, did: DID) async throws {
    try await addMembers(space: space, dids: [did])
  }

  func addMembers(space: SpaceRef, dids: [DID]) async throws {
    // An encrypted Circle needs its key records updated; see `addMembers(circle:dids:)`.
    guard space.spaceType != CircleConfiguration.encryptedSpaceType else {
      throw CircleError.invalidParameter("Encrypted Circles require a key update to add a member.")
    }
    let unique = Self.deduplicatedDIDs(dids)
    guard !unique.isEmpty else { return }
    // Addition is idempotent and never upgrades an existing restricted grant.
    let roster = try await transport.listMembers(space: space)
    let existing = Set(roster.map(\.did))
    let missing = unique.filter { !existing.contains($0) }
    guard !missing.isEmpty else { return }
    if missing.count == 1, let single = missing.first {
      try await transport.addMember(space: space, did: single)
    } else {
      try await transport.addMembers(space: space, dids: missing)
    }
  }

  func removeMember(space: SpaceRef, did: DID) async throws {
    // Removing from an encrypted Circle without rotating would leave the member
    // able to read new posts; see `removeMember(circle:)` (fail closed).
    guard space.spaceType != CircleConfiguration.encryptedSpaceType else {
      throw CircleError.invalidParameter("Encrypted Circles require a key rotation to remove a member.")
    }
    try await transport.removeMember(space: space, did: did)
  }

  /// Adds a member. Encrypted: `CircleKeyManager.addMember`. `includeMissedPosts`
  /// matters only for someone the owner removed earlier.
  func addMember(circle: CircleSummary, did: DID, includeMissedPosts: Bool = false) async throws {
    try await addMembers(circle: circle, dids: [did], includeMissedPosts: includeMissedPosts)
  }

  /// Adds multiple members in a single batch. Plaintext Circles read the server
  /// roster once and grant all new DIDs in one PDS call; encrypted Circles
  /// approve all DIDs and run `finish` once.
  func addMembers(
    circle: CircleSummary, dids: [DID], includeMissedPosts: Bool = false, verifiedEligible: Bool = false
  ) async throws {
    let unique = Self.deduplicatedDIDs(dids)
    guard !unique.isEmpty else { return }
    guard circle.isEncrypted else {
      try await addMembers(space: circle.uri, dids: unique)
      return
    }
    try await requireKeyManager().addMembers(
      circle: circle, dids: unique, includeMissedPosts: includeMissedPosts, verifiedEligible: verifiedEligible)
  }

  /// Removes a member. Encrypted: `CircleKeyManager.removeMember` (the decision
  /// is stored first, then a new key version, then the server's list).
  func removeMember(circle: CircleSummary, did: DID) async throws {
    guard circle.isEncrypted else {
      try await removeMember(space: circle.uri, did: did)
      return
    }
    try await requireKeyManager().removeMember(circle: circle, did: did)
  }

  func listMembers(space: SpaceRef) async throws -> [CircleMember] {
    try await transport.listMembers(space: space)
  }

  // MARK: - Encrypted Circle management (spec §6, §7, §9)

  /// The owner's member list of an encrypted Circle, compared with the server's.
  func memberListState(circle: CircleSummary) async throws -> CircleMemberListState {
    try await requireKeyManager().memberListState(circle: circle)
  }

  /// Whether accounts added from now on see earlier posts.
  func setNewMembersSeeHistory(circle: CircleSummary, _ value: Bool) async throws {
    try await requireKeyManager().setNewMembersSeeHistory(circle: circle, value)
  }

  func confirmMembers(circle: CircleSummary, _ confirmation: CircleMemberConfirmation) async throws {
    try await requireKeyManager().confirmMembers(circle: circle, confirmation)
  }

  /// Takes an account the owner never added out of the server's list.
  func removeUnapproved(circle: CircleSummary, did: DID) async throws {
    try await requireKeyManager().removeUnapproved(circle: circle, did: did)
  }

  /// Puts a member the server dropped back on its list.
  func restoreMissing(circle: CircleSummary, did: DID) async throws {
    try await requireKeyManager().restoreMissing(circle: circle, did: did)
  }

  func replaceUnrecordedKey(circle: CircleSummary) async throws {
    try await requireKeyManager().replaceUnrecordedKey(circle: circle)
  }

  private static let maxConcurrentResumes = 4
  private static let maxConcurrentEligibilityChecks = 4

  /// Finishes open member and key changes in every encrypted Circle this
  /// account owns and says which ones need the owner's attention. Run on launch
  /// and after a device or recovery method lost access. Without a saved member
  /// list anywhere, nothing but that check goes over the network. Owned Circles
  /// resume with bounded concurrency (max 4 in flight); a Circle that fails is
  /// left out and tried again on the next run without affecting others.
  func resumeOwnedCircles() async -> [CircleAttention] {
    guard let crypto = try? await requireCrypto(), let manager = try? await requireKeyManager() else { return [] }
    do {
      let ids = Set(try await crypto.circleIDsWithRoster())
      guard !ids.isEmpty else { return [] }
      let owner = manager.ownerDID
      let owned = try await allCircles().filter {
        $0.isEncrypted && $0.owner == owner && ids.contains($0.circleId.description)
      }
      guard !owned.isEmpty else { return [] }
      let maxConcurrent = Self.maxConcurrentResumes
      var attentionByIndex = Array<CircleAttention?>(repeating: nil, count: owned.count)
      await withTaskGroup(of: (Int, CircleAttention?).self) { group in
        var nextIndex = 0
        while nextIndex < min(maxConcurrent, owned.count) {
          let index = nextIndex
          let circle = owned[index]
          group.addTask {
            do {
              let roster = try await manager.resume(circle: circle)
              let announced = try await manager.announceUnapproved(circle: circle, roster: roster)
              return (index, CircleAttention(circle: circle, roster: roster, newlyListed: announced))
            } catch {
              Self.logger.notice(
                "Circles: resuming deferred (\(String(describing: type(of: error)), privacy: .public))")
              return (index, nil)
            }
          }
          nextIndex += 1
        }
        while let (index, attention) = await group.next() {
          attentionByIndex[index] = attention
          if nextIndex < owned.count {
            let idx = nextIndex
            let circle = owned[idx]
            group.addTask {
              do {
                let roster = try await manager.resume(circle: circle)
                let announced = try await manager.announceUnapproved(circle: circle, roster: roster)
                return (idx, CircleAttention(circle: circle, roster: roster, newlyListed: announced))
              } catch {
                Self.logger.notice(
                  "Circles: resuming deferred (\(String(describing: type(of: error)), privacy: .public))")
                return (idx, nil)
              }
            }
            nextIndex += 1
          }
        }
      }
      return attentionByIndex.compactMap { $0 }
    } catch {
      Self.logger.notice(
        "Circles: could not look up owned Circles (\(String(describing: type(of: error)), privacy: .public))")
      return []
    }
  }

  private static let maxListPages = 10

  private func allCircles() async throws -> [CircleSummary] {
    var circles: [CircleSummary] = []
    var cursor: String?
    for _ in 0..<Self.maxListPages {
      let page = try await listCircles(cursor: cursor)
      circles.append(contentsOf: page.circles)
      guard let next = page.cursor, !next.isEmpty else { break }
      cursor = next
    }
    return circles
  }

  /// Which of `dids` have verified keys a Circle key can be wrapped to (D16),
  /// and why the others do not. Nothing is written. Checks run with bounded
  /// concurrency (max 4 in flight) while preserving input order. A refusal can
  /// be transient, so callers present it as retryable.
  func eligibility(dids: [DID]) async throws -> (
    eligible: [DID], ineligible: [(DID, reason: String)]
  ) {
    let crypto = try await requireCrypto()
    // The owner must be able to open their own mailbox before a Space is
    // created, also for a Circle that starts empty.
    _ = try await crypto.circleIDsWithRoster()
    guard !dids.isEmpty else { return ([], []) }
    let maxConcurrent = Self.maxConcurrentEligibilityChecks
    var results = Array<(did: DID, check: CircleRecipientCheck)?>(repeating: nil, count: dids.count)
    try await withThrowingTaskGroup(of: (Int, DID, CircleRecipientCheck).self) { group in
      var nextIndex = 0
      while nextIndex < min(maxConcurrent, dids.count) {
        let index = nextIndex
        let did = dids[index]
        group.addTask {
          let check = try await crypto.checkCircleKeyRecipient(did: did.didString())
          return (index, did, check)
        }
        nextIndex += 1
      }
      while let (index, did, check) = try await group.next() {
        results[index] = (did, check)
        if nextIndex < dids.count {
          let idx = nextIndex
          let nextDID = dids[idx]
          group.addTask {
            let nextCheck = try await crypto.checkCircleKeyRecipient(did: nextDID.didString())
            return (idx, nextDID, nextCheck)
          }
          nextIndex += 1
        }
      }
    }
    var eligible: [DID] = []
    var ineligible: [(DID, reason: String)] = []
    for entry in results.compactMap({ $0 }) {
      if entry.check.canReceiveKey {
        eligible.append(entry.did)
      } else {
        ineligible.append((entry.did, reason: entry.check.reason ?? ""))
      }
    }
    return (eligible, ineligible)
  }

  /// §6 rule 7: owner-triggered rotation to `vN+1`.
  func rotateKey(circle: CircleSummary) async throws {
    try await requireKeyManager().rotate(circle: circle)
  }

  func pendingRewraps(circle: CircleSummary) async throws -> [(did: String, reason: String)] {
    try await requireKeyManager().pendingRewraps(circle: circle)
  }

  func retryPendingRewraps(circle: CircleSummary) async throws {
    try await requireKeyManager().retryPendingRewraps(circle: circle)
  }

  /// §6 rules 5–6 on the owner's device (launch / management appear).
  func reconcileEpochs(circle: CircleSummary) async throws {
    try await requireKeyManager().reconcileEpochs(circle: circle)
  }

  /// The new Space of an unfinished upgrade from `old`, if this device started one.
  func pendingUpgradeTarget(from old: CircleSummary) async throws -> CircleSummary? {
    guard let uri = try await requireKeyManager().pendingMigrationTarget(from: old) else { return nil }
    return CircleSummary(
      uri: try SpaceRef(uriString: uri), circleId: old.circleId, name: old.name,
      owner: old.owner, memberCount: nil, muted: false
    )
  }

  /// D17 upgrade of the plaintext Circle `old`, steps 1–4 (the caller
  /// activates the returned Space, step 5):
  /// 1. create a `blue.catbird.circle.encrypted` Space with the same `circleId`
  ///    and name and `metadata.migratedFrom = old`; then record the `__migration__` marker and the plan (`eligible`, step 2);
  /// 2. store the plan's members as the approved list and write `v1` to them;
  /// 3. grant each of them on the new ACL (open in the list until granted);
  /// 4. write `migratedTo` on the old Space's metadata.
  /// A failure in steps 2–4 throws `CircleUpgradeIncompleteError`. Calling
  /// again with its `target` resumes from the persisted plan: `eligible` is
  /// then ignored, so the grants are exactly `v1`'s recipients, never a freshly
  /// computed set. `migratedTo` is written only after every one of them is in.
  /// Old plaintext posts stay in the old Space.
  func upgradeToEncrypted(
    from old: CircleSummary, eligible: [DID], resuming target: CircleSummary? = nil
  ) async throws -> CircleSummary {
    guard !old.isEncrypted else {
      throw CircleError.invalidParameter("This Circle is already encrypted.")
    }
    let keyManager = try await requireKeyManager()
    // The old record carries `createdAt` for step 4; it is never invented.
    guard let oldMetadata = try await transport.getMetadata(space: old.uri) else {
      throw CircleError.invalidResponse
    }
    if target == nil, oldMetadata.migratedTo != nil {
      throw CircleError.invalidParameter("This Circle was already upgraded.")
    }
    let new: CircleSummary
    if let target {
      new = target
    } else {
      let skey = await TIDGenerator.shared.nextStr()
      new = try await transport.createEncryptedSpace(
        skey: skey,
        circleId: old.circleId.description,
        name: old.name,
        migratedFrom: old.uri
      )
    }
    var members = eligible
    do {
      if target == nil {
        try await keyManager.markMigrationIncomplete(from: old, to: new)
        try await keyManager.setMigrationPlan(circle: new, eligible: eligible, step: 2)
      } else {
        guard let plan = try await keyManager.migrationPlan(circle: new) else {
          throw CircleError.invalidResponse
        }
        members = plan.eligible
      }
      // Steps 2 and 3. On resume only what the approved list still needs is
      // done, so nobody outside the plan is ever granted.
      try await keyManager.createCircle(new, members: members)
      try await keyManager.setMigrationPlan(circle: new, eligible: members, step: 4)
      // Step 4, only once every one of them is in.
      try await transport.putMetadata(space: old.uri, metadata: oldMetadata.with(migratedTo: new.uri))
    } catch {
      throw CircleUpgradeIncompleteError(target: new, underlying: circleError(from: error))
    }
    // The upgrade is complete. A marker left by a Keychain failure only makes a
    // later retry repeat step 4 (idempotent) and clear it then.
    try? await keyManager.clearMigrationMarkers(from: old, to: new)
    return CircleSummary(
      uri: new.uri, circleId: new.circleId, name: new.name, owner: new.owner,
      memberCount: members.count, muted: new.muted
    )
  }

  func updatePreferences(space: SpaceRef, muted: Bool) async throws -> Bool {
    try await transport.updatePreferences(space: space, muted: muted)
  }

  /// Files a report with the Circle AppView. The app reports Circle posts to
  /// Catbird's moderation service instead (`CircleReportView`); this path
  /// stays for the AppView endpoint. It never discloses decryption keys:
  /// Catbird's operator does not read Circle content.
  func report(
    post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String? = nil, cid: CID? = nil
  ) async throws -> UUID {
    try await transport.report(post: post, circle: circle, reason: reason, details: details)
  }

  func report(
    post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String? = nil, cid: CIDString?
  ) async throws -> UUID {
    try await transport.report(post: post, circle: circle, reason: reason, details: details)
  }

  private func activeAccountDID() async -> DID? {
    if let fixedSealing { return fixedSealing.accountDID }
    return await encryption?()?.accountDID
  }

  func activateCircle(space: SpaceRef) async throws -> CircleSummary {
    try await transport.activateCircle(space: space)
  }

  /// Plaintext Circle: an `app.bsky.feed.post` via the transport. Encrypted
  /// Circle (spec §4.5): seal under the latest key (`CirclePostSealer`, D13)
  /// and write a `blue.catbird.circle.post` at the rkey bound into the AAD.
  /// Every failure on the encrypted path throws; nothing ever falls back to a
  /// plaintext or public write.
  func publishPost(destination: CircleSummary, draft: CirclePostDraft) async throws -> ATProtocolURI {
    try await publish(destination: destination, draft: draft).uri
  }

  /// `publishPost`, also reporting a §4.4 repost. After an encrypted publish
  /// the server's latest key version is re-read; if the post was sealed under
  /// an older key, it is re-sealed under the latest one with a fresh rkey,
  /// published, and the stale record deleted. At most one retry; a failed
  /// retry keeps the original post (it was accepted and stays readable to
  /// members holding its key).
  func publish(destination: CircleSummary, draft: CirclePostDraft) async throws -> CirclePublishResult {
    guard destination.isEncrypted else {
      guard draft.encryptedMedia.isEmpty else {
        throw CircleError.invalidParameter("Encrypted attachments can only be posted to an encrypted Circle.")
      }
      let uri = try await transport.publishPost(destination: destination, draft: draft)
      return CirclePublishResult(uri: uri, repostedAfterKeyRefresh: false)
    }
    guard let sealing = await sealing() else { throw CircleError.encryptionUnavailable }
    let first = try await sealAndWrite(destination: destination, draft: draft, sealing: sealing)

    // §4.4 race backstop (I7). The post is already written; a failed check is
    // logged and reported (`keyCheckFailed`), never swallowed.
    let latest: Int
    do {
      latest = try await transport.getKeys(space: destination.uri, sinceVersion: first.keyVersion).latestKeyVersion
    } catch {
      Self.logger.warning(
        "Circles: the post-publish key check failed (\(String(describing: type(of: error)), privacy: .public)); the post may need reposting"
      )
      return CirclePublishResult(uri: first.uri, repostedAfterKeyRefresh: false, keyCheckFailed: true)
    }
    guard latest > first.keyVersion else {
      return CirclePublishResult(uri: first.uri, repostedAfterKeyRefresh: false)
    }
    let refreshed = CircleSummary(
      uri: destination.uri, circleId: destination.circleId, name: destination.name, owner: destination.owner,
      memberCount: destination.memberCount, muted: destination.muted, latestKeyVersion: latest
    )
    let second: (uri: ATProtocolURI, postURI: ATProtocolURI, keyVersion: Int)
    do {
      second = try await sealAndWrite(destination: refreshed, draft: draft, sealing: sealing)
    } catch {
      Self.logger.error(
        "Circles: repost after key refresh failed (\(String(describing: type(of: error)), privacy: .public))"
      )
      return CirclePublishResult(uri: first.uri, repostedAfterKeyRefresh: false)
    }
    do {
      try await transport.deleteEncryptedPost(uri: first.postURI, circle: destination)
    } catch {
      Self.logger.error(
        "Circles: deleting the stale post failed (\(String(describing: type(of: error)), privacy: .public))"
      )
    }
    return CirclePublishResult(uri: second.uri, repostedAfterKeyRefresh: true)
  }

  /// Seals `draft` under the latest key at a fresh rkey and writes it.
  private func sealAndWrite(
    destination: CircleSummary, draft: CirclePostDraft, sealing: (sealer: CirclePostSealer, accountDID: DID)
  ) async throws -> (uri: ATProtocolURI, postURI: ATProtocolURI, keyVersion: Int) {
    let rkey = await TIDGenerator.shared.nextTID().description
    let postURI = try CirclePostSealer.canonicalPostURI(authorDID: sealing.accountDID, rkey: rkey)
    let sealed: (recordJSON: String, attachments: [Blob])
    do {
      sealed = try await sealing.sealer.seal(
        draft: draft, media: draft.encryptedMedia, circle: destination,
        authorDID: sealing.accountDID, postURI: postURI
      )
    } catch let error as CircleError {
      throw error
    } catch {
      throw Self.postingKeyError(error)
    }
    guard let keyVersion = CircleKeyManager.recordHeader(fromRecordJSON: sealed.recordJSON)?.keyVersion else {
      throw CircleError.encryptionUnavailable
    }
    // The server's answer may use the space URI form; crypto used `postURI`.
    let uri = try await transport.publishEncryptedPost(
      destination: destination, postURI: postURI, recordJSON: sealed.recordJSON
    )
    return (uri, postURI, keyVersion)
  }


  func like(post: AppBskyFeedDefs.PostView, circle: CircleSummary) async throws -> ATProtocolURI {
    try await transport.like(post: post, circle: circle)
  }

  /// Deletes the account's own post from the collection it was written to.
  /// Encrypted posts have their own collection, and a delete naming the
  /// ordinary one succeeds without removing them.
  func deletePost(uri: ATProtocolURI, circle: CircleSummary) async throws {
    guard uri.collection == CirclePostSealer.postCollection else {
      return try await transport.deletePost(uri: uri, circle: circle)
    }
    guard let author = uri.authorDID, let rkey = uri.recordKey else {
      throw CircleError.invalidParameter("This post's address names no post.")
    }
    // The server may have answered with the space form of the address.
    let postURI = try CirclePostSealer.canonicalPostURI(authorDID: DID(didString: author), rkey: rkey)
    try await transport.deleteEncryptedPost(uri: postURI, circle: circle)
  }

  func deleteLike(uri: ATProtocolURI, circle: CircleSummary) async throws {
    try await transport.deleteLike(uri: uri, circle: circle)
  }
}

extension BlueCatbirdCircleMetadata {
  /// A copy with `migratedTo` replaced, every other field kept.
  func with(migratedTo value: SpaceRef) -> BlueCatbirdCircleMetadata {
    BlueCatbirdCircleMetadata(
      circleId: circleId, name: name, createdAt: createdAt, migratedFrom: migratedFrom,
      migratedTo: value, historyForNewMembers: historyForNewMembers, encryption: encryption
    )
  }
}
