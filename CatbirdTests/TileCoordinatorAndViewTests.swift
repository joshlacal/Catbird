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
          value: .data(.object([:])),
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
      record: .record(postRecord),
      embed: embed,
      indexedAt: ATProtocolDate(date: Date())
    )
  }
  #endif

  @Test("TileResolutionController ignores errors from canceled tasks after cancel and re-tap")
  @MainActor
  func tileResolutionControllerIgnoresCanceledTaskCompletionAfterRetap() async throws {
    let reference = try #require(
      TileReference.detect(atURI: "at://did:plc:tileauthor123456789/ing.dasl.masl/3mcjwwoqjqs2v")
    )
    let firstStarted = AsyncSignal()
    let firstRelease = AsyncSignal()
    let secondStarted = AsyncSignal()
    let secondRelease = AsyncSignal()
    let fetcher = ControlledTileFetcher(
      firstStarted: firstStarted,
      firstRelease: firstRelease,
      secondStarted: secondStarted,
      secondRelease: secondRelease
    )
    let resolver = TileRecordResolver(
      identityResolver: StubTileIdentityResolver(),
      moderationChecker: AllowTileModerationChecker(),
      recordFetcher: fetcher,
      cacheTTL: 0
    )
    let controller = TileResolutionController()
    let policy = ModerationPolicy(
      accountDID: nil,
      serverAdultContentEnabled: true,
      contentLabelPrefs: [],
      labelerDIDs: [],
      labelerDefinitions: [:],
      isConfirmed: true
    )
    var resolvedTiles: [ResolvedTile] = []

    // Start resolution #1 (parks on firstRelease, then fails with networkFailure when released).
    controller.startResolution(
      reference: reference,
      client: nil,
      moderationPolicy: policy,
      enclosingAuthorDID: nil,
      bypassWarning: false,
      resolver: resolver,
      transition: { next, _ in controller.phase = next },
      onResolved: { resolved in
        resolvedTiles.append(resolved)
        controller.phase = .inlineLive(resolved)
      },
      onErrorPhaseEntered: {}
    )
    await firstStarted.wait()
    #expect(controller.phase == .loading)

    // User cancels loading and immediately taps again before task #1 completes its catch handler.
    controller.cancelLoading { next, _ in controller.phase = next }
    #expect(controller.phase == .idle)

    controller.startResolution(
      reference: reference,
      client: nil,
      moderationPolicy: policy,
      enclosingAuthorDID: nil,
      bypassWarning: false,
      resolver: resolver,
      transition: { next, _ in controller.phase = next },
      onResolved: { resolved in
        resolvedTiles.append(resolved)
        controller.phase = .inlineLive(resolved)
      },
      onErrorPhaseEntered: {}
    )
    await secondStarted.wait()
    let secondTask = controller.resolveTask
    #expect(secondTask != nil)
    #expect(controller.phase == .loading)

    // Release task #1 with an error; it must NOT clear task #2 or overwrite .loading.
    await firstRelease.signal()
    await Task.yield()
    try await Task.sleep(for: .milliseconds(30))
    #expect(controller.resolveTask != nil)
    #expect(controller.phase == .loading)

    // Now let task #2 finish successfully.
    await secondRelease.signal()
    await secondTask?.value
    #expect(resolvedTiles.count == 1)
    if case .inlineLive(let resolved) = controller.phase {
      #expect(resolved.uri == reference.canonicalATURI)
    } else {
      Issue.record("Expected .inlineLive phase after second resolution succeeded, got \(controller.phase)")
    }
    #expect(controller.resolveTask == nil)
  }

  @Test("TileResolutionController ignores late errors arriving after teardown")
  @MainActor
  func tileResolutionControllerIgnoresLateErrorAfterTeardown() async throws {
    let reference = try #require(
      TileReference.detect(atURI: "at://did:plc:tileauthor123456789/ing.dasl.masl/3mcjwwoqjqs2v")
    )
    let firstStarted = AsyncSignal()
    let firstRelease = AsyncSignal()
    let fetcher = ControlledTileFetcher(
      firstStarted: firstStarted,
      firstRelease: firstRelease,
      secondStarted: AsyncSignal(),
      secondRelease: AsyncSignal()
    )
    let resolver = TileRecordResolver(
      identityResolver: StubTileIdentityResolver(),
      moderationChecker: AllowTileModerationChecker(),
      recordFetcher: fetcher,
      cacheTTL: 0
    )
    let controller = TileResolutionController()

    controller.startResolution(
      reference: reference,
      client: nil,
      moderationPolicy: ModerationPolicy(
        accountDID: nil,
        serverAdultContentEnabled: true,
        contentLabelPrefs: [],
        labelerDIDs: [],
        labelerDefinitions: [:],
        isConfirmed: true
      ),
      enclosingAuthorDID: nil,
      bypassWarning: false,
      resolver: resolver,
      transition: { next, _ in controller.phase = next },
      onResolved: { resolved in controller.phase = .inlineLive(resolved) },
      onErrorPhaseEntered: {}
    )
    await firstStarted.wait()

    let inFlightTask = controller.resolveTask
    controller.teardown()
    #expect(controller.phase == .idle)
    #expect(controller.resolveTask == nil)

    await firstRelease.signal()
    await inFlightTask?.value
    #expect(controller.phase == .idle)
    #expect(controller.resolveTask == nil)
  }
}

private actor AsyncSignal {
  private var signaled = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func signal() {
    signaled = true
    let pending = waiters
    waiters.removeAll()
    for waiter in pending {
      waiter.resume()
    }
  }

  func wait() async {
    if signaled { return }
    await withCheckedContinuation { continuation in
      if signaled {
        continuation.resume()
      } else {
        waiters.append(continuation)
      }
    }
  }
}

private struct StubTileIdentityResolver: TileIdentityResolving {
  func resolveHandleToDID(handle: String, client: ATProtoClient?) async throws -> String {
    "did:plc:tileauthor123456789"
  }

  func resolveDIDToPDSURL(did: String, client: ATProtoClient?) async throws -> URL {
    URL(string: "https://pds.example.com")!
  }
}

private struct AllowTileModerationChecker: TileAuthorModerationChecking {
  func checkAuthor(
    did: String,
    client: ATProtoClient?,
    moderationPolicy: ModerationPolicy
  ) async throws -> TileModerationGateResult {
    .allow
  }
}

private actor ControlledTileFetcher: TileRecordFetching {
  private let firstStarted: AsyncSignal
  private let firstRelease: AsyncSignal
  private let secondStarted: AsyncSignal
  private let secondRelease: AsyncSignal
  private var callCount = 0

  init(
    firstStarted: AsyncSignal,
    firstRelease: AsyncSignal,
    secondStarted: AsyncSignal,
    secondRelease: AsyncSignal
  ) {
    self.firstStarted = firstStarted
    self.firstRelease = firstRelease
    self.secondStarted = secondStarted
    self.secondRelease = secondRelease
  }

  func fetchRecord(did: String, rkey: String, pdsURL: URL) async throws -> FetchedTileRecord {
    callCount += 1
    let attempt = callCount
    if attempt == 1 {
      await firstStarted.signal()
      await firstRelease.wait()
      throw TileResolveError.networkFailure("stale first attempt failure")
    }
    await secondStarted.signal()
    await secondRelease.wait()
    let payload = Data("<!doctype html><h1>OK</h1>".utf8)
    let cid = CID.fromBlob(payload).string
    let manifest = TileManifest(
      name: "Minesweeper",
      resources: [
        "/": TileResource(
          src: TileResourceSource(
            type: "blob",
            ref: TileResourceRef(link: cid),
            size: payload.count,
            mimeType: "application/octet-stream"
          ),
          contentType: "text/html"
        )
      ]
    )
    return FetchedTileRecord(
      uri: "at://\(did)/\(TileReference.collection)/\(rkey)",
      cid: "bafyreitestrecordcid1234567890",
      record: TileRecord(
        cid: "bafyreitestmanifestcid1234567890",
        tile: manifest,
        createdAt: Date(timeIntervalSince1970: 1_760_000_000)
      )
    )
  }
}
