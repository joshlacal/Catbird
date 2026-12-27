import CatbirdMLSCore
import Foundation
import Petrel

/// Approved members a story would not reach. Nobody can be added later.
struct CircleStoryExclusions: Sendable, Equatable {
  struct Account: Sendable, Equatable {
    let did: String
    /// Their keys could not be looked up just now.
    let unreachable: Bool
  }

  let excluded: [Account]
  /// Approved but no longer on the server's list.
  let missing: [String]

  var isEmpty: Bool { excluded.isEmpty && missing.isEmpty }
}

enum CircleStoryPostResult: Equatable, Sendable {
  case posted(ATProtocolURI)
  /// The owner chose not to post without everyone.
  case cancelled
}

extension CircleStoryService {
  /// Posts `jpeg` as a story that ends in 24 hours. Every call uses a new
  /// record key and seals again, so a retry is a call. `confirm` is asked
  /// before the half or the record are sent if anyone would be left out.
  ///
  /// Throws `CircleStoryError`, the `CircleError` that Circle posting uses
  /// for member list and key problems, or cancellation.
  func post(
    jpeg: Data, width: Int, height: Int, alt: String? = nil, to circle: CircleSummary,
    confirm: @Sendable (CircleStoryExclusions) async -> Bool,
    unconfirmed: @Sendable (ATProtocolURI) async -> Void = { _ in }
  ) async throws -> CircleStoryPostResult {
    let token = currentGeneration
    try await dependencies.authorizePosting()
    try check(token)
    let capability = try await dependencies.capability()
    try check(token)
    guard capability.isCompatible, capability.supportsStories, capability.supportsEncryptedPosts else {
      throw CircleStoryError.unavailable
    }
    guard circle.isEncrypted, circle.owner.didString() == accountDID else { throw CircleStoryError.notOwner }

    let normalizedAlt = alt?.trimmingCharacters(in: .whitespacesAndNewlines)
    let picture = StoryPicture(
      jpeg: jpeg, width: width, height: height, alt: normalizedAlt?.isEmpty == false ? normalizedAlt : nil)
    let prepared = try await prepare(picture, circle: circle, token: token)

    let (media, story, outcome) = (prepared.media, prepared.story, prepared.outcome)
    let exclusions = CircleStoryExclusions(
      excluded: outcome.excluded.map {
        .init(did: $0.did, unreachable: outcome.unreachable.contains($0.did))
      },
      missing: outcome.missing
    )
    if !exclusions.isEmpty {
      let proceed = await confirm(exclusions)
      try check(token)
      guard proceed else { return .cancelled }
    }

    let record = try CircleStoryRecord.json(
      circleID: circle.circleId.description, createdAt: outcome.createdAt, expiresAt: outcome.expiresAt,
      sealedJSON: outcome.sealedJSON, picture: media.blob)
    let upload = CircleStoryHalfUpload(
      space: circle.uri, story: story, createdAt: outcome.createdAt, expiresAt: outcome.expiresAt,
      authorEpochHead: outcome.authorEpochHead, serviceHalfCommitment: outcome.serviceHalfCommitment,
      serviceHalf: outcome.serviceHalf)

    // Recorded first, so a switch or a quit is cleared up at the next refresh.
    let id = story.uriString()
    let space = circle.uri.uriString()
    busy.insert(id)
    defer { busy.remove(id) }
    store.setPending(.resolve, story: id, space: space)

    try await sendHalf(upload, token: token)
    do {
      try await writeRecord(record, space: circle.uri, story: story, token: token)
    } catch CircleStoryError.postUnconfirmed {
      await unconfirmed(story)
      throw CircleStoryError.postUnconfirmed
    }
    store.setPending(nil, story: id, space: space)
    postChange()
    return .posted(story)
  }

  /// What became of a story whose write could not be confirmed: true when it
  /// is posted, false when it never landed and was ended, nil while the server
  /// still can't say.
  func settle(unconfirmed story: ATProtocolURI, in space: SpaceRef) async throws -> Bool? {
    let token = currentGeneration
    let id = story.uriString()
    busy.insert(id)
    defer { busy.remove(id) }
    let found = await recordExists(space: space, story: story, token: token)
    try check(token)
    switch found {
    case true?:
      store.setPending(nil, story: id, space: space.uriString())
      postChange()
    case false?:
      await endUnpublished(story, space: space, token: token)
    case nil:
      break
    }
    return found
  }

  private struct StoryPicture: Sendable {
    let jpeg: Data
    let width: Int
    let height: Int
    let alt: String?
  }

  private struct PreparedStory {
    let media: CircleEncryptedMedia
    let story: ATProtocolURI
    let outcome: CircleStorySealOutcome
  }

  private struct PreparationInputs {
    let context: CircleStoryContext
    let media: CircleEncryptedMedia
    let audience: CircleStoryAudience
  }

  private enum PreparationPart: Sendable {
    case serverTimeSynced
    case media(CircleEncryptedMedia)
    case audience(CircleStoryAudience)
  }

  /// Encrypts and uploads the picture, then seals the story under a new key.
  private func prepare(
    _ picture: StoryPicture, circle: CircleSummary, token: UInt64
  ) async throws -> PreparedStory {
    do {
      let inputs = try await fetchPreparationInputs(picture, circle: circle, token: token)
      try check(token)
      let rkey = await dependencies.newRecordKey()
      try check(token)
      let story = try CircleStoryRecord.storyURI(authorDID: accountDID, rkey: rkey)
      let outcome = try await inputs.context.crypto.sealStory(
        try draft(circle: circle, story: story, media: inputs.media, audience: inputs.audience))
      try check(token)
      return PreparedStory(media: inputs.media, story: story, outcome: outcome)
    } catch let error as CircleStoryError {
      try check(token)
      throw error
    } catch {
      try check(token)
      throw Self.preparationError(error)
    }
  }

  private func fetchPreparationInputs(
    _ picture: StoryPicture, circle: CircleSummary, token: UInt64
  ) async throws -> PreparationInputs {
    guard let context = await dependencies.context() else { throw CircleError.encryptionUnavailable }
    try check(token)
    let transport = dependencies.transport
    let upload: @Sendable (Data, String) async throws -> Blob = { [self] ciphertext, _ in
      try self.check(token)
      guard ciphertext.count <= CircleStoryRecord.maxPictureBytes else { throw CircleStoryError.pictureTooLarge }
      let blob = try await transport.uploadStoryPicture(ciphertext)
      try self.check(token)
      return blob
    }
    return try await withThrowingTaskGroup(of: PreparationPart.self) { group in
      group.addTask { [self] in
        try self.check(token)
        // The server's time, never the device's.
        let time = try await transport.listStories(space: circle.uri, cursor: nil).serverTime
        try self.check(token)
        self.dependencies.clock.sync(serverTime: time)
        return .serverTimeSynced
      }
      group.addTask { [self] in
        try self.check(token)
        let encrypted = try await CircleMediaSealer.encryptAndUpload(
          jpeg: picture.jpeg, alt: picture.alt, width: picture.width, height: picture.height, upload: upload)
        try self.check(token)
        return .media(encrypted)
      }
      group.addTask { [self] in
        try self.check(token)
        let resolved = try await context.audience(circle)
        try self.check(token)
        return .audience(resolved)
      }
      var syncedServerTime = false
      var media: CircleEncryptedMedia?
      var audience: CircleStoryAudience?
      for try await part in group {
        switch part {
        case .serverTimeSynced: syncedServerTime = true
        case .media(let value): media = value
        case .audience(let value): audience = value
        }
      }
      guard syncedServerTime, let media, let audience else { throw CircleStoryError.postFailed }
      return PreparationInputs(context: context, media: media, audience: audience)
    }
  }

  private func draft(
    circle: CircleSummary, story: ATProtocolURI, media: CircleEncryptedMedia, audience: CircleStoryAudience
  ) throws -> CircleStoryDraft {
    guard let now = serverNow(), let cid = media.blob.ref?.cid.string ?? media.blob.cid else {
      throw CircleStoryError.postFailed
    }
    // Whole milliseconds, as the signed strings carry them.
    let createdAt = Date(timeIntervalSince1970: (now.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
    return CircleStoryDraft(
      circleID: circle.circleId.description,
      spaceURI: circle.uri.uriString(),
      storyURI: story.uriString(),
      createdAt: createdAt,
      expiresAt: createdAt.addingTimeInterval(CircleStoryRecord.lifetime),
      picture: CircleStoryPictureKey(
        cid: cid, key: media.key, iv: media.iv, sha256: media.sha256, mimeType: media.mimeType, alt: media.alt,
        width: media.width.map(UInt32.init), height: media.height.map(UInt32.init)),
      serverMemberDIDs: audience.memberDIDs,
      serverHighestKeyVersion: audience.highestKeyVersion,
      now: now
    )
  }

  /// A lost answer gets the same request again; ending first would refuse it.
  private func sendHalf(_ upload: CircleStoryHalfUpload, token: UInt64) async throws {
    var mayBeStored = false
    for attempt in 0..<Self.attempts {
      try check(token)
      do {
        try await dependencies.transport.putStoryHalf(upload)
        try check(token)
        return
      } catch CircleStoryWriteError.unknown {
        mayBeStored = true
        try await pause(after: attempt)
      } catch CircleStoryWriteError.rejected {
        break
      }
    }
    try check(token)
    let id = upload.story.uriString()
    if mayBeStored {
      await endUnpublished(upload.story, space: upload.space, token: token)
    } else {
      store.setPending(nil, story: id, space: upload.space.uriString())
    }
    throw mayBeStored ? CircleStoryError.network : CircleStoryError.postFailed
  }

  private func writeRecord(_ record: String, space: SpaceRef, story: ATProtocolURI, token: UInt64) async throws {
    try check(token)
    let failure: CircleStoryWriteError
    do {
      try await dependencies.transport.publishStoryRecord(space: space, story: story, recordJSON: record)
      try check(token)
      return
    } catch let error as CircleStoryWriteError {
      failure = error
    } catch {
      failure = .unknown
    }
    try check(token)
    // Even a refusal is looked up: a request the network layer repeated is
    // refused because the first one landed.
    switch await recordExists(space: space, story: story, token: token) {
    case true?:
      return
    case nil where failure == .unknown:
      try check(token)
      scheduleRetry(token: token)
      throw CircleStoryError.postUnconfirmed
    default:
      await endUnpublished(story, space: space, token: token)
      throw CircleStoryError.postFailed
    }
  }

  /// Nil when the server could not say.
  private func recordExists(space: SpaceRef, story: ATProtocolURI, token: UInt64) async -> Bool? {
    for attempt in 0..<Self.attempts {
      guard currentGeneration == token else { return nil }
      if let found = try? await dependencies.transport.storyRecordExists(space: space, story: story) {
        return found
      }
      try? await pause(after: attempt)
    }
    return nil
  }

  /// Member list and key problems read as they do when posting to a Circle.
  private static func preparationError(_ error: any Error) -> any Error {
    switch error {
    case is CancellationError: error
    case is CircleCryptoError, is CircleError: CircleService.postingKeyError(error)
    default: CircleStoryError.network
    }
  }
}
