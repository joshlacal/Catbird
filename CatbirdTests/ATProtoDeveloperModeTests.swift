//
//  ATProtoDeveloperModeTests.swift
//  CatbirdTests
//
//  Unit tests for Lane C: Stale-Quote CID verification, ATProto URI / DID routing,
//  and Developer Mode preference/menu gating.
//

import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("ATProto Developer Mode: Stale Quote & URI Routing")
struct ATProtoDeveloperModeTests {
  private static let sampleDID = "did:plc:ewvi7nxzyoun6zhxrhs64oiz"
  private static let sampleWebDID = "did:web:catbird.blue"
  private static let pinnedCID = "bafyreiaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  private static let liveCID = "bafyreibbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

  private static func makeQuotedPostView(
    uriString: String,
    cidString: String,
    editedAt: ATProtocolDate? = nil
  ) throws -> AppBskyEmbedRecord.ViewRecord {
    let uri = try ATProtocolURI(uriString: uriString)
    let cid = try CIDString(cidString: cidString)
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: sampleDID),
      handle: try Handle(handleString: "alice.bsky.social"),
      displayName: "Alice"
    )
    let quotedRecord = AppBskyFeedPost(
      text: "Quoted body",
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
    )
    return AppBskyEmbedRecord.ViewRecord(
      uri: uri,
      cid: cid,
      author: author,
      value: ATProtocolUnknown(quotedRecord),
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_100)),
      editedAt: editedAt
    )
  }

  // MARK: - Stale-Quote CID Verification Tests

  @Test("Matching strongRef CID and hydrated recordView CID hides stale-quote badge")
  func matchingQuoteCIDHidesBadge() throws {
    let quotedURIString = "at://\(Self.sampleDID)/app.bsky.feed.post/3k2yihcrp6f2c"
    let quotedURI = try ATProtocolURI(uriString: quotedURIString)
    let strongRef = ComAtprotoRepoStrongRef(uri: quotedURI, cid: try CIDString(cidString: Self.pinnedCID))
    let parentPost = AppBskyFeedPost(
      text: "Check out this post",
      embed: .appBskyEmbedRecord(AppBskyEmbedRecord(record: strongRef)),
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_200))
    )
    let recordView = try Self.makeQuotedPostView(uriString: quotedURIString, cidString: Self.pinnedCID)

    let state = StaleQuoteChecker.check(parentRecord: ATProtocolUnknown(parentPost), recordView: recordView)
    #expect(state == nil)
  }

  @Test("Mismatched strongRef CID produces stale-quote state for app.bsky.embed.record")
  func mismatchedQuoteCIDProducesStaleStateForRecordEmbed() throws {
    let quotedURIString = "at://\(Self.sampleDID)/app.bsky.feed.post/3k2yihcrp6f2c"
    let quotedURI = try ATProtocolURI(uriString: quotedURIString)
    let strongRef = ComAtprotoRepoStrongRef(uri: quotedURI, cid: try CIDString(cidString: Self.pinnedCID))
    let parentPost = AppBskyFeedPost(
      text: "Quoting an earlier revision",
      embed: .appBskyEmbedRecord(AppBskyEmbedRecord(record: strongRef)),
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_200))
    )
    let editedDate = ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_500))
    let recordView = try Self.makeQuotedPostView(
      uriString: quotedURIString,
      cidString: Self.liveCID,
      editedAt: editedDate
    )

    let state = StaleQuoteChecker.check(parentRecord: ATProtocolUnknown(parentPost), recordView: recordView)
    let unwrapped = try #require(state)
    #expect(unwrapped.quotedURI == quotedURI)
    #expect(unwrapped.pinnedCID == Self.pinnedCID)
    #expect(unwrapped.liveCID == Self.liveCID)
    #expect(unwrapped.hasRevisionHistory == true)
    #expect(unwrapped.compactCIDDiffSummary.contains("→"))
  }

  @Test("Mismatched strongRef CID produces stale-quote state for recordWithMedia embeds")
  func mismatchedQuoteCIDProducesStaleStateForRecordWithMedia() throws {
    let quotedURIString = "at://\(Self.sampleDID)/app.bsky.feed.post/3k2yihcrp6f2d"
    let quotedURI = try ATProtocolURI(uriString: quotedURIString)
    let strongRef = ComAtprotoRepoStrongRef(uri: quotedURI, cid: try CIDString(cidString: Self.pinnedCID))
    let external = AppBskyEmbedExternal.External(
      uri: URI(uriString: "https://catbird.blue"),
      title: "Catbird",
      description: "Native ATProto client"
    )
    let rwm = AppBskyEmbedRecordWithMedia(
      record: AppBskyEmbedRecord(record: strongRef),
      media: .appBskyEmbedExternal(AppBskyEmbedExternal(external: external))
    )
    let parentPost = AppBskyFeedPost(
      text: "Quote with media",
      embed: .appBskyEmbedRecordWithMedia(rwm),
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_300))
    )
    let recordView = try Self.makeQuotedPostView(uriString: quotedURIString, cidString: Self.liveCID)

    let unwrapped = try #require(
      StaleQuoteChecker.check(parentRecord: ATProtocolUnknown(parentPost), recordView: recordView)
    )
    #expect(unwrapped.pinnedCID == Self.pinnedCID)
    #expect(unwrapped.liveCID == Self.liveCID)
    #expect(unwrapped.hasRevisionHistory == false)
  }

  @Test("Stale-quote check also handles raw ATProtoData parent records")
  func staleQuoteCheckHandlesUntypedATProtoData() throws {
    let quotedURIString = "at://\(Self.sampleDID)/app.bsky.feed.post/3k2yihcrp6f2e"
    let rawParentData: ATProtoData = .object([
      "$type": .string("app.bsky.feed.post"),
      "text": .string("Raw record quote"),
      "embed": .object([
        "$type": .string("app.bsky.embed.record"),
        "record": .object([
          "uri": .string(quotedURIString),
          "cid": .string(Self.pinnedCID)
        ])
      ])
    ])
    let recordView = try Self.makeQuotedPostView(uriString: quotedURIString, cidString: Self.liveCID)

    let unwrapped = try #require(
      StaleQuoteChecker.check(parentRecord: ATProtocolUnknown(data: rawParentData), recordView: recordView)
    )
    #expect(unwrapped.pinnedCID == Self.pinnedCID)
    #expect(unwrapped.liveCID == Self.liveCID)
  }

  // MARK: - ATProto URI & DID Router Tests

  @Test("Routes at:// URIs for post, profile, feedgen, list, starter pack, and non-Bluesky collections")
  func routesAllStandardAndArbitraryATURIs() throws {
    let cases: [(String, ATProtoResolvedRoute)] = [
      (
        "at://\(Self.sampleDID)/app.bsky.feed.post/3k2yihcrp6f2c",
        .navigation(.post(try ATProtocolURI(uriString: "at://\(Self.sampleDID)/app.bsky.feed.post/3k2yihcrp6f2c")))
      ),
      (
        "at://\(Self.sampleDID)/app.bsky.actor.profile/self",
        .navigation(.profile(Self.sampleDID))
      ),
      (
        "at://\(Self.sampleDID)/app.bsky.feed.generator/whats-hot",
        .navigation(.feed(try ATProtocolURI(uriString: "at://\(Self.sampleDID)/app.bsky.feed.generator/whats-hot")))
      ),
      (
        "at://\(Self.sampleDID)/app.bsky.graph.list/3k2listrkey",
        .navigation(.list(try ATProtocolURI(uriString: "at://\(Self.sampleDID)/app.bsky.graph.list/3k2listrkey")))
      ),
      (
        "at://\(Self.sampleDID)/app.bsky.graph.starterpack/3k2packrkey",
        .navigation(
          .starterPack(try ATProtocolURI(uriString: "at://\(Self.sampleDID)/app.bsky.graph.starterpack/3k2packrkey"))
        )
      ),
      (
        "at://\(Self.sampleDID)/sh.tangled.repo/3k2tanglerepo",
        .recordInspector(
          .record(uri: try ATProtocolURI(uriString: "at://\(Self.sampleDID)/sh.tangled.repo/3k2tanglerepo"))
        )
      )
    ]

    for (rawURI, expected) in cases {
      let parsed = try #require(ATProtoURIResolver.parse(rawURI))
      #expect(ATProtoURIResolver.route(for: parsed) == expected)
    }
  }

  @Test("Parses did:plc and did:web strings cleanly and rejects normal search queries")
  func parsesDIDsAndRejectsOrdinaryQueries() throws {
    let parsedPLC = try #require(ATProtoURIResolver.parse("  \(Self.sampleDID)  "))
    #expect(parsedPLC == .did(Self.sampleDID))
    #expect(ATProtoURIResolver.route(for: parsedPLC) == .navigation(.profile(Self.sampleDID)))

    let parsedWeb = try #require(ATProtoURIResolver.parse("<\(Self.sampleWebDID)>"))
    #expect(parsedWeb == .did(Self.sampleWebDID))
    #expect(ATProtoURIResolver.route(for: parsedWeb) == .navigation(.profile(Self.sampleWebDID)))

    #expect(ATProtoURIResolver.parse("hello world") == nil)
    #expect(ATProtoURIResolver.parse("from:alice.bsky.social") == nil)
    #expect(ATProtoURIResolver.parse("did you see that?") == nil)
    #expect(ATProtoURIResolver.parse("at://") == nil)
  }

  @Test("Async resolution canonicalizes handle-authority at:// URIs to DID authority")
  func resolvesHandleAuthorityATURI() async throws {
    let handleURI = "AT://alice.bsky.social/app.bsky.feed.post/3k2handlepost"
    let resolved = await ATProtoURIResolver.resolve(handleURI) { handle in
      #expect(handle == "alice.bsky.social")
      return Self.sampleDID
    }

    let expectedURI = try ATProtocolURI(uriString: "at://\(Self.sampleDID)/app.bsky.feed.post/3k2handlepost")
    #expect(resolved == .navigation(.post(expectedURI)))
  }

  // MARK: - Settings & Menu Gating Tests

  @Test("ATProtoDeveloperSettings persists preference in UserDefaults")
  func developerSettingsPersistence() {
    let suiteName = "blue.catbird.tests.devmode.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = ATProtoDeveloperSettings(defaults: defaults)
    #expect(settings.isEnabled == false)
    settings.isEnabled = true
    #expect(defaults.bool(forKey: ATProtoDeveloperSettings.storageKey) == true)

    let reloaded = ATProtoDeveloperSettings(defaults: defaults)
    #expect(reloaded.isEnabled == true)
  }

  @Test("Profile and Feed menu descriptors gate developer actions on Developer Mode")
  func menuDescriptorsGateDeveloperActions() {
    let offProfile = Self.makeProfileMenu(developerMode: false)
    #expect(!offProfile.sections.contains(where: { $0.id == "developer" }))

    let onProfile = Self.makeProfileMenu(developerMode: true)
    #expect(onProfile.sections.first(where: { $0.id == "developer" })?.items.count == 3)

    let onFeed = FeedMenuDescriptor.overflowMenu(
      context: FeedMenuContext(
        hasShowInHome: false,
        isCopilotAvailable: false,
        generatorURI: "at://\(Self.sampleDID)/app.bsky.feed.generator/whats-hot",
        generatorCID: Self.liveCID,
        creatorDID: Self.sampleDID,
        likeMenuTitle: "Like",
        isLiked: false,
        isLiking: false,
        displayedLikeCount: 10,
        shareURL: nil,
        isDeveloperModeEnabled: true
      )
    )
    #expect(onFeed.sections.first(where: { $0.id == "developer" })?.items.count == 3)
  }

  private static func makeProfileMenu(developerMode: Bool) -> ProfileMenuDescriptor {
    ProfileMenuDescriptor.otherUser(
      context: ProfileOtherUserMenuContext(
        did: Self.sampleDID,
        handle: "alice.bsky.social",
        shareURL: nil,
        hasGermAction: false,
        verificationAction: nil,
        isLabeler: false,
        isSubscribedToLabeler: false,
        isCopilotAvailable: false,
        areRepostsMuted: false,
        isMuting: false,
        muteRemainingDescription: nil,
        isBlocking: false,
        isDeveloperModeEnabled: developerMode
      )
    )
  }
}
