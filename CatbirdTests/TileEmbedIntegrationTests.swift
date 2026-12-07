import Foundation
import Petrel
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("Tile Embed Integration Tests")
struct TileEmbedIntegrationTests {
  @Test("ActiveTileCoordinator enforces single active inline tile, scoped deactivation, and clear")
  @MainActor
  func activeTileCoordinatorEnforcesSingleActiveInlineTileAndClear() {
    let coordinator = ActiveTileCoordinator()
    #expect(coordinator.activeInlineTileID == nil)

    coordinator.activate("postA:tile1")
    #expect(coordinator.activeInlineTileID == "postA:tile1")

    coordinator.activate("postB:tile2")
    #expect(coordinator.activeInlineTileID == "postB:tile2")

    // Deactivating the older tile must not disturb the currently active tile.
    coordinator.deactivate("postA:tile1")
    #expect(coordinator.activeInlineTileID == "postB:tile2")

    coordinator.clear()
    #expect(coordinator.activeInlineTileID == nil)
  }

  #if os(iOS)
  @Test("PostHeightCalculator estimates deterministic idle height for external appmosphe.re tile embeds")
  @MainActor
  func postHeightCalculatorEstimatesExternalTileEmbedHeight() throws {
    let config = PostHeightCalculator.Config.standard(
      containerWidth: 390,
      traitCollection: UITraitCollection(horizontalSizeClass: .compact)
    )
    let calculator = PostHeightCalculator(config: config)
    let basePost = try makePost(rkey: "base", embed: nil)
    let baseHeight = calculator.calculateHeight(for: basePost)
    let tileURI = URI(uriString: "https://appmosphe.re/@rpg.actor/3n3kjmiklzk24")

    let withThumb = AppBskyEmbedExternal.View(
      external: AppBskyEmbedExternal.ViewExternal(
        uri: tileURI,
        title: "Awaken",
        description: "Interactive DASL Web Tile",
        thumb: URI(uriString: "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:abc/thumb@jpeg")
      )
    )
    let withoutThumb = AppBskyEmbedExternal.View(
      external: AppBskyEmbedExternal.ViewExternal(
        uri: tileURI,
        title: "Awaken",
        description: "",
        thumb: nil
      )
    )

    let withThumbHeight = calculator.calculateHeight(
      for: try makePost(rkey: "thumb", embed: .appBskyEmbedExternalView(withThumb))
    )
    let withoutThumbHeight = calculator.calculateHeight(
      for: try makePost(rkey: "nothumb", embed: .appBskyEmbedExternalView(withoutThumb))
    )

    let expectedDelta = TileCardMetrics.estimatedIdleHeight(hasBanner: true, hasDescription: true)
      - TileCardMetrics.estimatedIdleHeight(hasBanner: false, hasDescription: false)
    #expect(withThumbHeight > withoutThumbHeight)
    #expect(withoutThumbHeight > baseHeight)
    #expect(abs((withThumbHeight - withoutThumbHeight) - expectedDelta) < 0.5)
  }

  @Test("PostHeightCalculator estimates tile placeholder height for ing.dasl.masl record embeds")
  @MainActor
  func postHeightCalculatorEstimatesRecordNotFoundTileHeight() throws {
    let config = PostHeightCalculator.Config.standard(
      containerWidth: 390,
      traitCollection: UITraitCollection(horizontalSizeClass: .compact)
    )
    let calculator = PostHeightCalculator(config: config)
    let tileATURI = try ATProtocolURI(uriString: "at://did:plc:abc1234567890/ing.dasl.masl/3m123")
    let deletedPostURI = try ATProtocolURI(uriString: "at://did:plc:abc1234567890/app.bsky.feed.post/3m123")

    let tileRecordEmbed = AppBskyEmbedRecord.View(
      record: .appBskyEmbedRecordViewNotFound(
        AppBskyEmbedRecord.ViewNotFound(uri: tileATURI, notFound: true)
      )
    )
    let deletedPostEmbed = AppBskyEmbedRecord.View(
      record: .appBskyEmbedRecordViewNotFound(
        AppBskyEmbedRecord.ViewNotFound(uri: deletedPostURI, notFound: true)
      )
    )

    let tileHeight = calculator.calculateHeight(
      for: try makePost(rkey: "tilerec", embed: .appBskyEmbedRecordView(tileRecordEmbed))
    )
    let deletedHeight = calculator.calculateHeight(
      for: try makePost(rkey: "delrec", embed: .appBskyEmbedRecordView(deletedPostEmbed))
    )

    let expectedTileCard = TileCardMetrics.estimatedIdleHeight(hasBanner: false, hasDescription: true)
    #expect(abs((tileHeight - deletedHeight) - (expectedTileCard - 60)) < 0.5)
  }
  #endif

  @Test("RecordEmbedView.tileReference handles ing.dasl.masl viewNotFound while ignoring feed posts")
  func recordEmbedTileDetectionHandlesViewNotFound() throws {
    let tileURI = try ATProtocolURI(uriString: "at://did:plc:izttpdp3l6vss5crelt5kcux/ing.dasl.masl/3mcjwwoqjqs2v")
    let postURI = try ATProtocolURI(uriString: "at://did:plc:izttpdp3l6vss5crelt5kcux/app.bsky.feed.post/3mcjwwoqjqs2v")

    let tileNotFound = AppBskyEmbedRecord.ViewRecordUnion.appBskyEmbedRecordViewNotFound(
      AppBskyEmbedRecord.ViewNotFound(uri: tileURI, notFound: true)
    )
    let extractedNotFound = RecordEmbedView.tileReference(for: tileNotFound)
    #expect(extractedNotFound != nil)
    #expect(extractedNotFound?.0.canonicalATURI == "at://did:plc:izttpdp3l6vss5crelt5kcux/ing.dasl.masl/3mcjwwoqjqs2v")
    #expect(extractedNotFound?.1 == nil)

    let postNotFound = AppBskyEmbedRecord.ViewRecordUnion.appBskyEmbedRecordViewNotFound(
      AppBskyEmbedRecord.ViewNotFound(uri: postURI, notFound: true)
    )
    #expect(RecordEmbedView.tileReference(for: postNotFound) == nil)
  }

  @Test("RecordEmbedView.tileReference decodes ing.dasl.masl viewRecord metadata")
  func recordEmbedTileDetectionHandlesViewRecord() throws {
    let tileURI = try ATProtocolURI(uriString: "at://did:plc:izttpdp3l6vss5crelt5kcux/ing.dasl.masl/3mcjwwoqjqs2v")
    let tileJSON = Data(
      """
      {
        "$type": "ing.dasl.masl",
        "cid": "bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku",
        "createdAt": "2026-06-15T12:00:00.000Z",
        "tile": {
          "name": "Minesweeper",
          "description": "Classic puzzle game",
          "resources": {
            "/": {
              "src": {
                "$link": "bafkreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku"
              },
              "content-type": "text/html"
            }
          }
        }
      }
      """.utf8
    )
    let decodedContainer = try JSONDecoder().decode(ATProtocolUnknown.self, from: tileJSON)
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:izttpdp3l6vss5crelt5kcux"),
      handle: try Handle(handleString: "tile.example")
    )
    let viewRecord = AppBskyEmbedRecord.ViewRecord(
      uri: tileURI,
      cid: CIDString(CID.fromBlob(tileJSON)),
      author: author,
      value: decodedContainer,
      labels: nil,
      replyCount: nil,
      repostCount: nil,
      likeCount: nil,
      quoteCount: nil,
      embeds: nil,
      indexedAt: ATProtocolDate(date: Date())
    )

    let extractedRecord = RecordEmbedView.tileReference(for: .appBskyEmbedRecordViewRecord(viewRecord))
    #expect(extractedRecord != nil)
    #expect(extractedRecord?.0.previewTitle == "Minesweeper")
    #expect(extractedRecord?.0.previewDescription == "Classic puzzle game")
    #expect(extractedRecord?.1?.tile.name == "Minesweeper")
  }

  @Test("RecordEmbedView.quotedTileModerationPresentation preserves content and media warning labels on quoted tiles")
  func quotedTileModerationPreservesContentAndMediaLabels() throws {
    let tileURIString = "at://did:plc:izttpdp3l6vss5crelt5kcux/ing.dasl.masl/3mcjwwoqjqs2v"
    let tileURI = try ATProtocolURI(uriString: tileURIString)
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:izttpdp3l6vss5crelt5kcux"),
      handle: try Handle(handleString: "tile.example")
    )

    let contentLabel = try RenderingFixtures.label("custom", uri: tileURIString, src: RenderingFixtures.customLabelerDID)
    let contentLabeledRecord = AppBskyEmbedRecord.ViewRecord(
      uri: tileURI,
      cid: CIDString(CID.fromBlob(Data("content-labeled-tile".utf8))),
      author: author,
      value: .data(.object([:])),
      labels: [contentLabel],
      replyCount: nil,
      repostCount: nil,
      likeCount: nil,
      quoteCount: nil,
      embeds: nil,
      indexedAt: ATProtocolDate(date: Date())
    )
    let contentPolicy = RenderingFixtures.customLabelerPolicy(blurs: "content", severity: "alert")
    let contentModeration = try #require(
      RecordEmbedView.quotedTileModerationPresentation(
        for: .appBskyEmbedRecordViewRecord(contentLabeledRecord),
        policy: contentPolicy
      )
    )
    #expect(contentModeration.body.blur == true)

    let mediaLabel = try RenderingFixtures.label("nudity", uri: tileURIString)
    let mediaLabeledRecord = AppBskyEmbedRecord.ViewRecord(
      uri: tileURI,
      cid: CIDString(CID.fromBlob(Data("media-labeled-tile".utf8))),
      author: author,
      value: .data(.object([:])),
      labels: [mediaLabel],
      replyCount: nil,
      repostCount: nil,
      likeCount: nil,
      quoteCount: nil,
      embeds: nil,
      indexedAt: ATProtocolDate(date: Date())
    )
    let mediaPolicy = RenderingFixtures.policy(adult: true, labels: ["nudity": "warn"])
    let mediaModeration = try #require(
      RecordEmbedView.quotedTileModerationPresentation(
        for: .appBskyEmbedRecordViewRecord(mediaLabeledRecord),
        policy: mediaPolicy
      )
    )
    #expect(mediaModeration.media.blur == true)

    let cleanRecord = AppBskyEmbedRecord.ViewRecord(
      uri: tileURI,
      cid: CIDString(CID.fromBlob(Data("clean-tile".utf8))),
      author: author,
      value: .data(.object([:])),
      labels: nil,
      replyCount: nil,
      repostCount: nil,
      likeCount: nil,
      quoteCount: nil,
      embeds: nil,
      indexedAt: ATProtocolDate(date: Date())
    )
    let cleanModeration = try #require(
      RecordEmbedView.quotedTileModerationPresentation(
        for: .appBskyEmbedRecordViewRecord(cleanRecord),
        policy: mediaPolicy
      )
    )
    #expect(cleanModeration.body.blur == false)
    #expect(cleanModeration.media.blur == false)
  }

  @Test("TileLiveView link confirmation message preserves full un-truncated URL and host")
  func tileLiveViewLinkConfirmationPreservesFullURL() throws {
    let url = try #require(
      URL(string: "https://example.com/path/to/page?token=abc123&redirect=https%3A%2F%2Fevil.invalid#frag")
    )
    let message = TileLiveView.linkConfirmationMessage(for: url)
    #expect(message.contains("example.com"))
    #expect(message.contains(url.absoluteString))
  }

  private func makePost(
    rkey: String,
    embed: AppBskyFeedDefs.PostViewEmbedUnion?
  ) throws -> AppBskyFeedDefs.PostView {
    let post = AppBskyFeedPost(text: "Check out this Web Tile", createdAt: ATProtocolDate(date: Date()))
    return AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://did:plc:author123456789/app.bsky.feed.post/\(rkey)"),
      cid: CIDString(CID.fromBlob(Data(rkey.utf8))),
      author: AppBskyActorDefs.ProfileViewBasic(
        did: try DID(didString: "did:plc:author123456789"),
        handle: try Handle(handleString: "author.example")
      ),
      record: .record(post),
      embed: embed,
      bookmarkCount: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 0,
      quoteCount: 0,
      indexedAt: ATProtocolDate(date: Date()),
      viewer: nil,
      labels: nil,
      threadgate: nil,
      debug: nil
    )
  }
}
