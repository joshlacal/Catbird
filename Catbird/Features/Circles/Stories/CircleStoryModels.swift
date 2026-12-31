import Foundation
import Petrel
import PetrelCatbird

/// A running story as listed. Nothing in it is secret: it opens for nobody
/// without the service's half.
struct CircleStory: Sendable, Identifiable {
  let uri: ATProtocolURI
  let circle: CircleSummary
  let author: AppBskyActorDefs.ProfileViewBasic
  /// Verbatim from the record: both are part of what is signed.
  let createdAt: String
  let expiresAt: String
  /// The `sealed` object cut out of the record's own bytes.
  let sealedJSON: String
  let endsAt: Date
  /// Of the record as listed; a report names it.
  var cid: CIDString?

  var id: String { uri.uriString() }
}

struct CircleStoryPage: Sendable {
  let stories: [CircleStory]
  let cursor: String?
  let serverTime: Date
}

/// The service's half of a story's key. Memory only.
struct CircleStoryHalf: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  let half: Data
  let serverTime: Date

  var description: String { "CircleStoryHalf(<redacted>)" }
  var debugDescription: String { description }
}

struct CircleStoryHalfUpload: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  let space: SpaceRef
  let story: ATProtocolURI
  let createdAt: String
  let expiresAt: String
  let authorEpochHead: Data
  let serviceHalfCommitment: Data
  let serviceHalf: Data

  var description: String { "CircleStoryHalfUpload(story: \(story.uriString()), half: <redacted>)" }
  var debugDescription: String { description }
}

/// One of the owner's story records, read back from their own server.
struct CircleStoryStoredRecord: Sendable, Equatable {
  let story: ATProtocolURI
  let endsAt: Date
}

/// What is known after a failed write.
enum CircleStoryWriteError: Error, Equatable {
  /// The server refused it, or it was never sent.
  case rejected
  /// It may or may not have happened.
  case unknown
}

enum CircleStoryError: UserFacingLocalizedError, Equatable {
  case ended
  case postedBeforeYouCouldRead
  case unverifiable
  case network
  /// Something other than the connection went wrong; trying again may help.
  case couldNotLoad
  case accessRemoved
  case unavailable
  case encryptionUnavailable
  case notOwner
  case pictureTooLarge
  case postFailed
  case postUnconfirmed

  /// Whether opening the story again may work.
  var canRetry: Bool {
    switch self {
    case .network, .couldNotLoad, .encryptionUnavailable: true
    default: false
    }
  }

  var errorDescription: String? {
    switch self {
    case .ended:
      String(
        localized: "This story has ended.", comment: "Shown in the story viewer after a story ended or was deleted.")
    case .postedBeforeYouCouldRead:
      String(
        localized: "This story was posted before you could read it.",
        comment: "Shown when the viewer joined the Circle after the story was posted.")
    case .unverifiable:
      String(localized: "This story can’t be verified.", comment: "Shown when a story fails its authenticity check.")
    case .network:
      String(
        localized: "Check your connection and try again.",
        comment: "Story could not be loaded or changed because of a network problem.")
    case .couldNotLoad:
      String(
        localized: "Something went wrong. Try again.",
        comment: "Story could not be opened for a reason other than the connection.")
    case .accessRemoved:
      String(
        localized: "Your access to this Circle was removed.",
        comment: "Error when the user is no longer a member of the Circle.")
    case .unavailable:
      String(
        localized: "Stories aren’t available right now.",
        comment: "Error when the Circle service does not offer stories.")
    case .encryptionUnavailable:
      String(
        localized: "Turn on encrypted chat to view stories.",
        comment: "Error when this device has no encrypted chat set up, which stories need.")
    case .notOwner:
      String(
        localized: "Only the Circle’s owner can post stories.",
        comment: "Error when someone other than the owner tries to post a story.")
    case .pictureTooLarge:
      String(
        localized: "This picture is too large to post.", comment: "Error when a story picture exceeds the upload limit."
      )
    case .postFailed:
      String(localized: "Your story wasn’t posted. Try again.", comment: "Error when posting a story failed.")
    case .postUnconfirmed:
      String(
        localized: "Catbird couldn’t confirm that your story was posted. It will check again.",
        comment: "Error when the result of posting a story is unknown.")
    }
  }
}

/// The record's address and wire forms.
enum CircleStoryRecord {
  static let collection = "blue.catbird.circle.story"
  static let lifetime: TimeInterval = 24 * 3600
  static let maxPictureBytes = 20_000_000

  static func storyURI(authorDID: String, rkey: String) throws -> ATProtocolURI {
    try ATProtocolURI(uriString: "at://\(authorDID)/\(collection)/\(rkey)")
  }

  static func date(_ text: String) -> Date? {
    try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
  }

  /// The record with `sealedJSON` spliced in byte for byte: a typed encoder
  /// would add or drop members, and the signature would no longer verify.
  static func json(
    circleID: String, createdAt: String, expiresAt: String, sealedJSON: String, picture: Blob
  ) throws -> String {
    let blob = try JSONSerialization.jsonObject(with: JSONEncoder().encode(picture))
    let body = try GatewayCircleTransport.rawBody(
      fields: [
        ("$type", collection),
        ("circleId", circleID),
        ("createdAt", createdAt),
        ("expiresAt", expiresAt),
        ("picture", blob)
      ],
      rawMember: "sealed",
      rawJSON: sealedJSON
    )
    guard let record = String(bytes: body, encoding: .utf8) else { throw CircleError.invalidResponse }
    return record
  }

  private static func string(_ name: String, in data: Data) -> String? {
    RawJSON.member(name, in: data).flatMap { try? JSONDecoder().decode(String.self, from: $0) }
  }

  /// A `listStories` response. An entry that doesn't hold together is left
  /// out, so one bad record can't hide the others.
  static func page(fromResponse data: Data) throws -> CircleStoryPage {
    guard let serverTime = string("serverTime", in: data).flatMap(date),
      let elements = RawJSON.member("stories", in: data).flatMap(RawJSON.elements(in:))
    else { throw CircleError.invalidResponse }
    return CircleStoryPage(
      stories: elements.compactMap(story(fromEntry:)),
      cursor: string("cursor", in: data),
      serverTime: serverTime
    )
  }

  private static func story(fromEntry entry: Data) -> CircleStory? {
    guard
      let view = try? JSONDecoder().decode(BlueCatbirdCircleListStories.StoryView.self, from: entry),
      let record = RawJSON.member("record", in: entry),
      let sealed = RawJSON.memberString("sealed", in: record),
      let createdAt = string("createdAt", in: record),
      let expiresAt = string("expiresAt", in: record),
      let endsAt = date(expiresAt),
      string("circleId", in: record) == view.circle.circleId.description,
      !view.uri.isSpace, view.uri.collection == collection,
      view.uri.authority == view.circle.owner.didString()
    else { return nil }
    return CircleStory(
      uri: view.uri, circle: view.circle, author: view.author,
      createdAt: createdAt, expiresAt: expiresAt, sealedJSON: sealed, endsAt: endsAt,
      cid: view.cid
    )
  }

  /// One page of `com.atproto.space.listRecords` over the owner's own repo.
  static func storedRecords(
    fromResponse data: Data, authorDID: String
  ) throws -> (records: [CircleStoryStoredRecord], cursor: String?) {
    guard let elements = RawJSON.member("records", in: data).flatMap(RawJSON.elements(in:))
    else { throw CircleError.invalidResponse }
    let records = elements.compactMap { element -> CircleStoryStoredRecord? in
      guard let rkey = string("rkey", in: element),
        let value = RawJSON.member("value", in: element),
        let endsAt = string("expiresAt", in: value).flatMap(date),
        let uri = try? storyURI(authorDID: authorDID, rkey: rkey)
      else { return nil }
      return CircleStoryStoredRecord(story: uri, endsAt: endsAt)
    }
    return (records, string("cursor", in: data))
  }
}

extension CircleStoryError {
  /// What to tell the user when `action` failed. Circle errors keep the words
  /// posting already uses, except those that carry server text.
  static func message(for error: any Error, action: String) -> String {
    switch error {
    case CircleError.networkError, CircleError.spaceWriteRejected:
      break
    case let circle as CircleError:
      if let text = circle.errorDescription { return text }
    default:
      if let text = UserFacingError.message(for: error, action: action) { return text }
    }
    return CircleStoryError.network.errorDescription ?? ""
  }
}

extension Notification.Name {
  /// An account's running or seen stories changed. `userInfo` has `accountDID`.
  static let circleStoriesChanged = Notification.Name("CircleStoriesChanged")
}
