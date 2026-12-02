//
//  FeedInteractionPolicyTests.swift
//  CatbirdTests
//

import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Feed interaction feedback policy")
struct FeedInteractionPolicyTests {
  private static let discoverURI = "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot"
  private static let videoURI = "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/thevids"
  private static let thirdPartyURI = "at://did:plc:creator123/app.bsky.feed.generator/cats"

  private func feed(_ uri: String) throws -> FetchType {
    .feed(try ATProtocolURI(uriString: uri))
  }

  private func info(
    _ uri: String,
    did: String? = "did:web:feeds.example.com",
    accepts: Bool,
    fetchedAt: Date = Date()
  ) -> FeedGeneratorInteractionInfo {
    FeedGeneratorInteractionInfo(
      feedURI: uri, generatorDID: did, acceptsInteractions: accepts, fetchedAt: fetchedAt)
  }

  @Test("A third-party feed that accepts interactions gets a target")
  func acceptingThirdPartyFeed() throws {
    let target = FeedInteractionPolicy.target(
      for: try feed(Self.thirdPartyURI), info: info(Self.thirdPartyURI, accepts: true))
    #expect(target == FeedInteractionTarget(feedURI: Self.thirdPartyURI, generatorDID: "did:web:feeds.example.com"))
  }

  @Test("A third-party feed that does not accept interactions gets none")
  func nonAcceptingThirdPartyFeed() throws {
    #expect(FeedInteractionPolicy.target(
      for: try feed(Self.thirdPartyURI), info: info(Self.thirdPartyURI, accepts: false)) == nil)
  }

  @Test("Discover and Video accept feedback without declaring it", arguments: [discoverURI, videoURI])
  func blueskyFeedbackFeeds(uri: String) throws {
    let target = FeedInteractionPolicy.target(for: try feed(uri), info: info(uri, accepts: false))
    #expect(target?.feedURI == uri)
  }

  @Test("No target while generator info is loading or lacks a DID")
  func missingInfoOrDID() throws {
    #expect(FeedInteractionPolicy.target(for: try feed(Self.discoverURI), info: nil) == nil)
    #expect(FeedInteractionPolicy.target(
      for: try feed(Self.discoverURI), info: info(Self.discoverURI, did: nil, accepts: true)) == nil)
    #expect(FeedInteractionPolicy.target(
      for: try feed(Self.discoverURI), info: info(Self.discoverURI, did: "", accepts: true)) == nil)
  }

  @Test("Info for a different feed never enables the current one")
  func mismatchedFeedInfo() throws {
    #expect(FeedInteractionPolicy.target(
      for: try feed(Self.thirdPartyURI), info: info(Self.discoverURI, accepts: true)) == nil)
  }

  @Test("Timelines, lists, author and likes feeds never get a target")
  func nonCustomFeeds() throws {
    let accepting = info(Self.thirdPartyURI, accepts: true)
    let listURI = try ATProtocolURI(uriString: "at://did:plc:creator123/app.bsky.graph.list/abc")
    for fetchType: FetchType in [.timeline, .list(listURI), .author("did:plc:creator123"), .likes("did:plc:creator123")] {
      #expect(FeedInteractionPolicy.target(for: fetchType, info: accepting) == nil)
    }
  }

  private func makeGeneratorView(
    uri: String = thirdPartyURI,
    displayName: String = "Cats",
    description: String? = "Feline posts",
    likeCount: Int? = 42,
    likeURI: ATProtocolURI? = nil,
    acceptsInteractions: Bool? = true,
    indexedAt: Date = Date(timeIntervalSinceReferenceDate: 1_000_000)
  ) -> AppBskyFeedDefs.GeneratorView {
    AppBskyFeedDefs.GeneratorView(
      uri: try! ATProtocolURI(uriString: uri),
      cid: CIDString(try! CID.parse("bafyreie5737gdxlw5i64vzichcalba3z2v5n6icifvx5xytvske7mr3hpm")),
      did: try! DID(didString: "did:web:feeds.example.com"),
      creator: AppBskyActorDefs.ProfileView(
        did: try! DID(didString: "did:plc:creator123"),
        handle: try! Handle(handleString: "creator.example.com"),
        displayName: nil, pronouns: nil, description: nil, avatar: nil, associated: nil,
        indexedAt: nil, createdAt: nil, viewer: nil, labels: nil, verification: nil,
        status: nil, debug: nil),
      displayName: displayName,
      description: description,
      descriptionFacets: nil,
      avatar: nil,
      likeCount: likeCount,
      acceptsInteractions: acceptsInteractions,
      labels: nil,
      viewer: likeURI.map { AppBskyFeedDefs.GeneratorViewerState(like: $0) },
      contentMode: nil,
      indexedAt: ATProtocolDate(date: indexedAt)
    )
  }

  @Test("Cached generator info and full view expire after the TTL")
  @MainActor
  func cacheExpiresAfterTTL() {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let cache = FeedGeneratorInfoCache(now: { now })
    #expect(cache.info(for: Self.thirdPartyURI) == nil)
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)

    let view = makeGeneratorView(description: nil, likeCount: nil, indexedAt: now)
    let stored = cache.store(view)
    #expect(stored.acceptsInteractions)
    #expect(cache.info(for: Self.thirdPartyURI) == stored)
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "Cats")

    now = now.addingTimeInterval(FeedGeneratorInfoCache.timeToLive - 1)
    #expect(cache.info(for: Self.thirdPartyURI) == stored)
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "Cats")

    now = now.addingTimeInterval(2)
    #expect(cache.info(for: Self.thirdPartyURI) == nil)
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)
  }

  @Test("Placeholder seeding preserves non-empty descriptions and never overwrites a fresh GeneratorView")
  @MainActor
  func placeholderSeedingAndNonClobbering() {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let cache = FeedGeneratorInfoCache(now: { now })

    // Whitespace-only displayName is ignored.
    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "   ", description: "Ignored"),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI) == nil)

    // Initial seed trims whitespace and stores description.
    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: " John Wayne ", description: " Classic Western discussions "),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI) == FeedGeneratorPlaceholder(
      displayName: "John Wayne",
      description: "Classic Western discussions"
    ))

    // Subsequent seed with nil or empty description must not clobber the existing description.
    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "John Wayne", description: nil),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI)?.description == "Classic Western discussions")

    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "John Wayne", description: "   "),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI)?.description == "Classic Western discussions")

    // Storing a full GeneratorView supersedes the placeholder, and later placeholder seeds cannot overwrite it.
    let fullView = makeGeneratorView(displayName: "John Wayne", description: "Server description", indexedAt: now)
    cache.store(fullView)
    #expect(cache.generator(for: Self.thirdPartyURI)?.description == "Server description")
    #expect(cache.placeholder(for: Self.thirdPartyURI) == nil)

    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "Stale Name", description: "Stale desc"),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "John Wayne")
    #expect(cache.placeholder(for: Self.thirdPartyURI) == nil)

    // Once the full GeneratorView expires, seeding a fresh placeholder succeeds again and expires after TTL.
    now = now.addingTimeInterval(FeedGeneratorInfoCache.timeToLive + 1)
    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "Fresh Topic", description: nil),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI) == FeedGeneratorPlaceholder(displayName: "Fresh Topic", description: nil))

    now = now.addingTimeInterval(FeedGeneratorInfoCache.timeToLive + 1)
    #expect(cache.placeholder(for: Self.thirdPartyURI) == nil)
  }

  @Test("updateLikeState updates cached viewer like and count while preserving generator metadata")
  @MainActor
  func updateLikeStateUpdatesCachedGenerator() throws {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let cache = FeedGeneratorInfoCache(now: { now })
    let likeURI = try ATProtocolURI(uriString: "at://did:plc:viewer123/app.bsky.feed.like/3klike")

    // No-op on cache miss.
    cache.updateLikeState(forFeedURI: Self.thirdPartyURI, likeURI: likeURI, likeCount: 1)
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)

    let initial = makeGeneratorView(displayName: "Cats", description: "Feline posts", likeCount: 10, likeURI: nil, indexedAt: now)
    cache.store(initial)

    // Like
    cache.updateLikeState(forFeedURI: Self.thirdPartyURI, likeURI: likeURI, likeCount: 11)
    let likedView = try #require(cache.generator(for: Self.thirdPartyURI))
    #expect(likedView.viewer?.like == likeURI)
    #expect(likedView.likeCount == 11)
    #expect(likedView.displayName == "Cats")
    #expect(likedView.description == "Feline posts")
    #expect(likedView.acceptsInteractions == true)

    // Unlike back to 0/nil
    cache.updateLikeState(forFeedURI: Self.thirdPartyURI, likeURI: nil, likeCount: nil)
    let unlikedView = try #require(cache.generator(for: Self.thirdPartyURI))
    #expect(unlikedView.viewer?.like == nil)
    #expect(unlikedView.likeCount == nil)
    #expect(unlikedView.displayName == "Cats")

    // Expired entry is evicted rather than mutated.
    now = now.addingTimeInterval(FeedGeneratorInfoCache.timeToLive + 1)
    cache.updateLikeState(forFeedURI: Self.thirdPartyURI, likeURI: likeURI, likeCount: 12)
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)
  }
}
