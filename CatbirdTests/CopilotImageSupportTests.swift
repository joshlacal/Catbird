import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Catbird

struct CopilotImageSupportTests {
  @Test func requiresOSAvailableModelAndVision() {
    #expect(CopilotImageSupport.gateReason(supportedOS: false, modelAvailable: true, supportsVision: true) != nil)
    #expect(CopilotImageSupport.gateReason(supportedOS: true, modelAvailable: false, supportsVision: true) != nil)
    #expect(CopilotImageSupport.gateReason(supportedOS: true, modelAvailable: true, supportsVision: false) != nil)
    #expect(CopilotImageSupport.gateReason(supportedOS: true, modelAvailable: true, supportsVision: true) == nil)
  }

  @Test func candidatesBelongOnlyToSelectedStillImagesAndExactRecord() throws {
    let original = context()
    let candidates = original.imageCandidates
    #expect(candidates.count == 2)
    #expect(candidates.map(\.label) == ["Image 1", "Image 3"])
    #expect(candidates.first?.thumbnailURL?.absoluteString == "https://example.test/first")
    #expect(Set(candidates.map(\.id)).count == 2)
    #expect(original.imageCandidates == candidates)
    guard case .post(let uri, _, let author, let text, let snapshot) = original else { return }
    let replaced = CopilotContext.post(uri: uri, cid: "replacement", authorDID: author, text: text, evidence: snapshot)
    #expect(replaced.imageCandidates.isEmpty)
    #expect(CopilotContext.post(uri: uri, cid: "cid", authorDID: "did:plc:other", text: text, evidence: snapshot).imageCandidates.isEmpty)
    #expect(CopilotContext.search(query: "images").imageCandidates.isEmpty)
  }

  @Test func neverLoadsWithoutAnExplicitCurrentSelection() async throws {
    let calls = LoadCalls()
    let original = context()
    let none = try await CopilotImageSupport.prepare(selectedImageID: nil, context: original, unavailableReason: nil,
      authorize: { true }, load: { url in await calls.record(url); return try Self.image() })
    #expect(none.image == nil && none.evidence == nil)
    let invalid = try await CopilotImageSupport.prepare(selectedImageID: "stale-or-invented", context: original,
      unavailableReason: nil, authorize: { true }, load: { url in await calls.record(url); return try Self.image() })
    #expect(invalid.image == nil)
    #expect(invalid.evidence?.text.contains("no longer belongs") == true)
    #expect(await calls.urls.isEmpty)
  }

  @Test func loadsExactlyOneChosenImageAndReportsItsCoverage() async throws {
    let original = context()
    let selected = try #require(original.imageCandidates.last)
    let calls = LoadCalls()
    let prepared = try await CopilotImageSupport.prepare(selectedImageID: selected.id, context: original,
      unavailableReason: nil, authorize: { true }, load: { url in await calls.record(url); return try Self.image() })
    #expect(await calls.urls == [selected.thumbnailURL!])
    #expect(prepared.image != nil)
    #expect(prepared.candidate?.id == selected.id)
    #expect(prepared.evidence?.origin == "selected_image")
    #expect(prepared.evidence?.text.contains("Image 3 inspected on device") == true)
    #expect(prepared.evidence?.sources.first?.uri == "at://did:plc:a/app.bsky.feed.post/1")
  }

  @Test func selectedHydratedOriginalIsPreferredOverItsPreview() async throws {
    let uri = "at://did:plc:a/app.bsky.feed.post/fullsize"
    let fullsize = URL(string: "https://example.test/original")!
    let snapshot = CopilotPostEvidence(selectedPost: .init(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Text",
      media: [.init(kind: .image, altText: "Supplied alt", thumbnailURL: URL(string: "https://example.test/thumb"), imageURL: fullsize)]),
      quotedPosts: [], coverage: [])
    let context = CopilotContext.post(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Text", evidence: snapshot)
    let calls = LoadCalls()
    let prepared = try await CopilotImageSupport.prepare(selectedImageID: context.imageCandidates.first?.id,
      context: context, unavailableReason: nil, authorize: { true }, load: { url in await calls.record(url); return try Self.image() })
    #expect(await calls.urls == [fullsize])
    #expect(prepared.evidence?.text.contains("resized still image") == true)
    #expect(prepared.evidence?.text.contains("1024 pixels") == true)
  }

  @Test func unsupportedAndLoadFailureUseTruthfulMetadataCoverage() async throws {
    let original = context()
    let selected = try #require(original.imageCandidates.first)
    let calls = LoadCalls()
    let unsupported = try await CopilotImageSupport.prepare(selectedImageID: selected.id, context: original,
      unavailableReason: "Model has no vision", authorize: { true }, load: { url in await calls.record(url); return try Self.image() })
    #expect(await calls.urls.isEmpty)
    #expect(unsupported.image == nil)
    #expect(unsupported.evidence?.text.contains("Image not inspected: Model has no vision") == true)
    let failed = try await CopilotImageSupport.prepare(selectedImageID: selected.id, context: original,
      unavailableReason: nil, authorize: { true }, load: { _ in throw TestError.loadFailed })
    #expect(failed.image == nil)
    #expect(failed.evidence?.text.contains("Available text and attachment metadata only") == true)
    #expect(original.imageCandidates.first?.altText == "First supplied description")
  }

  @Test func cancellationAfterImageLoadCannotBecomeFallbackOrEvidence() async {
    let original = context()
    let task = Task {
      try await CopilotImageSupport.prepare(selectedImageID: original.imageCandidates.first?.id,
        context: original, unavailableReason: nil, authorize: { true }, load: { _ in
          withUnsafeCurrentTask { $0?.cancel() }
          return try Self.image()
        })
    }
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  @Test func loaderRestrictsURLBytesAndDimensionsAndRejectsAnimatedOrInvalidData() throws {
    #expect(CopilotImageSupport.isAllowedURL(URL(string: "https://example.test/image")!))
    #expect(!CopilotImageSupport.isAllowedURL(URL(string: "file:///tmp/image.png")!))
    #expect(!CopilotImageSupport.isAllowedURL(URL(string: "https://user:password@example.test/image")!))
    #expect(throws: (any Error).self) { try CopilotImageSupport.decodeThumbnail(Data("not an image".utf8)) }
    #expect(throws: (any Error).self) {
      try CopilotImageSupport.decodeThumbnail(Data(repeating: 0, count: CopilotImageSupport.maximumDownloadBytes + 1))
    }
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try Self.image(width: 2_048, height: 1_024), nil)
    #expect(CGImageDestinationFinalize(destination))
    let decoded = try CopilotImageSupport.decodeThumbnail(data as Data)
    #expect(decoded.width <= CopilotImageSupport.maximumImageDimension)
    #expect(decoded.height <= CopilotImageSupport.maximumImageDimension)
    let animated = NSMutableData()
    let gif = try #require(CGImageDestinationCreateWithData(animated, "com.compuserve.gif" as CFString, 2, nil))
    let animationProperties: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
    CGImageDestinationSetProperties(gif, animationProperties as CFDictionary)
    let frameProperties: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]]
    // Distinct, timed frames prevent the encoder from coalescing this fixture
    // into a still image. Qualify the fixture itself before testing rejection.
    CGImageDestinationAddImage(gif, try Self.image(gray: 0), frameProperties as CFDictionary)
    CGImageDestinationAddImage(gif, try Self.image(gray: 1), frameProperties as CFDictionary)
    #expect(CGImageDestinationFinalize(gif))
    let animatedSource = try #require(CGImageSourceCreateWithData(animated as CFData, nil))
    try #require(CGImageSourceGetCount(animatedSource) == 2)
    #expect(throws: (any Error).self) { try CopilotImageSupport.decodeThumbnail(animated as Data) }
  }

  @Test func imageCostTrimsWholePairsAndFallbackIsRecountedWithoutImage() async throws {
    let prepared = CopilotPreparedImage(candidate: context().imageCandidates.first, image: try Self.image(),
      evidence: .init(origin: "selected_image", text: "Inspected", sources: [], wasTruncated: false))
    let turns = (0..<4).map { index in
      CopilotStoredTurn(role: index.isMultiple(of: 2) ? .user : .assistant, text: "Turn",
                        createdAt: Date(timeIntervalSince1970: Double(index)))
    }
    let content = CopilotPromptContent(context: context(), evidence: [], history: turns)
    let reserves = [CopilotReserve(level: .tools(reads: 3), tokens: 1_000)]
    let trimmed = try await CopilotImageSupport.fitPrompt(content: content, preparedImage: prepared,
      window: 4_096, reserves: reserves, promptTokens: { content, image in
        100 + content.history.count * 700 + (image.image == nil ? 0 : 1_000)
      })
    #expect(trimmed.image.image != nil)
    #expect(trimmed.fit.content.history.map(\.id) == Array(turns.suffix(2)).map(\.id))
    #expect(trimmed.fit.trim.removedTurnCount == 2)
    let fallback = try await CopilotImageSupport.fitPrompt(content: content, preparedImage: prepared,
      window: 4_096, reserves: reserves, promptTokens: { content, image in
        if image.image == nil {
          #expect(image.evidence?.text.contains("Image not inspected") == true)
          return 100 + content.history.count * 700
        }
        return 4_000 + content.history.count * 700
      })
    #expect(fallback.image.image == nil)
    #expect(fallback.image.evidence?.text.contains("context budget") == true)
    #expect(fallback.fit.content.history.count == 4)
    #expect(fallback.fit.trim.isEmpty)
  }

  @Test func cancellationDuringImageTokenCountingStopsBeforeFallback() async throws {
    let prepared = CopilotPreparedImage(candidate: nil, image: try Self.image(), evidence: nil)
    let content = CopilotPromptContent(context: context(), evidence: [], history: [])
    let task = Task {
      try await CopilotImageSupport.fitPrompt(content: content, preparedImage: prepared,
        window: 4_096, reserves: [CopilotReserve(level: .noTools, tokens: 1_000)], promptTokens: { _, _ in
          withUnsafeCurrentTask { $0?.cancel() }
          return 4_000
        })
    }
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  @Test func oldHistoryDecodesAndSelectedIdentityRoundTripsWithoutBytes() throws {
    let id = UUID()
    let old = Data("{\"id\":\"\(id.uuidString)\",\"role\":\"user\",\"text\":\"Describe it\",\"createdAt\":0}".utf8)
    let legacy = try JSONDecoder().decode(CopilotStoredTurn.self, from: old)
    #expect(legacy.selectedImageID == nil)
    let selected = CopilotStoredTurn(role: .user, text: "Describe this", selectedImageID: context().imageCandidates.first?.id)
    let data = try JSONEncoder().encode(selected)
    let roundTrip = try JSONDecoder().decode(CopilotStoredTurn.self, from: data)
    #expect(roundTrip.selectedImageID == selected.selectedImageID)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["image"] == nil && object["imageData"] == nil && object["attachment"] == nil)
  }

  @Test func standaloneGenerationGuardRejectsChangedTokens() throws {
    var generation = CopilotTurnGeneration()
    let original = generation.advance()
    try generation.check(original)
    // Unit coverage of the guard; actor lifecycle coverage lives in CopilotAgentTurnIntegrationTests.
    for _ in 0..<3 {
      _ = generation.advance()
      #expect(throws: CancellationError.self) { try generation.check(original) }
      try generation.check(generation.value)
    }
  }

  @Test func generationCheckRespectsTaskCancellation() async {
    let task = Task {
      var generation = CopilotTurnGeneration()
      let original = generation.advance()
      withUnsafeCurrentTask { $0?.cancel() }
      try generation.check(original)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  @Test func candidatesIncludeHydratedQuotedImagesAndThreadEvidenceUpToFour() {
    let uri = "at://did:plc:a/app.bsky.feed.post/multi"
    let quotedURI = "at://did:plc:q/app.bsky.feed.post/quoted"
    let blockedURI = "at://did:plc:b/app.bsky.feed.post/blocked"
    let evidence = CopilotPostEvidence(
      selectedPost: .init(uri: uri, cid: "cid1", authorDID: "did:plc:a", text: "Outer", media: [
        .init(kind: .image, altText: "A1", thumbnailURL: URL(string: "https://example.test/a1"), imageURL: URL(string: "https://example.test/a1-full")),
        .init(kind: .image, altText: "A2", thumbnailURL: URL(string: "https://example.test/a2"), imageURL: URL(string: "https://example.test/a2-full"))
      ]),
      quotedPosts: [
        .init(uri: quotedURI, cid: "qcid", authorDID: "did:plc:q", text: "Quoted", media: [
          .init(kind: .image, altText: "Q1", thumbnailURL: URL(string: "https://example.test/q1"), imageURL: URL(string: "https://example.test/q1-full")),
          .init(kind: .image, altText: "Q2", thumbnailURL: URL(string: "https://example.test/q2"), imageURL: URL(string: "https://example.test/q2-full")),
          .init(kind: .image, altText: "Q3", thumbnailURL: URL(string: "https://example.test/q3"), imageURL: URL(string: "https://example.test/q3-full"))
        ], contentStatus: .available),
        .init(uri: blockedURI, cid: "bcid", authorDID: "did:plc:b", text: nil, media: [
          .init(kind: .image, altText: "Blocked", thumbnailURL: URL(string: "https://example.test/b1"), imageURL: URL(string: "https://example.test/b1-full"))
        ], contentStatus: .blocked)
      ],
      coverage: []
    )

    let postContext = CopilotContext.post(uri: uri, cid: "cid1", authorDID: "did:plc:a", text: "Outer", evidence: evidence)
    #expect(postContext.imageCandidates.count == 4)
    #expect(postContext.imageCandidates.map(\.label) == ["Image 1", "Image 2", "Quoted image 1", "Quoted image 2"])
    #expect(postContext.imageCandidates.map(\.isQuoted) == [false, false, true, true])

    let threadContext = CopilotContext.thread(anchorURI: uri, evidence: evidence)
    #expect(threadContext.imageCandidates == postContext.imageCandidates)

    let mismatchedThread = CopilotContext.thread(anchorURI: "at://did:plc:other/app.bsky.feed.post/999", evidence: evidence)
    #expect(mismatchedThread.imageCandidates.isEmpty)

    let unavailablePost = CopilotPostEvidence(
      selectedPost: .init(uri: uri, cid: "cid1", authorDID: "did:plc:a", text: nil, media: [
        .init(kind: .image, altText: "Hidden", thumbnailURL: URL(string: "https://example.test/h1"))
      ], contentStatus: .unreadable),
      quotedPosts: [],
      coverage: []
    )
    #expect(CopilotContext.post(uri: uri, cid: "cid1", authorDID: "did:plc:a", text: "", evidence: unavailablePost).imageCandidates.isEmpty)
    #expect(CopilotContext.thread(anchorURI: uri, evidence: unavailablePost).imageCandidates.isEmpty)
  }

  @Test func cloudGateAndRouteImageLimits() {
    #expect(CopilotImageSupport.maxImages(for: .privateCloudCompute) == 4)
    #expect(CopilotImageSupport.maxImages(for: .onDevice) == 1)
    #expect(CopilotImageSupport.cloudGateReason(supportedOS: false, modelAvailable: true, supportsVision: true) != nil)
    #expect(CopilotImageSupport.cloudGateReason(supportedOS: true, modelAvailable: false, supportsVision: true) != nil)
    #expect(CopilotImageSupport.cloudGateReason(supportedOS: true, modelAvailable: true, supportsVision: false) != nil)
    #expect(CopilotImageSupport.cloudGateReason(supportedOS: true, modelAvailable: true, supportsVision: true) == nil)
  }

  @Test func multiImagePrepareCapsPerRouteAndResizesLocalImagesInMemory() async throws {
    let uri = "at://did:plc:a/app.bsky.feed.post/quad"
    let media: [CopilotPostEvidence.Media] = (1...4).map { idx in
      .init(
        kind: .image,
        altText: "Alt \(idx)",
        thumbnailURL: URL(string: "https://example.test/thumb\(idx)"),
        imageURL: URL(string: "https://example.test/full\(idx)")
      )
    }
    let evidence = CopilotPostEvidence(
      selectedPost: .init(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Quad", media: media),
      quotedPosts: [],
      coverage: []
    )
    let ctx = CopilotContext.post(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Quad", evidence: evidence)
    let allIDs = ctx.imageCandidates.map(\.id)

    let cloudCalls = LoadCalls()
    let cloudPrepared = try await CopilotImageSupport.prepare(
      selectedImageIDs: allIDs,
      context: ctx,
      route: .privateCloudCompute,
      unavailableReason: nil,
      authorize: { true },
      load: { url in await cloudCalls.record(url); return try Self.image() }
    )
    #expect(cloudPrepared.items.count == 4)
    #expect(cloudPrepared.attachedRemoteIDs == allIDs)
    #expect(await cloudCalls.urls.count == 4)
    #expect(cloudPrepared.evidence?.text.contains("Private Cloud Compute") == true)

    let localCalls = LoadCalls()
    let onDevicePrepared = try await CopilotImageSupport.prepare(
      selectedImageIDs: allIDs,
      context: ctx,
      route: .onDevice,
      unavailableReason: nil,
      authorize: { true },
      load: { url in await localCalls.record(url); return try Self.image() }
    )
    #expect(onDevicePrepared.items.count == 1)
    #expect(onDevicePrepared.attachedRemoteIDs == [allIDs[0]])
    #expect(await localCalls.urls.count == 1)

    // Oversized local user-picked photo is resized in memory on .general context even when remote authorize is false.
    let hugeLocal = try Self.image(width: 2_048, height: 1_536)
    let localOnly = try await CopilotImageSupport.prepare(
      selectedImageIDs: [],
      localImages: [hugeLocal],
      context: .general,
      route: .privateCloudCompute,
      unavailableReason: nil,
      authorize: { false }
    )
    #expect(localOnly.items.count == 1)
    #expect(localOnly.items[0].isLocal)
    #expect(!localOnly.hasRemoteImages)
    #expect(localOnly.items[0].image.width <= CopilotImageSupport.maximumImageDimension)
    #expect(localOnly.items[0].image.height <= CopilotImageSupport.maximumImageDimension)
  }

  @Test func multiImageFitPromptDropsTrailingImagesBeforeMetadataFallback() async throws {
    let ctx = context()
    let img = try Self.image()
    let items = (1...3).map { idx in
      CopilotPreparedImageItem(
        id: "img-\(idx)",
        label: "Image \(idx)",
        candidate: nil,
        image: img,
        isLocal: true,
        representation: "a resized user-attached photo"
      )
    }
    let prepared = CopilotPreparedImages(
      items: items,
      evidence: CopilotImageSupport.inspectedEvidence(items: items, route: .privateCloudCompute, context: ctx),
      requestedRemoteIDs: [],
      requestedLocalCount: 3,
      skippedReasons: []
    )
    let content = CopilotPromptContent(context: ctx, evidence: [], history: [])
    let reserves = [CopilotReserve(level: .tools(reads: 2), tokens: 1_000)]

    // 3 images = 4_500 (overflows 4_096), 2 images = 2_500 (fits 4_096 - 1_000 = 3_096).
    let droppedOne = try await CopilotImageSupport.fitPrompt(
      content: content,
      preparedImages: prepared,
      route: .privateCloudCompute,
      context: ctx,
      window: 4_096,
      reserves: reserves,
      promptTokens: { _, images in
        switch images.items.count {
        case 3: return 4_500
        case 2: return 2_500
        default: return 500
        }
      }
    )
    #expect(droppedOne.images.items.count == 2)
    #expect(droppedOne.images.items.map(\.id) == ["img-1", "img-2"])
    #expect(droppedOne.images.evidence?.wasTruncated == true)

    // Even 1 image overflows -> falls back cleanly to metadata-only.
    let metadataFallback = try await CopilotImageSupport.fitPrompt(
      content: content,
      preparedImages: prepared,
      route: .privateCloudCompute,
      context: ctx,
      window: 4_096,
      reserves: reserves,
      promptTokens: { _, images in
        images.items.isEmpty ? 500 : 4_500
      }
    )
    #expect(metadataFallback.images.items.isEmpty)
    #expect(metadataFallback.images.evidence?.text.contains("Image not inspected") == true)
  }

  @Test func storedTurnMultiImageAndFallbackReasonRoundTripBackwardCompatibly() throws {
    let id = UUID()
    let legacyJSON = Data("{\"id\":\"\(id.uuidString)\",\"role\":\"user\",\"text\":\"Old\",\"createdAt\":0,\"selectedImageID\":\"legacy-1\"}".utf8)
    let decodedLegacy = try JSONDecoder().decode(CopilotStoredTurn.self, from: legacyJSON)
    #expect(decodedLegacy.selectedImageID == "legacy-1")
    #expect(decodedLegacy.selectedImageIDs == nil)
    #expect(decodedLegacy.localImageCount == nil)
    #expect(decodedLegacy.attachedImageIDs == ["legacy-1"])
    #expect(decodedLegacy.totalAttachedImageCount == 1)
    #expect(decodedLegacy.effectiveRouteFallbackReason == nil)

    let multi = CopilotStoredTurn(
      role: .user,
      text: "Compare these",
      route: .onDevice,
      routeFallbackReason: .pccSafetyFilter,
      selectedImageIDs: ["img-1", "img-2"],
      localImageCount: 1
    )
    let encoded = try JSONEncoder().encode(multi)
    let decoded = try JSONDecoder().decode(CopilotStoredTurn.self, from: encoded)
    #expect(decoded.selectedImageID == "img-1")
    #expect(decoded.attachedImageIDs == ["img-1", "img-2"])
    #expect(decoded.localImageCount == 1)
    #expect(decoded.totalAttachedImageCount == 3)
    #expect(decoded.effectiveRouteFallbackReason == .pccSafetyFilter)

    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(object["image"] == nil && object["imageData"] == nil && object["attachment"] == nil)

    // Assistant turn with completed fallback step derives effectiveRouteFallbackReason automatically.
    let stepTurn = CopilotStoredTurn(
      role: .assistant,
      text: "Local answer",
      route: .onDevice,
      researchSteps: [.pccSafetyFallbackCompleted(id: UUID())]
    )
    #expect(stepTurn.effectiveRouteFallbackReason == .pccSafetyFilter)
  }

  private func context() -> CopilotContext {
    let uri = "at://did:plc:a/app.bsky.feed.post/1"
    let evidence = CopilotPostEvidence(
      selectedPost: .init(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Selected", media: [
        .init(kind: .image, altText: "First supplied description", thumbnailURL: URL(string: "https://example.test/first")),
        .init(kind: .video, altText: "Video description"),
        .init(kind: .image, altText: "Third supplied description", thumbnailURL: URL(string: "https://example.test/third"))
      ]),
      quotedPosts: [.init(uri: "at://did:plc:q/app.bsky.feed.post/2", media: [.init(kind: .image, altText: "Quoted")])],
      coverage: ["Supplied metadata only"]
    )
    return .post(uri: uri, cid: "cid", authorDID: "did:plc:a", text: "Selected", evidence: evidence)
  }

  private static func image(width: Int = 2, height: Int = 2, gray: CGFloat = 0.5) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
    return try #require(context.makeImage())
  }

  private actor LoadCalls {
    private(set) var urls: [URL] = []
    func record(_ url: URL) { urls.append(url) }
  }
  private enum TestError: Error { case loadFailed }
}
