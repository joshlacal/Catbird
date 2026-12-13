import Foundation
import Petrel
import Synchronization

/// The `x-atproto-bsky-topics` request header: the account's saved Bluesky interests as
/// comma-separated tags (`art,dev,music`), the format Bluesky's own app sends.
///
/// Bluesky's AppView reads it on its suggestion, trend and starter-pack endpoints and forwards it
/// on `getFeed` to Bluesky-owned feed generators. Catbird's feed generator reads it for Discover.
/// It goes only on those calls, never client-wide: the PDS forwards every `x-atproto-*` header on
/// proxied calls, so a client-wide header would reach third-party feed generators and labelers.
enum BlueskyTopicsHeader {
  static let name = "x-atproto-bsky-topics"

  /// Catbird's feed generator service (Discover and the other Catbird feeds).
  static let catbirdFeedGeneratorDID = "did:web:feed.catbird.blue"

  /// Accounts that publish feeds whose generators read the header: Bluesky's (as social-app's
  /// `BSKY_FEED_OWNER_DIDS`) and catbird.blue.
  static let topicFeedOwnerDIDs: Set<String> = [
    "did:plc:z72i7hdynmk6r22z27h6tvur",
    "did:plc:vpkhqolt662uhesyj6nxm7ys",
    "did:plc:q6gjnaw2blty4crticxkmujt",
    "did:plc:xg4h4n7w5mh3m4uoi27me4hh"
  ]

  private static let valuesByAccount = Mutex<[String: String]>([:])

  /// Header value for saved interests: known Bluesky ids only, deduplicated, in saved order.
  /// `nil` when there are none.
  static func value(for interests: [String]) -> String? {
    var seen = Set<String>()
    let tags = interests.compactMap(BlueskyInterests.normalizedID).filter { seen.insert($0).inserted }
    return tags.isEmpty ? nil : tags.joined(separator: ",")
  }

  /// Records an account's interests whenever they are loaded or saved.
  static func update(accountDID: String, interests: [String]) {
    let value = value(for: interests)
    valuesByAccount.withLock { $0[accountDID] = value }
  }

  static func headerValue(accountDID: String?) -> String? {
    guard let accountDID else { return nil }
    return valuesByAccount.withLock { $0[accountDID] }
  }

  /// True for a feed whose generator reads the topics header.
  static func appliesToFeed(_ feedURI: String) -> Bool {
    guard let uri = try? ATProtocolURI(uriString: feedURI) else { return false }
    return topicFeedOwnerDIDs.contains(uri.authority)
  }

  /// Runs `operation` with the account's topics header on its requests to `client`'s service.
  /// Without saved interests it runs unchanged.
  static func perform<T: Sendable>(
    client: ATProtoClient,
    _ operation: @Sendable () async throws -> T
  ) async throws -> T {
    let did = try? await client.getDid()
    guard let value = headerValue(accountDID: did) else { return try await operation() }
    return try await NetworkService.withCallOptions(
      XRPCCallOptions(headers: [name: value]), operation: operation)
  }

  /// Runs `operation` with a topics header built from `interests` (for example interests picked
  /// during onboarding that are not saved yet).
  static func perform<T: Sendable>(
    interests: [String],
    _ operation: @Sendable () async throws -> T
  ) async throws -> T {
    guard let value = value(for: interests) else { return try await operation() }
    return try await NetworkService.withCallOptions(
      XRPCCallOptions(headers: [name: value]), operation: operation)
  }

  /// Runs a `getFeed` call with the topics header when the feed's generator reads it.
  static func performFeed<T: Sendable>(
    feedURI: String,
    client: ATProtoClient,
    _ operation: @Sendable () async throws -> T
  ) async throws -> T {
    guard appliesToFeed(feedURI) else { return try await operation() }
    return try await perform(client: client, operation)
  }

  static func resetForTesting() {
    valuesByAccount.withLock { $0.removeAll() }
  }
}
