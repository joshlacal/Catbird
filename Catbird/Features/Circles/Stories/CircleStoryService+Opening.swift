import CatbirdMLSCore
import Foundation
import Petrel

/// A decoded story. Lives only as long as whoever shows it holds it.
struct CircleStoryImage: @unchecked Sendable {
  let image: PlatformImage
  let alt: String?
}

extension CircleStoryService {
  /// Half, open, ciphertext, check and decrypt, decode at `maxPixelSize`.
  /// Nothing is cached or written. Throws `CircleStoryError` or cancellation.
  func open(_ story: CircleStory, maxPixelSize: Int) async throws -> CircleStoryImage {
    let token = currentGeneration
    do {
      let picture = try await load(story, maxPixelSize: maxPixelSize, token: token)
      try check(token)
      try requireRunning(story)
      return picture
    } catch {
      try check(token)
      let failure = Self.viewingError(error)
      if !(error is CircleStoryError) {
        Self.logger.notice("Opening a story failed (\(CircleErrorLabel.text(for: error), privacy: .public))")
      }
      // Past its end, every other failure is just "ended".
      if let now = serverNow(), story.endsAt <= now { throw CircleStoryError.ended }
      // The next listing brings the Circle back if access returns.
      if failure == .accessRemoved { forget(space: story.circle.uri) }
      throw failure
    }
  }

  private func requireRunning(_ story: CircleStory) throws {
    guard let now = serverNow(), story.endsAt > now else { throw CircleStoryError.ended }
  }

  private func load(_ story: CircleStory, maxPixelSize: Int, token: UInt64) async throws -> CircleStoryImage {
    let space = story.circle.uri
    let half = try await dependencies.transport.getStoryHalf(space: space, story: story.uri)
    try check(token)
    dependencies.clock.sync(serverTime: half.serverTime)
    try requireRunning(story)
    guard let context = await dependencies.context() else { throw CircleStoryError.encryptionUnavailable }
    try check(token)
    let sealed = SealedCircleStory(
      sealedJSON: story.sealedJSON,
      circleID: story.circle.circleId.description,
      spaceURI: space.uriString(),
      storyURI: story.uri.uriString(),
      authorDID: story.circle.owner.didString(),
      createdAt: story.createdAt,
      expiresAt: story.expiresAt
    )
    guard
      let key = try await context.crypto.openStory(sealed, serviceHalf: half.half, now: serverNow() ?? half.serverTime)
    else { throw CircleStoryError.postedBeforeYouCouldRead }
    try check(token)
    let ciphertext: Data
    do {
      ciphertext = try await dependencies.transport.storyMedia(
        space: space, authorDID: story.circle.owner, cid: try CID.parse(key.cid))
    } catch let refusal where Self.errorName(refusal) == "Forbidden" {
      // The service refuses the picture of an ended story, or to a removed
      // member, without saying which. Asking for the half again does.
      _ = try await dependencies.transport.getStoryHalf(space: space, story: story.uri)
      throw refusal
    }
    try check(token)
    let decoded: DecodedCircleImage
    do {
      let plaintext = try BlobCrypto.decrypt(
        ciphertext: ciphertext, key: key.key, iv: key.iv, expectedSHA256: key.sha256)
      decoded = try CircleMediaLoader.decodeImage(from: plaintext, targetBucket: maxPixelSize)
    } catch {
      throw CircleStoryError.unverifiable
    }
    return CircleStoryImage(image: decoded.image, alt: key.alt)
  }

  static func errorName(_ error: any Error) -> String? {
    (error as? any CircleResponseError)?.circleErrorName
      ?? (error as? any ATProtoErrorType)?.errorName
      ?? (error as? ATProtoXRPCError)?.error
  }

  static func viewingError(_ error: any Error) -> CircleStoryError {
    if let known = error as? CircleStoryError { return known }
    if let crypto = error as? CircleCryptoError {
      // A removed device is not transient: trying again cannot help. The
      // library only says so in this fixed text.
      if case .unavailable(let reason) = crypto,
        reason.contains("labyrinth: device is not a member of this epoch")
      {
        return .unverifiable
      }
      return CircleOpenFailure(crypto) == .transient ? .couldNotLoad : .unverifiable
    }
    if let circle = error as? CircleError, circle == .accessRemoved { return .accessRemoved }
    switch errorName(error) {
    case "NotFound": return .ended
    case "AccessRemoved": return .accessRemoved
    case "UnsupportedPDS": return .unavailable
    default: break
    }
    switch UserFacingError.kind(of: error) {
    case .offline, .timedOut: return .network
    default: return .couldNotLoad
    }
  }
}
