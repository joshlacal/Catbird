import Foundation
import Petrel
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("Tile Coordinator, Action Policy, and Height Estimation Tests")
struct TileCoordinatorAndViewTests {
  @Test("ActiveTileCoordinator enforces a single active inline tile and clean deactivation/clear")
  @MainActor
  func activeTileCoordinatorEnforcesSingleActiveInlineTileAndClear() {
    let coordinator = ActiveTileCoordinator()
    #expect(coordinator.activeInlineTileID == nil)
    #expect(coordinator.isActive("postA:tile1") == false)

    coordinator.activate("postA:tile1")
    #expect(coordinator.activeInlineTileID == "postA:tile1")
    #expect(coordinator.isActive("postA:tile1") == true)
    #expect(coordinator.isActive("postB:tile2") == false)

    // Activating a second tile replaces the first
    coordinator.activate("postB:tile2")
    #expect(coordinator.activeInlineTileID == "postB:tile2")
    #expect(coordinator.isActive("postA:tile1") == false)
    #expect(coordinator.isActive("postB:tile2") == true)

    // Deactivating a non-active tile leaves the currently active tile intact
    coordinator.deactivate("postA:tile1")
    #expect(coordinator.activeInlineTileID == "postB:tile2")
    #expect(coordinator.isActive("postB:tile2") == true)

    // Deactivating the active tile clears it
    coordinator.deactivate("postB:tile2")
    #expect(coordinator.activeInlineTileID == nil)

    // Clear resets any active tile
    coordinator.activate("postC:tile3")
    coordinator.clear()
    #expect(coordinator.activeInlineTileID == nil)
  }

  @Test("TileEmbedActionPolicy respects useWebViewEmbeds, presentationMode, and sourceURL")
  func tileEmbedActionPolicyRespectsUseWebViewEmbedsAndPresentationMode() throws {
    let sourceURL = try #require(URL(string: "https://appmosphe.re/@rpg.actor/3n3kjmiklzk24"))

    #expect(
      TileEmbedActionPolicy.resolveAction(
        useWebViewEmbeds: false,
        presentationMode: .inlineWithSheetExpand,
        sourceURL: sourceURL
      ) == .openExternalBrowser(sourceURL)
    )

    #expect(
      TileEmbedActionPolicy.resolveAction(
        useWebViewEmbeds: false,
        presentationMode: .sheetOnly,
        sourceURL: sourceURL
      ) == .openExternalBrowser(sourceURL)
    )

    #expect(
      TileEmbedActionPolicy.resolveAction(
        useWebViewEmbeds: false,
        presentationMode: .inlineWithSheetExpand,
        sourceURL: nil
      ) == .unavailableNotice
    )

    #expect(
      TileEmbedActionPolicy.resolveAction(
        useWebViewEmbeds: true,
        presentationMode: .sheetOnly,
        sourceURL: sourceURL
      ) == .presentSheet
    )

    #expect(
      TileEmbedActionPolicy.resolveAction(
        useWebViewEmbeds: true,
        presentationMode: .inlineWithSheetExpand,
        sourceURL: sourceURL
      ) == .activateInline
    )
  }

  #if os(iOS)
  @Test("PostHeightCalculator estimates deterministic idle heights for external appmosphe.re tile embeds")
  @MainActor
  func postHeightCalculatorEstimatesExternalTileEmbedHeight() throws {
    let config = PostHeightCalculator.Config.standard(
      containerWidth: 390,
      traitCollection: UITraitCollection(horizontalSizeClass: .compact)
    )
    let calculator = PostHeightCalculator(config: config)

    let basePost = try makePost(rkey: "base", embed: nil)
    let baseHeight = calculator.calculateHeight(for: basePost)

    let tileWithBannerAndDesc = AppBskyEmbedExternal.View(
      external: AppBskyEmbedExternal.ViewExternal(
        uri: URI(uriString: "https://appmosphe.re/@rpg.actor/3n3kjmiklzk24"),
        title: "Awaken · appmosphe.re",
        description: "Interactive visual story",
        thumb: URI(uriString: "https://cdn.bsky.app/img/banner.jpg")
      )
    )
    let bannerPost = try makePost(
      rkey: "tile-banner",
      embed: .appBskyEmbedExternalView(tileWithBannerAndDesc)
    )
    let bannerHeight = calculator.calculateHeight(for: bannerPost)

    let tileWithoutBannerOrDesc = AppBskyEmbedExternal.View(
      external: AppBskyEmbedExternal.ViewExternal(
        uri: URI(uriString: "https://appmosphe.re/@rpg.actor/3n3kjmiklzk24"),
        title: "Awaken · appmosphe.re",
        description: "",
        thumb: nil
      )
    )
    let compactPost = try makePost(
      rkey: "tile-compact",
      embed: .appBskyEmbedExternalView(tileWithoutBannerOrDesc)
    )
    let compactHeight = calculator.calculateHeight(for: compactPost)

    let expectedBannerDelta = config.contentSpacing
      + TileCardMetrics.estimatedIdleHeight(hasBanner: true, hasDescription: true)
    let expectedCompactDelta = config.contentSpacing
      + TileCardMetrics.estimatedIdleHeight(hasBanner: false, hasDescription: false)

    #expect(bannerHeight - baseHeight == expectedBannerDelta)
    #expect(compactHeight - baseHeight == expectedCompactDelta)
    #expect(bannerHeight > compactHeight)
    #expect(compactHeight > baseHeight)
  }

  @Test("PostHeightCalculator estimates tile card height for ing.dasl.masl record embeds instead of deleted-post height")
  @MainActor
  func postHeightCalculatorEstimatesRecordNotFoundAndViewRecordTileHeight() throws {
    let config = PostHeightCalculator.Config.standard(
      containerWidth: 390,
      traitCollection: UITraitCollection(horizontalSizeClass: .compact)
    )
    let calculator = PostHeightCalculator(config: config)

    let basePost = try makePost(rkey: "rec-base", embed: nil)
    let baseHeight = calculator.calculateHeight(for: basePost)

    let deletedPostEmbed = AppBskyEmbedRecord.View(
      record: .appBskyEmbedRecordViewNotFound(
        AppBskyEmbedRecord.ViewNotFound(
          uri: try ATProtocolURI(uriString: "at://did:plc:abc/app.bsky.feed.post/3m123"),
          notFound: true
        )
      )
    )
    let deletedPost = try makePost(
      rkey: "rec-deleted",
      embed: .appBskyEmbedRecordView(deletedPostEmbed)
    )
    let deletedHeight = calculator.calculateHeight(for: deletedPost)

    let tileNotFoundEmbed = AppBskyEmbedRecord.View(
      record: .appBskyEmbedRecordViewNotFound(
        AppBskyEmbedRecord.ViewNotFound(
          uri: try ATProtocolURI(uriString: "at://did:plc:abc/ing.dasl.masl/3m123"),
          notFound: true
        )
      )
    )
    let tileNotFoundPost = try makePost(
      rkey: "rec-tile-notfound",
      embed: .appBskyEmbedRecordView(tileNotFoundEmbed)
    )
    let tileNotFoundHeight = calculator.calculateHeight(for: tileNotFoundPost)

    let expectedTileDelta = config.contentSpacing
      + TileCardMetrics.estimatedIdleHeight(hasBanner: false, hasDescription: true)
    #expect(tileNotFoundHeight - baseHeight == expectedTileDelta)
    #expect(tileNotFoundHeight > deletedHeight)

    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:abc"),
      handle: try Handle(handleString: "author.example")
    )
    let tileViewRecordEmbed = AppBskyEmbedRecord.View(
      record: .appBskyEmbedRecordViewRecord(
        AppBskyEmbedRecord.ViewRecord(
          uri: try ATProtocolURI(uriString: "at://did:plc:abc/ing.dasl.masl/3m456"),
          cid: CIDString(CID.fromBlob(Data("tile".utf8))),
          author: author,
          value: .object([:]),
          indexedAt: ATProtocolDate(date: Date())
        )
      )
    )
    let tileViewRecordPost = try makePost(
      rkey: "rec-tile-view",
      embed: .appBskyEmbedRecordView(tileViewRecordEmbed)
    )
    let tileViewRecordHeight = calculator.calculateHeight(for: tileViewRecordPost)
    #expect(tileViewRecordHeight - baseHeight == expectedTileDelta)
  }

  private func makePost(
    rkey: String,
    embed: AppBskyFeedDefs.PostViewEmbedUnion?
  ) throws -> AppBskyFeedDefs.PostView {
    let postRecord = AppBskyFeedPost(
      text: "Check out this Web Tile",
      createdAt: ATProtocolDate(date: Date())
    )
    return AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://did:plc:poster/app.bsky.feed.post/\(rkey)"),
      cid: CIDString(CID.fromBlob(Data(rkey.utf8))),
      author: AppBskyActorDefs.ProfileViewBasic(
        did: try DID(didString: "did:plc:poster"),
        handle: try Handle(handleString: "poster.example")
      ),
      record: .knownType(postRecord),
      embed: embed,
      indexedAt: ATProtocolDate(date: Date())
    )
  }
  #endif
}
