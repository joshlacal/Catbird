import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird

/// Typealias for the generated Circle summary representation.
public typealias CircleSummary = BlueCatbirdCircleDefs.CircleSummary

extension SpaceRef: @retroactive Equatable, @retroactive Hashable {
  public static func == (lhs: SpaceRef, rhs: SpaceRef) -> Bool {
    lhs.spaceDID == rhs.spaceDID && lhs.spaceType == rhs.spaceType && lhs.skey == rhs.skey
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(spaceDID)
    hasher.combine(spaceType)
    hasher.combine(skey)
  }
}

extension BlueCatbirdCircleDefs.CircleSummary: @retroactive Equatable {
  public static func == (lhs: BlueCatbirdCircleDefs.CircleSummary, rhs: BlueCatbirdCircleDefs.CircleSummary) -> Bool {
    lhs.uri == rhs.uri &&
    lhs.circleId == rhs.circleId &&
    lhs.name == rhs.name &&
    lhs.owner == rhs.owner &&
    lhs.memberCount == rhs.memberCount &&
    lhs.muted == rhs.muted
  }
}

extension BlueCatbirdCircleDefs.CircleSummary {
  /// True iff the space-ref's type segment is the encrypted Circle space type.
  var isEncrypted: Bool {
    uri.spaceType == CircleConfiguration.encryptedSpaceType
  }
}

/// Identity of the standalone Circle AppView.
///
/// `clientID` and `serviceDID` are NOT interchangeable. `clientID` is the
/// AppView's OAuth client identifier — the HTTPS URL of its client-metadata
/// document — and is the value named in the memberspace policy's `allowedApps`. `serviceDID`
/// is only the `atproto-proxy` target, not an OAuth client identifier.
enum CircleConfiguration {
  static let protocolRevision = "1f510f8e36a973f6fd055da349b586918805ae66"

  /// Service identifier the gateway proxies Circle reads to.
  static let serviceDID = "did:web:circles.catbird.blue#atproto_circles"

  /// NSID prefix registered against `serviceDID`. Petrel's service-DID map is
  /// longest-prefix matched, so this one entry routes every generated
  /// `blue.catbird.circle.*` read without per-call header plumbing.
  static let serviceNSIDPrefix = "blue.catbird.circle"

  /// OAuth client_id of the AppView, per `nest/circle-appview/src/oauth.rs`,
  /// which derives it as `{base_url}/oauth/client-metadata.json`.
  static let clientID = "https://circles.catbird.blue/oauth/client-metadata.json"

  /// Space type for every Catbird Circle.
  static let spaceType = "blue.catbird.circle"

  /// Space type for end-to-end encrypted Circles. OAuth scopes are granted per
  /// space type, so every scope list naming `spaceType` must also name this.
  static let encryptedSpaceType = "blue.catbird.circle.encrypted"

  /// Collection holding wrapped Circle content keys (encrypted Circles).
  static let keyCollection = "blue.catbird.circle.key"

  /// Collection holding encrypted Circle posts.
  static let postCollection = "blue.catbird.circle.post"

  /// Most key versions a member is re-wrapped to when joining.
  static let maxRewrapVersions = 24

  /// Maximum members accepted per `com.atproto.memberspace.putMembers` or
  /// `com.atproto.memberspace.removeMembers` request (Petrel lexicon limit).
  static let maxMembersPerRequest = 100

  /// Splits `elements` into ordered slices of at most `size` elements.
  static func chunked<Element>(_ elements: [Element], size: Int = maxMembersPerRequest) -> [[Element]] {
    guard !elements.isEmpty, size > 0 else { return [] }
    var chunks: [[Element]] = []
    chunks.reserveCapacity((elements.count + size - 1) / size)
    var index = 0
    while index < elements.count {
      let end = min(index + size, elements.count)
      chunks.append(Array(elements[index..<end]))
      index = end
    }
    return chunks
  }

  /// Oldest key version (by age) that is still re-wrapped to a new member.
  static let maxRewrapAge: TimeInterval = 365 * 24 * 3600

  /// Grace window during which a post sealed under a just-rotated key is accepted.
  static let staleKeyGrace: TimeInterval = 600

  /// Collection holding a Circle's metadata record.
  static let metadataCollection = "blue.catbird.circle.metadata"

  /// Base URL used to start the AppView's server-side OAuth flow.
  static let appViewBaseURL = URL(string: "https://circles.catbird.blue")!
}

/// The single immutable audience for a Circle-capable post.
///
/// A post targets exactly one destination: Public or one named Circle. No
/// failure may retry against the public repo, so the destination is decided
/// once and carried unchanged through submission.
public enum CircleDestination: Equatable, Sendable {
  case `public`
  case circle(CircleSummary)
}

/// Immutable snapshot of a post submission, captured before uploads begin.
public struct PostSubmission: Sendable, Equatable {
  public let id: UUID
  public let destination: CircleDestination
  public let text: String
  public let createdAt: Date

  public init(
    id: UUID = UUID(),
    destination: CircleDestination,
    text: String,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.destination = destination
    self.text = text
    self.createdAt = createdAt
  }
}

/// Access state of a Circle Space, surfaced as an explicit transition rather
/// than being inferred from URI shape in rendering code.
public enum CircleAccessState: String, Sendable {
  case active
  case expired
  case removed
  case unsupported
  /// The AppView has no OAuth grant for this account yet, so it refused the
  /// read. Recoverable by authorizing the AppView; never a Space deletion.
  case needsAuthorization
}

/// A single page of hydrated Circle feed items. Circle identity lives beside
/// every hydrated post; consumers never infer privacy from URI shape.
public struct CircleFeedPage: Sendable {
  public let items: [BlueCatbirdCircleDefs.FeedItem]
  public let cursor: String?

  public init(items: [BlueCatbirdCircleDefs.FeedItem], cursor: String?) {
    self.items = items
    self.cursor = cursor
  }
}


/// Page of Circles owned or joined by the active account.
struct CircleListPage: Sendable {
  let circles: [BlueCatbirdCircleDefs.CircleSummary]
  let cursor: String?
}

/// A Space-bounded post thread plus its Circle identity.
struct CircleThreadPage: Sendable {
  let thread: AppBskyFeedDefs.ThreadViewPost
  let circle: BlueCatbirdCircleDefs.CircleSummary
}

/// A page of private Circle notifications.
struct CircleNotificationPage: Sendable {
  let notifications: [BlueCatbirdCircleDefs.Notification]
  let cursor: String?
}

struct CircleMember: Sendable, Equatable {
  let did: DID
  let read: Bool
  let write: Bool
}

/// Server-advertised Circle capability metadata.
struct CircleCapability: Sendable, Equatable {
  let enabled: Bool
  let protocolRevision: String
  let supportsImages: Bool
  var supportsEncryptedPosts: Bool = false
  var supportsStories: Bool = false

  var isCompatible: Bool {
    enabled && protocolRevision == CircleConfiguration.protocolRevision
  }
}


/// Reason reported against a Circle record through the private moderation path.
enum CircleReportReason: String, Sendable {
  case spam
  case abuse
  case other

  var clientValue: BlueCatbirdCircleReportRecord.InputReason {
    switch self {
    case .spam: return .value_spam
    case .abuse: return .value_abuse
    case .other: return .value_other
    }
  }
}

/// Draft content for a Circle post. Image upload happens through the user's
/// PDS via Nest; the final record write goes through `com.atproto.space`.
struct CirclePostDraft: Sendable {
  let text: String
  let facets: [AppBskyRichtextFacet]?
  let reply: AppBskyFeedPost.ReplyRef?
  let langs: [LanguageCodeContainer]
  let labels: AppBskyFeedPost.AppBskyFeedPostLabelsUnion?
  let embed: AppBskyFeedPost.AppBskyFeedPostEmbedUnion?
  let createdAt: ATProtocolDate
  /// Encrypted Circles only: media already encrypted and uploaded as
  /// ciphertext. Its keys travel only inside the sealed payload.
  let encryptedMedia: [CircleEncryptedMedia]

  init(
    text: String,
    facets: [AppBskyRichtextFacet]? = nil,
    reply: AppBskyFeedPost.ReplyRef? = nil,
    langs: [LanguageCodeContainer] = [],
    labels: AppBskyFeedPost.AppBskyFeedPostLabelsUnion? = nil,
    embed: AppBskyFeedPost.AppBskyFeedPostEmbedUnion? = nil,
    createdAt: ATProtocolDate = ATProtocolDate(date: Date()),
    encryptedMedia: [CircleEncryptedMedia] = []
  ) {
    self.text = text
    self.facets = facets
    self.reply = reply
    self.langs = langs
    self.labels = labels
    self.embed = embed
    self.createdAt = createdAt
    self.encryptedMedia = encryptedMedia
  }
}

/// Visibility context of a post (public network or a private Circle Space).
public enum PostVisibilityContext: Equatable, Hashable, Sendable, CustomStringConvertible {
  case `public`
  case circle(BlueCatbirdCircleDefs.CircleSummary)

  public var description: String {
    switch self {
    case .public:
      return String(localized: "Public", comment: "Visibility context description for a public post.")
    case .circle(let circle):
      return String(
        localized: "Circle (\(circle.name))",
        comment: "Visibility context description for a private Circle post — %1$@ is the Circle name."
      )
    }
  }
}

/// Capability matrix for interactions on a post based on its visibility context.
public struct PostCapabilities: Equatable, Sendable {
  public let canReply: Bool
  public let canLike: Bool
  public let canDelete: Bool
  public let canRepost: Bool
  public let canQuote: Bool
  public let canPublicShare: Bool

  public var canSharePublicly: Bool {
    canPublicShare
  }

  public static let circle = PostCapabilities(
    canReply: true,
    canLike: true,
    canDelete: false,
    canRepost: false,
    canQuote: false,
    canPublicShare: false
  )

  public static let `public` = PostCapabilities(
    canReply: true,
    canLike: true,
    canDelete: false,
    canRepost: true,
    canQuote: true,
    canPublicShare: true
  )

  public static func forContext(_ context: PostVisibilityContext, isAuthor: Bool = false) -> PostCapabilities {
    switch context {
    case .public:
      return PostCapabilities(
        canReply: true,
        canLike: true,
        canDelete: isAuthor,
        canRepost: true,
        canQuote: true,
        canPublicShare: true
      )
    case .circle:
      return PostCapabilities(
        canReply: true,
        canLike: true,
        canDelete: isAuthor,
        canRepost: false,
        canQuote: false,
        canPublicShare: false
      )
    }
  }
}

/// Errors raised by the Circle transport. These remain Circle-scoped and are
/// never swallowed or redirected to the public path.
public enum CircleError: Error, LocalizedError, Equatable {
  case upstreamUnavailable
  case accessRemoved
  case accessExpired
  case unsupportedPDS
  case protocolRevisionMismatch
  case authRequired
  case clientNotInitialized
  case invalidResponse
  case missingLikeUri
  case networkError(String)
  case spaceWriteRejected(String)
  case notAuthorized
  case invalidParameter(String)
  /// Another writer's Circle key record occupies the version this device just
  /// wrote; the local key was not adopted (refresh and retry).
  case keyVersionConflict
  /// An encrypted Circle's key is missing, older than the server's latest, or
  /// the post could not be sealed. The post is not written (fail closed).
  case encryptionUnavailable
  /// A member a dry-run wrap excluded (D16); `reason` is the user-facing copy.
  /// Retryable: the exclusion can be transient.
  case ineligibleMember(reason: String)
  /// The Circle summary's `owner` is not the authority of its Space URI (the
  /// real owner). Nothing from that summary drives key trust.
  case ownerMismatch
  /// The Circle's keys could not be checked right now (offline, directory or
  /// session unavailable). Retryable; nothing was posted (I3).
  case keysTemporarilyUnavailable
  /// This device's Circle key store could not be read (for example the
  /// Keychain before first unlock). Retryable; nothing was posted (I3).
  case keyStoreUnavailable
  /// The owner has to confirm who is in this Circle first (new device,
  /// restore, or no saved member list).
  case memberListNeedsConfirmation
  /// A device replaced this Circle's key and has not recorded it yet. Retried
  /// later without asking the owner.
  case keyChangeUnrecorded
  /// Catbird's moderators took this account down in Ozone, so the Circle
  /// AppView refuses every call from it. Not retryable from the app.
  case accountRestricted

  public static func == (lhs: CircleError, rhs: CircleError) -> Bool {
    switch (lhs, rhs) {
    case (.upstreamUnavailable, .upstreamUnavailable): return true
    case (.accessRemoved, .accessRemoved): return true
    case (.accessExpired, .accessExpired): return true
    case (.unsupportedPDS, .unsupportedPDS): return true
    case (.protocolRevisionMismatch, .protocolRevisionMismatch): return true
    case (.authRequired, .authRequired): return true
    case (.clientNotInitialized, .clientNotInitialized): return true
    case (.invalidResponse, .invalidResponse): return true
    case (.missingLikeUri, .missingLikeUri): return true
    case (.networkError(let l), .networkError(let r)): return l == r
    case (.spaceWriteRejected(let l), .spaceWriteRejected(let r)): return l == r
    case (.notAuthorized, .notAuthorized): return true
    case (.invalidParameter(let l), .invalidParameter(let r)): return l == r
    case (.keyVersionConflict, .keyVersionConflict): return true
    case (.encryptionUnavailable, .encryptionUnavailable): return true
    case (.ineligibleMember(let l), .ineligibleMember(let r)): return l == r
    case (.ownerMismatch, .ownerMismatch): return true
    case (.keysTemporarilyUnavailable, .keysTemporarilyUnavailable): return true
    case (.keyStoreUnavailable, .keyStoreUnavailable): return true
    case (.memberListNeedsConfirmation, .memberListNeedsConfirmation): return true
    case (.keyChangeUnrecorded, .keyChangeUnrecorded): return true
    case (.accountRestricted, .accountRestricted): return true
    default: return false
    }
  }

  public var errorDescription: String? {
    switch self {
    case .upstreamUnavailable:
      return String(localized: "The Circle service is temporarily unavailable.", comment: "Error when the Circle backend service cannot be reached.")
    case .accessRemoved:
      return String(localized: "Your access to this Circle was removed.", comment: "Error when the user is no longer a member of the Circle.")
    case .accessExpired:
      return String(localized: "Your access to this Circle has expired. Reauthorize to continue.", comment: "Error when Circle authorization has expired.")
    case .unsupportedPDS:
      return String(localized: "This server does not support Spaces.", comment: "Error when the user's PDS server does not support AT Protocol Spaces.")
    case .protocolRevisionMismatch:
      return String(localized: "The server's Circle protocol revision is incompatible with this client.", comment: "Error when the server's Circle protocol version does not match the app.")
    case .authRequired:
      return String(localized: "Authentication is required to access this Circle.", comment: "Error when authentication is needed to read or write a Circle.")
    case .clientNotInitialized:
      return String(localized: "The network client is not initialized.", comment: "Error when the AT Protocol network client is not ready.")
    case .invalidResponse:
      return String(localized: "The Circle service returned an invalid response.", comment: "Error when the Circle service returns a malformed response.")
    case .missingLikeUri:
      return String(localized: "Cannot unlike: missing like URI.", comment: "Error when removing a like fails because the like record URI is missing.")
    case .networkError(let message):
      return String(
        localized: "Network error: \(message)",
        comment: "Error wrapper for a Circle network failure — %1$@ is the underlying error message."
      )
    case .spaceWriteRejected(let message):
      return String(
        localized: "Circle write rejected: \(message)",
        comment: "Error when writing to a Circle Space is rejected — %1$@ is the server rejection message."
      )
    case .notAuthorized:
      return String(localized: "You are not authorized to perform this operation.", comment: "Error when the user lacks permission for a Circle action.")
    case .invalidParameter(let message):
      return message
    case .keyVersionConflict:
      return String(localized: "This Circle's key changed on another device. Try again.", comment: "Error when a concurrent key rotation occurred on another device.")
    case .encryptionUnavailable:
      return String(localized: "Can't post to this Circle right now. Your draft was kept.", comment: "Error when an encrypted Circle post cannot be sealed.")
    case .ineligibleMember(let reason):
      return reason
    case .ownerMismatch:
      return String(localized: "This Circle's data looks inconsistent. Try again later.", comment: "Error when a Circle summary's owner does not match its Space URI authority.")
    case .keysTemporarilyUnavailable:
      return String(localized: "Waiting to reach this Circle's keys. Your draft was kept; try again in a moment.", comment: "Retryable error when Circle encryption keys cannot be fetched while offline or busy.")
    case .keyStoreUnavailable:
      return String(localized: "This Circle's keys are unavailable on this device right now. Your draft was kept.", comment: "Retryable error when the device keychain cannot be read.")
    case .memberListNeedsConfirmation:
      return String(
        localized: "Confirm who's in this Circle before you post. Open the Circle's settings to check the list.",
        comment: "Error when the owner has not confirmed a Circle's member list yet."
      )
    case .keyChangeUnrecorded:
      return String(
        localized: "Another of your devices is still updating this Circle's key. Try again in a few minutes.",
        comment: "Retryable error when another device changed a Circle's key and has not finished recording it."
      )
    case .accountRestricted:
      return String(
        localized: """
          Catbird’s moderators restricted this account, so it can’t use Circles. Your Bluesky account isn’t \
          affected.
          """,
        comment: "Error when Catbird's moderators took the account down and the Circle service refuses it."
      )
    }
  }

  /// User-facing copy safe for UI display. Masks raw network/server strings from
  /// `.networkError` and `.spaceWriteRejected` while preserving domain-specific copy.
  public func userFacingMessage(action: String? = nil) -> String {
    switch self {
    case .networkError:
      if let action {
        return String(
          localized: "Couldn’t \(action). Check your connection and try again.",
          comment: "User-facing Circle network error. %@ is the failed action."
        )
      }
      return String(
        localized: "A network error occurred. Check your connection and try again.",
        comment: "Generic user-facing Circle network error."
      )
    case .spaceWriteRejected:
      if let action {
        return String(
          localized: "Couldn’t \(action). Your server rejected the request.",
          comment: "User-facing Circle write rejection error. %@ is the failed action."
        )
      }
      return String(
        localized: "Your server rejected this Circle update. Please try again.",
        comment: "Generic user-facing Circle write rejection error."
      )
    default:
      return errorDescription ?? String(
        localized: "Something went wrong with this Circle. Please try again.",
        comment: "Fallback user-facing Circle error."
      )
    }
  }
}

/// Keys an encrypted-post report discloses to moderators (spec §8): the
/// post key and, per attachment, the media key and IV.
struct CircleReportDisclosure: Equatable, Sendable {
  struct Media: Equatable, Sendable {
    let cid: String
    let key: Data
    let iv: Data
  }

  /// Lexicon bound on `disclosedMedia`.
  static let maxMedia = 32

  let postKey: Data
  let media: [Media]
}

/// The outcome of a Circle publish. `repostedAfterKeyRefresh` is set when the
/// post was re-sealed under a newer key and the stale copy removed (§4.4).
///
/// `keyCheckFailed`: the post was written, but the post-publish key check
/// (§4.4 backstop) could not run, so a stale-key repost may be needed. The
/// composer says so instead of reporting a silent success.
struct CirclePublishResult: Equatable, Sendable {
  let uri: ATProtocolURI
  let repostedAfterKeyRefresh: Bool
  var keyCheckFailed: Bool = false
}

enum CirclePostCopy {
  /// §4.4: one non-blocking line after a repost under a newer key.
  static var repostedAfterKeyRefresh: String {
    String(
      localized: "Reposted after key refresh",
      comment: "Notice shown after an encrypted Circle post was re-sealed and reposted under a newly rotated key."
    )
  }
  static var keyCheckFailed: String {
    String(
      localized: "Posted, but the Circle's key check didn't finish. If members can't read it, post again.",
      comment: "Warning shown when a Circle post succeeded but the post-publish key freshness check could not complete."
    )
  }
}

/// The narrow network seam used by `CircleService`. Production uses
/// `GatewayCircleTransport`; tests use a recording double. Public writes and
/// reads never appear on this seam, so a Circle failure cannot fall back to
/// the public repo.
protocol CircleTransport: Sendable {
  var publicEndpointCallCount: Int { get async }

  // MARK: AppView reads, proxied via `CircleConfiguration.serviceDID`
  func capabilities() async throws -> CircleCapability
  func listCircles(cursor: String?) async throws -> CircleListPage
  func getFeed(space: SpaceRef?, cursor: String?) async throws -> CircleFeedPage
  func getPostThread(uri: ATProtocolURI, space: SpaceRef) async throws -> CircleThreadPage
  func listNotifications(cursor: String?) async throws -> CircleNotificationPage
  func media(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data
  func updatePreferences(space: SpaceRef, muted: Bool) async throws -> Bool
  func report(post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?) async throws -> UUID
  func activateCircle(space: SpaceRef) async throws -> CircleSummary

  // MARK: Permissioned writes into the Space
  func publishPost(destination: CircleSummary, draft: CirclePostDraft) async throws -> ATProtocolURI
  func like(post: AppBskyFeedDefs.PostView, circle: CircleSummary) async throws -> ATProtocolURI
  func deletePost(uri: ATProtocolURI, circle: CircleSummary) async throws
  func deleteLike(uri: ATProtocolURI, circle: CircleSummary) async throws

  // MARK: Space administration, direct to the owner's own PDS
  func createSpace(skey: String, circleId: String, name: String, memberDIDs: [DID]) async throws -> CircleSummary
  func deleteSpace(space: SpaceRef) async throws
  func addMember(space: SpaceRef, did: DID) async throws
  func addMembers(space: SpaceRef, dids: [DID]) async throws
  func removeMember(space: SpaceRef, did: DID) async throws
  func removeMembers(space: SpaceRef, dids: [DID]) async throws
  func listMembers(space: SpaceRef) async throws -> [CircleMember]

  // MARK: Encrypted Circles (spec §4.2, §6)
  /// Creates a `blue.catbird.circle.encrypted` Space and its metadata, with no members.
  func createEncryptedSpace(skey: String, circleId: String, name: String) async throws -> CircleSummary
  /// Key records newer than `sinceVersion`, delivered by the AppView (D12),
  /// each with its record's exact server JSON for the FFI.
  func getKeys(space: SpaceRef, sinceVersion: Int?) async throws -> CircleKeysResponse
  /// Creates or replaces the owner's `blue.catbird.circle.key` record at `rkey`.
  func putKeyRecord(space: SpaceRef, rkey: String, recordJSON: String) async throws -> ATProtocolURI
  /// The owner's own key record at `rkey` as its server holds it (exact JSON),
  /// or nil when there is none.
  func getKeyRecord(space: SpaceRef, rkey: String) async throws -> CircleStoredKeyRecord?
  /// Creates the author's sealed `blue.catbird.circle.post` record at the
  /// canonical `postURI` bound into the post's AAD: its rkey, and its author,
  /// which must be the repo being written (else `encryptionUnavailable`). The
  /// record's `attachments` are the Space attachment manifest for the
  /// encrypted blobs.
  func publishEncryptedPost(destination: CircleSummary, postURI: ATProtocolURI, recordJSON: String) async throws -> ATProtocolURI
  /// Deletes the author's own `blue.catbird.circle.post` record at `uri`
  /// (spec §4.4: the stale copy after a repost under a newer key).
  func deleteEncryptedPost(uri: ATProtocolURI, circle: CircleSummary) async throws
  /// Reports a post; for an encrypted post `disclosure` carries the post key
  /// and media keys the reporter consented to share (spec §8).
  func report(
    post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?,
    disclosure: CircleReportDisclosure?
  ) async throws -> UUID
  /// Creates a `blue.catbird.circle.encrypted` Space whose metadata, for a
  /// migration (D17), carries `migratedFrom`.
  func createEncryptedSpace(
    skey: String, circleId: String, name: String, migratedFrom: SpaceRef?
  ) async throws -> CircleSummary
  /// The owner's `blue.catbird.circle.metadata` record (rkey `self`) in
  /// `space`, or nil when the Space has none.
  func getMetadata(space: SpaceRef) async throws -> BlueCatbirdCircleMetadata?
  /// Creates or replaces the owner's metadata record in `space`.
  func putMetadata(space: SpaceRef, metadata: BlueCatbirdCircleMetadata) async throws

  // MARK: Stories (encrypted Circles only; see `CircleStoryService`)
  /// Running stories of the caller's Circles, with each `sealed` object cut
  /// out of the response bytes.
  func listStories(space: SpaceRef?, cursor: String?) async throws -> CircleStoryPage
  /// Throws `CircleStoryWriteError`.
  func putStoryHalf(_ upload: CircleStoryHalfUpload) async throws
  func getStoryHalf(space: SpaceRef, story: ATProtocolURI) async throws -> CircleStoryHalf
  /// Destroys the service's half.
  func endStory(space: SpaceRef, story: ATProtocolURI) async throws
  func uploadStoryPicture(_ ciphertext: Data) async throws -> Blob
  /// Creates the record from its exact bytes. Throws `CircleStoryWriteError`.
  func publishStoryRecord(space: SpaceRef, story: ATProtocolURI, recordJSON: String) async throws
  /// Asks the owner's own server.
  func storyRecordExists(space: SpaceRef, story: ATProtocolURI) async throws -> Bool
  func storyRecords(space: SpaceRef, cursor: String?) async throws
    -> (records: [CircleStoryStoredRecord], cursor: String?)
  func deleteStoryRecord(space: SpaceRef, story: ATProtocolURI) async throws
  func deleteStoryRecords(space: SpaceRef, stories: [ATProtocolURI]) async throws
  func storyMedia(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data
}

/// Transports that predate encrypted Circles (test doubles, the E2E harness)
/// refuse the encrypted surface loudly instead of silently succeeding.
extension CircleTransport {
  func addMembers(space: SpaceRef, dids: [DID]) async throws {
    for did in dids {
      try await addMember(space: space, did: did)
    }
  }

  func removeMembers(space: SpaceRef, dids: [DID]) async throws {
    for did in dids {
      try await removeMember(space: space, did: did)
    }
  }

  func createEncryptedSpace(skey: String, circleId: String, name: String) async throws -> CircleSummary {
    throw CircleError.invalidParameter("Encrypted Circles are not supported by this transport.")
  }

  func getKeys(space: SpaceRef, sinceVersion: Int?) async throws -> CircleKeysResponse {
    throw CircleError.invalidParameter("Encrypted Circles are not supported by this transport.")
  }

  func putKeyRecord(space: SpaceRef, rkey: String, recordJSON: String) async throws -> ATProtocolURI {
    throw CircleError.invalidParameter("Encrypted Circles are not supported by this transport.")
  }

  func getKeyRecord(space: SpaceRef, rkey: String) async throws -> CircleStoredKeyRecord? {
    throw CircleError.invalidParameter("Encrypted Circles are not supported by this transport.")
  }

  func publishEncryptedPost(destination: CircleSummary, postURI: ATProtocolURI, recordJSON: String) async throws -> ATProtocolURI {
    throw CircleError.encryptionUnavailable
  }

  func deleteEncryptedPost(uri: ATProtocolURI, circle: CircleSummary) async throws {
    throw CircleError.encryptionUnavailable
  }

  /// A plain report goes through the original entry point; a disclosure is
  /// never silently dropped by a transport that cannot carry it.
  func report(
    post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?,
    disclosure: CircleReportDisclosure?
  ) async throws -> UUID {
    guard disclosure == nil else { throw CircleError.encryptionUnavailable }
    return try await report(post: post, circle: circle, reason: reason, details: details)
  }

  /// Without a migration this is the plain encrypted create; a migration is
  /// refused rather than silently dropping its metadata.
  func createEncryptedSpace(
    skey: String, circleId: String, name: String, migratedFrom: SpaceRef?
  ) async throws -> CircleSummary {
    guard migratedFrom == nil else {
      throw CircleError.invalidParameter("Encrypted Circles are not supported by this transport.")
    }
    return try await createEncryptedSpace(skey: skey, circleId: circleId, name: name)
  }

  func getMetadata(space: SpaceRef) async throws -> BlueCatbirdCircleMetadata? {
    throw CircleError.invalidParameter("Circle metadata is not supported by this transport.")
  }

  func putMetadata(space: SpaceRef, metadata: BlueCatbirdCircleMetadata) async throws {
    throw CircleError.invalidParameter("Circle metadata is not supported by this transport.")
  }
}

// Petrel wraps declared lexicon errors with their response metadata.
protocol CircleResponseError {
  var circleErrorName: String { get }
}

extension ATProtoError: CircleResponseError {
  var circleErrorName: String { error.errorName }
}

/// What a crypto error says about the owner's member list, if anything.
func memberListError(from error: any Error) -> CircleError? {
  switch error as? CircleCryptoError {
  case .needsConfirmation: return .memberListNeedsConfirmation
  case .unrecordedKeyVersion: return .keyChangeUnrecorded
  default: return nil
  }
}

/// Maps a generated `BlueCatbirdCircle*` error (or gateway/network error) to a
/// typed `CircleError`. Unknown or non-Circle errors are wrapped as a network
/// error so the boundary stays `CircleError`-shaped.
func circleError(from error: any Error) -> CircleError {
  if let circleError = error as? CircleError {
    return circleError
  }
  if let memberListError = memberListError(from: error) {
    return memberListError
  }

  if isAccountRestrictedRefusal(error) {
    return .accountRestricted
  }

  let name = (error as? any CircleResponseError)?.circleErrorName
    ?? (error as? any ATProtoErrorType)?.errorName
    ?? (error as? ATProtoXRPCError)?.error
  switch name {
  case "AuthRequired": return .authRequired
  case "AccessRemoved": return .accessRemoved
  case "UnsupportedPDS": return .unsupportedPDS
  case "ProtocolRevisionMismatch": return .protocolRevisionMismatch
  case "UpstreamUnavailable", "UpstreamFailure": return .upstreamUnavailable
  case "NotAuthorized", "AccountNotAuthorized", "SpaceNotFound": return .notAuthorized
  default: return .networkError(error.localizedDescription)
  }
}

/// The Circle AppView's refusal of an account Catbird's moderators took down
/// in Ozone: `403 Forbidden` with the fixed message "Account unavailable", or a
/// later `AccountTakedown` error name matching mls-ds.
func isAccountRestrictedRefusal(_ error: any Error) -> Bool {
  let name =
    (error as? any CircleResponseError)?.circleErrorName
    ?? (error as? any ATProtoErrorType)?.errorName
    ?? (error as? ATProtoXRPCError)?.error
  if name == "AccountTakedown" {
    return true
  }
  guard let xrpcError = error as? ATProtoXRPCError else { return false }
  return xrpcError.statusCode == 403 && xrpcError.error == "Forbidden"
    && xrpcError.message == "Account unavailable"
}

public extension Notification.Name {
  /// Posted when a Circle's mute state is updated.
  /// `userInfo` contains `accountDID` (String) and `spaceURI` (String).
  static let circleMuteStateChanged = Notification.Name("CircleMuteStateChanged")

  /// Posted when a Circle Space is deleted and confirmed `.complete` by the server.
  /// `userInfo` contains `accountDID` (String) and `spaceURI` (String).
  static let circleDeleted = Notification.Name("CircleDeleted")

  /// Posted when an account is logged out, switched away from, or removed.
  /// Synchronously invalidates loaded Circle models for the departing DID and increments their generation.
  /// `userInfo` identifies the departing account in `accountDID` or `did`.
  /// Only `accountSwitch == true` retains that account's confirmed consent.
  static let circleAccountInvalidated = Notification.Name("CircleAccountInvalidated")

  /// Posted when a Circle post or reply is published.
  /// `userInfo` contains `accountDID` (String) and `spaceURI` (String).
  static let circlePostPublished = Notification.Name("CirclePostPublished")

  /// Posted on the main thread when the account deleted one of its Circle posts.
  /// `userInfo` contains `accountDID` (String) and `postURI` (String).
  static let circlePostDeleted = Notification.Name("CirclePostDeleted")
}
