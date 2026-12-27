import Foundation
import Petrel
import PetrelCatbird

extension GatewayCircleTransport {
  func listStories(space: SpaceRef?, cursor: String?) async throws -> CircleStoryPage {
    let parameters = BlueCatbirdCircleListStories.Parameters(space: space, limit: 50, cursor: cursor)
    let data = try await storyQuery(
      BlueCatbirdCircleListStories.typeIdentifier, parameters.asQueryItems(),
      errorType: BlueCatbirdCircleListStories.Error.self)
    return try CircleStoryRecord.page(fromResponse: data)
  }

  func putStoryHalf(_ upload: CircleStoryHalfUpload) async throws {
    try await requireOwnRepo(upload.story)
    try await storyProcedure(
      BlueCatbirdCirclePutStoryHalf.typeIdentifier,
      [
        "space": upload.space.uriString(),
        "story": upload.story.uriString(),
        "createdAt": upload.createdAt,
        "expiresAt": upload.expiresAt,
        "authorEpochHead": ["$bytes": upload.authorEpochHead.base64EncodedString()],
        "serviceHalfCommitment": ["$bytes": upload.serviceHalfCommitment.base64EncodedString()],
        "serviceHalf": ["$bytes": upload.serviceHalf.base64EncodedString()]
      ])
  }

  func getStoryHalf(space: SpaceRef, story: ATProtocolURI) async throws -> CircleStoryHalf {
    let parameters = BlueCatbirdCircleGetStoryHalf.Parameters(space: space, story: story)
    let data = try await storyQuery(
      BlueCatbirdCircleGetStoryHalf.typeIdentifier, parameters.asQueryItems(),
      errorType: BlueCatbirdCircleGetStoryHalf.Error.self)
    guard let output = try? JSONDecoder().decode(BlueCatbirdCircleGetStoryHalf.Output.self, from: data)
    else { throw CircleError.invalidResponse }
    return CircleStoryHalf(half: output.serviceHalf.data, serverTime: output.serverTime.date)
  }

  func endStory(space: SpaceRef, story: ATProtocolURI) async throws {
    try await requireOwnRepo(story)
    try await storyProcedure(
      BlueCatbirdCircleEndStory.typeIdentifier,
      ["space": space.uriString(), "story": story.uriString()])
  }

  func uploadStoryPicture(_ ciphertext: Data) async throws -> Blob {
    let (code, output) = try await client.com.atproto.repo.uploadBlob(
      data: ciphertext, mimeType: CircleMediaSealer.ciphertextMimeType, stripMetadata: false)
    guard code == 200, let blob = output?.blob else { throw CircleStoryError.network }
    return blob
  }

  func publishStoryRecord(space: SpaceRef, story: ATProtocolURI, recordJSON: String) async throws {
    let body: Data
    do {
      let repo = try await requireOwnRepo(story)
      let create = try Self.rawBody(
        fields: [
          ("$type", "com.atproto.space.applyWrites#create"),
          ("collection", CircleStoryRecord.collection),
          ("rkey", story.recordKey ?? "")
        ],
        rawMember: "value",
        rawJSON: recordJSON)
      body = try Self.rawBody(
        fields: [("space", space.uriString()), ("repo", repo), ("validate", false)],
        rawMember: "writes",
        rawJSON: "[" + (String(bytes: create, encoding: .utf8) ?? "") + "]")
    } catch {
      throw CircleStoryWriteError.rejected
    }
    let data: Data
    do {
      data = try await rawXRPC.procedure("com.atproto.space.applyWrites", body: body)
    } catch {
      throw Self.writeError(error)
    }
    let output = try? JSONDecoder().decode(ComAtprotoSpaceApplyWrites.Output.self, from: data)
    guard output?.results?.first != nil else { throw CircleStoryWriteError.unknown }
  }

  func storyRecordExists(space: SpaceRef, story: ATProtocolURI) async throws -> Bool {
    let repo = try await requireOwnRepo(story)
    guard let rkey = story.recordKey else { throw CircleError.invalidResponse }
    let input = ComAtprotoSpaceGetRecord.Parameters(
      space: space,
      repo: try DID(didString: repo),
      collection: try NSID(nsidString: CircleStoryRecord.collection),
      rkey: try RecordKey(keyString: rkey))
    do {
      _ = try await storyQuery(
        ComAtprotoSpaceGetRecord.typeIdentifier, input.asQueryItems(),
        errorType: ComAtprotoSpaceGetRecord.Error.self)
      return true
    } catch let error as ATProtoError<ComAtprotoSpaceGetRecord.Error> where error.error == .recordNotFound {
      return false
    }
  }

  func storyRecords(space: SpaceRef, cursor: String?) async throws
    -> (records: [CircleStoryStoredRecord], cursor: String?)
  {
    let repo = try await repoDID()
    let input = ComAtprotoSpaceListRecords.Parameters(
      space: space,
      repo: try DID(didString: repo),
      collection: try NSID(nsidString: CircleStoryRecord.collection),
      limit: 100,
      cursor: cursor)
    let data = try await storyQuery(
      ComAtprotoSpaceListRecords.typeIdentifier, input.asQueryItems(),
      errorType: ComAtprotoSpaceListRecords.Error.self)
    return try CircleStoryRecord.storedRecords(fromResponse: data, authorDID: repo)
  }

  static let maxStoryDeleteBatchSize = 100

  func deleteStoryRecord(space: SpaceRef, story: ATProtocolURI) async throws {
    try await deleteStoryRecords(space: space, stories: [story])
  }

  func deleteStoryRecords(space: SpaceRef, stories: [ATProtocolURI]) async throws {
    guard !stories.isEmpty else { return }
    let repo = try await repoDID()
    for story in stories {
      guard !story.isSpace, story.collection == CircleStoryRecord.collection, story.authority == repo else {
        throw CircleStoryError.notOwner
      }
    }
    var index = stories.startIndex
    while index < stories.endIndex {
      try Task.checkCancellation()
      let nextIndex =
        stories.index(index, offsetBy: Self.maxStoryDeleteBatchSize, limitedBy: stories.endIndex) ?? stories.endIndex
      let writes = stories[index..<nextIndex].map { story in
        [
          "$type": "com.atproto.space.applyWrites#delete",
          "collection": CircleStoryRecord.collection,
          "rkey": story.recordKey ?? ""
        ]
      }
      let writesData = try JSONSerialization.data(withJSONObject: writes)
      let body = try Self.rawBody(
        fields: [("space", space.uriString()), ("repo", repo), ("validate", false)],
        rawMember: "writes",
        rawJSON: String(bytes: writesData, encoding: .utf8) ?? "[]")
      _ = try await rawXRPC.procedure("com.atproto.space.applyWrites", body: body)
      index = nextIndex
    }
  }

  /// Ciphertext straight from the service. Unlike `media`, nothing about it
  /// depends on photo support, and no response stays in the URL cache.
  func storyMedia(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data {
    let parameters = BlueCatbirdCircleGetMedia.Parameters(space: space, did: authorDID, cid: CIDString(cid))
    // A picture may be larger than the default response cap.
    let limits = NetworkResponseLimits(
      maximumWireBytes: CircleStoryRecord.maxPictureBytes,
      maximumDecodedBytes: CircleStoryRecord.maxPictureBytes)
    return try await NetworkService.withResponseLimits(limits) {
      try await storyQuery(
        BlueCatbirdCircleGetMedia.typeIdentifier, parameters.asQueryItems(),
        errorType: BlueCatbirdCircleGetMedia.Error.self, accept: "*/*")
    }
  }

  // MARK: Plumbing

  /// A story's address names the account that posted it; after an account
  /// switch nothing is written for the other one.
  @discardableResult
  private func requireOwnRepo(_ story: ATProtocolURI) async throws -> String {
    let repo = try await repoDID()
    guard !story.isSpace, story.collection == CircleStoryRecord.collection, story.authority == repo else {
      throw CircleStoryError.notOwner
    }
    return repo
  }

  static func writeError(_ error: any Error) -> CircleStoryWriteError {
    // 408 says the server gave up waiting, not that nothing happened.
    if let xrpc = error as? ATProtoXRPCError, (400..<500).contains(xrpc.statusCode), xrpc.statusCode != 408 {
      return .rejected
    }
    return .unknown
  }

  private func storyProcedure(_ nsid: String, _ input: [String: Any]) async throws {
    let body = try JSONSerialization.data(withJSONObject: input, options: .withoutEscapingSlashes)
    do {
      _ = try await rawXRPC.procedure(nsid, body: body)
    } catch {
      throw Self.writeError(error)
    }
  }

  /// A GET whose response is removed from the URL cache at once.
  private func storyQuery<E: ATProtoErrorType>(
    _ endpoint: String, _ queryItems: [URLQueryItem], errorType: E.Type, accept: String = "application/json"
  ) async throws -> Data {
    let network = await client.networkService
    let request = try await network.createURLRequest(
      endpoint: endpoint, method: "GET", headers: ["Accept": accept], body: nil, queryItems: queryItems)
    defer { URLCache.shared.removeCachedResponse(for: request) }
    let proxy = await network.getServiceDID(for: endpoint).map { ["atproto-proxy": $0] }
    let (data, response) = try await network.performRequestReturningHTTPErrorResponses(
      request, skipTokenRefresh: false, additionalHeaders: proxy)
    guard (200...299).contains(response.statusCode) else {
      if let declared = ATProtoErrorParser.parse(data: data, statusCode: response.statusCode, errorType: errorType) {
        throw declared
      }
      throw ATProtoErrorParser.parseGeneric(data: data, statusCode: response.statusCode)
        ?? CircleError.invalidResponse
    }
    return data
  }
}
