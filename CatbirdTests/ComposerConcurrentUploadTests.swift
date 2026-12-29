import CoreGraphics
import Foundation
import ImageIO
import Petrel
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#else
import AppKit
#endif
@testable import Catbird

@Suite("Composer concurrent uploads")
@MainActor
struct ComposerConcurrentUploadTests {

  // MARK: - Fixtures

  private enum TestUploadError: Error, Equatable {
    case injectedFailure
  }

  private actor ConcurrencyTracker {
    private(set) var inFlight = 0
    private(set) var peakInFlight = 0
    private(set) var started = 0
    private(set) var cancelled = 0

    func enter() -> Int {
      started += 1
      inFlight += 1
      if inFlight > peakInFlight {
        peakInFlight = inFlight
      }
      return started
    }

    func leave() {
      inFlight -= 1
    }

    func recordCancellation() {
      cancelled += 1
    }
  }

  private actor OverlapBarrier {
    private var arrived = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var overlapped = false

    func arriveAndWaitForPeer() async {
      arrived += 1
      if arrived >= 2 {
        overlapped = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
          waiter.resume()
        }
        return
      }
      await withCheckedContinuation { continuation in
        waiters.append(continuation)
      }
    }
  }

  private actor ThreadSubmitCapture {
    private(set) var posts: [String] = []
    private(set) var facets: [[AppBskyRichtextFacet]] = []
    private(set) var embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?] = []

    func record(
      posts: [String],
      facets: [[AppBskyRichtextFacet]],
      embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?]
    ) {
      self.posts = posts
      self.facets = facets
      self.embeds = embeds
    }
  }

  private func ageClearedAppState() async -> AppState {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:9")!)
    let checker = AgeAccessControlledChecker()
    let appState = AppState(userDID: "did:plc:testuser", client: client, regulatoryChecker: checker)
    let joined = await ageAccessJoinedRefresh(appState.ageAccess)
    await checker.waitForCalls(1)
    await checker.resolve(1, with: .none)
    await joined.value
    return appState
  }

  private func makeJPEG(width: Int = 16, height: Int = 16) throws -> Data {
    let context = try #require(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    context.setFillColor(CGColor(red: 0.25, green: 0.55, blue: 0.75, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private func makeLoadedPhoto(width: Int, altText: String) throws -> PostComposerViewModel.MediaItem {
    let data = try makeJPEG(width: width, height: 16)
    var item = PostComposerViewModel.MediaItem()
    item.rawData = data
    #if os(iOS)
    item.image = Image(uiImage: try #require(UIImage(data: data)))
    #else
    item.image = Image(nsImage: try #require(NSImage(data: data)))
    #endif
    item.aspectRatio = CGSize(width: width, height: 16)
    item.altText = altText
    item.isLoading = false
    return item
  }

  private func makeBlob(seed: Data, mimeType: String) -> Blob {
    Blob(
      type: "blob",
      ref: ATProtoLink(cid: CID.fromDAGCBOR(seed)),
      mimeType: mimeType,
      size: seed.count
    )
  }

  private func makeProfile(handle: String, did: String) throws -> AppBskyActorDefs.ProfileViewBasic {
    AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: did),
      handle: try Handle(handleString: handle),
      displayName: handle,
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
  }

  // MARK: - 1. Public Images & Gallery Concurrency

  @Test("createImagesEmbed bounds concurrency to 4 for a 10-photo gallery and preserves exact order")
  func publicGalleryBoundedConcurrencyAndOrder() async throws {
    let appState = await ageClearedAppState()
    let model = PostComposerViewModel(appState: appState)
    model.mediaItems = try (0..<10).map { index in
      try makeLoadedPhoto(width: 16 + index * 4, altText: "photo-\(index)")
    }

    let tracker = ConcurrencyTracker()
    model.imageBlobUploadForTesting = { data, mimeType in
      let sequence = await tracker.enter()
      // Earlier items take longer so uploads complete out of order.
      let delayMs = UInt64(max(10, (11 - sequence) * 12))
      do {
        try await Task.sleep(nanoseconds: delayMs * 1_000_000)
      } catch {
        await tracker.leave()
        throw error
      }
      await tracker.leave()
      return Blob(
        type: "blob",
        ref: ATProtoLink(cid: CID.fromDAGCBOR(data)),
        mimeType: mimeType,
        size: data.count
      )
    }

    let embed = try await model.createImagesEmbed()
    guard case .appBskyEmbedGallery(let gallery) = embed else {
      Issue.record("10 photos must promote to app.bsky.embed.gallery")
      return
    }

    #expect(gallery.items.count == 10)
    let peak = await tracker.peakInFlight
    #expect(peak >= 2, "Uploads should overlap concurrently")
    #expect(peak <= PostComposerViewModel.maxConcurrentImageUploads, "Concurrency must be bounded to 4")

    for (index, itemUnion) in gallery.items.enumerated() {
      guard case .appBskyEmbedGalleryImage(let image) = itemUnion else {
        Issue.record("Expected gallery image at index \(index)")
        return
      }
      #expect(image.alt == "photo-\(index)")
      #expect(image.aspectRatio.width == 16 + index * 4)
    }
  }

  @Test("createImagesEmbed cancels sibling uploads immediately on first error")
  func publicImagesCancelsSiblingsOnError() async throws {
    let appState = await ageClearedAppState()
    let model = PostComposerViewModel(appState: appState)
    model.mediaItems = try (0..<6).map { index in
      try makeLoadedPhoto(width: 16 + index * 4, altText: "photo-\(index)")
    }

    let tracker = ConcurrencyTracker()
    model.imageBlobUploadForTesting = { data, mimeType in
      let sequence = await tracker.enter()
      if sequence == 2 {
        try await Task.sleep(nanoseconds: 25_000_000)
        await tracker.leave()
        throw TestUploadError.injectedFailure
      }
      do {
        try await Task.sleep(nanoseconds: 5_000_000_000)
      } catch is CancellationError {
        await tracker.recordCancellation()
        await tracker.leave()
        throw CancellationError()
      }
      await tracker.leave()
      return Blob(
        type: "blob",
        ref: ATProtoLink(cid: CID.fromDAGCBOR(data)),
        mimeType: mimeType,
        size: data.count
      )
    }

    await #expect(throws: TestUploadError.injectedFailure) {
      _ = try await model.createImagesEmbed()
    }
    #expect(await tracker.cancelled >= 1, "In-flight sibling uploads must be cancelled on error")
  }

  // MARK: - 2. Encrypted Circle Images Concurrency

  @Test("createEncryptedCircleImages runs concurrently for 4 photos, preserves order, and cancels siblings on error")
  func encryptedCircleImagesConcurrentOrderedAndCancelsOnError() async throws {
    let appState = await ageClearedAppState()
    let model = PostComposerViewModel(appState: appState)
    model.circleService = CircleService(transport: DestinationRecordingCircleTransport())
    model.mediaItems = try (0..<4).map { index in
      try makeLoadedPhoto(width: 20 + index * 8, altText: "enc-\(index)")
    }

    let tracker = ConcurrencyTracker()
    model.encryptedBlobUploadForTesting = { ciphertext, mimeType in
      let sequence = await tracker.enter()
      // Complete in reverse order to verify index-based reassembly.
      let delayMs = UInt64((5 - sequence) * 20)
      do {
        try await Task.sleep(nanoseconds: delayMs * 1_000_000)
      } catch {
        await tracker.leave()
        throw error
      }
      await tracker.leave()
      return Blob(
        type: "blob",
        ref: ATProtoLink(cid: CID.fromDAGCBOR(ciphertext)),
        mimeType: mimeType,
        size: ciphertext.count
      )
    }

    let encryptedMedia = try await model.createEncryptedCircleImages()
    #expect(encryptedMedia.count == 4)
    let peak = await tracker.peakInFlight
    #expect(peak >= 2, "Encrypted uploads should run concurrently")
    #expect(peak <= PostComposerViewModel.maxConcurrentImageUploads)
    for (index, item) in encryptedMedia.enumerated() {
      #expect(item.alt == "enc-\(index)")
      #expect(item.width == 20 + index * 8)
      #expect(item.blob.mimeType == CircleMediaSealer.ciphertextMimeType)
    }

    // Verify sibling cancellation on first failure.
    let cancelTracker = ConcurrencyTracker()
    model.encryptedBlobUploadForTesting = { ciphertext, mimeType in
      let sequence = await cancelTracker.enter()
      if sequence == 1 {
        try await Task.sleep(nanoseconds: 30_000_000)
        await cancelTracker.leave()
        throw TestUploadError.injectedFailure
      }
      do {
        try await Task.sleep(nanoseconds: 5_000_000_000)
      } catch is CancellationError {
        await cancelTracker.recordCancellation()
        await cancelTracker.leave()
        throw CancellationError()
      }
      await cancelTracker.leave()
      return Blob(
        type: "blob",
        ref: ATProtoLink(cid: CID.fromDAGCBOR(ciphertext)),
        mimeType: mimeType,
        size: ciphertext.count
      )
    }

    await #expect(throws: TestUploadError.injectedFailure) {
      _ = try await model.createEncryptedCircleImages()
    }
    #expect(await cancelTracker.cancelled >= 1, "Sibling encrypted uploads must cancel on first error")
  }

  // MARK: - 3. Concurrent Video + Caption Upload

  @Test("createVideoEmbed overlaps caption and video uploads and uses explicit returned blob")
  func videoEmbedOverlapsCaptionAndVideoUpload() async throws {
    let appState = await ageClearedAppState()
    let model = PostComposerViewModel(appState: appState)
    let client = try #require(appState.atProtoClient)
    let manager = MediaUploadManager(client: client)
    model.mediaUploadManager = manager

    let tempVideoURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("concurrent-video-\(UUID().uuidString).mp4")
    try Data("fake-mp4".utf8).write(to: tempVideoURL)
    defer { try? FileManager.default.removeItem(at: tempVideoURL) }

    var videoItem = PostComposerViewModel.MediaItem(url: tempVideoURL)
    videoItem.altText = "Captioned clip"
    videoItem.aspectRatio = CGSize(width: 1280, height: 720)
    videoItem.caption = VideoCaption(
      lang: LanguageCodeContainer(languageCode: "en"),
      filename: "clip.vtt",
      content: "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHello"
    )
    videoItem.isLoading = false
    model.videoItem = videoItem

    let expectedVideoBlob = makeBlob(seed: Data("video-blob-cid".utf8), mimeType: "video/mp4")
    let expectedCaptionBlob = makeBlob(seed: Data("caption-blob-cid".utf8), mimeType: "text/vtt")
    let barrier = OverlapBarrier()

    manager.captionUploadForTesting = { caption in
      await barrier.arriveAndWaitForPeer()
      return AppBskyEmbedVideo.Caption(lang: caption.lang, file: expectedCaptionBlob)
    }
    manager.videoUploadForTesting = { _, _, _ in
      await barrier.arriveAndWaitForPeer()
      return expectedVideoBlob
    }

    let embed = try await model.createVideoEmbed()
    #expect(await barrier.overlapped, "Caption and video uploads must overlap concurrently")

    guard case .appBskyEmbedVideo(let videoEmbed) = embed else {
      Issue.record("Expected video embed")
      return
    }
    #expect(videoEmbed.video.ref?.cid.string == expectedVideoBlob.ref?.cid.string)
    #expect(videoEmbed.captions?.count == 1)
    #expect(videoEmbed.captions?.first?.file.ref?.cid.string == expectedCaptionBlob.ref?.cid.string)
  }

  @Test("createVideoEmbed cancels sibling upload when caption fails, video fails, or ownership changes")
  func videoEmbedCancelsSiblingOnFailureAndOwnershipChange() async throws {
    let appState = await ageClearedAppState()
    let client = try #require(appState.atProtoClient)

    let tempVideoURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("cancel-video-\(UUID().uuidString).mp4")
    try Data("fake-mp4".utf8).write(to: tempVideoURL)
    defer { try? FileManager.default.removeItem(at: tempVideoURL) }

    func makeModelWithVideo() -> (PostComposerViewModel, MediaUploadManager) {
      let model = PostComposerViewModel(appState: appState)
      let manager = MediaUploadManager(client: client)
      model.mediaUploadManager = manager
      var videoItem = PostComposerViewModel.MediaItem(url: tempVideoURL)
      videoItem.caption = VideoCaption(
        lang: LanguageCodeContainer(languageCode: "en"),
        filename: "clip.vtt",
        content: "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHello"
      )
      videoItem.isLoading = false
      model.videoItem = videoItem
      return (model, manager)
    }

    // Case A: caption fails -> video upload is cancelled.
    do {
      let (model, manager) = makeModelWithVideo()
      let videoTracker = ConcurrencyTracker()
      manager.captionUploadForTesting = { _ in
        try await Task.sleep(nanoseconds: 25_000_000)
        throw TestUploadError.injectedFailure
      }
      manager.videoUploadForTesting = { _, _, _ in
        _ = await videoTracker.enter()
        do {
          try await Task.sleep(nanoseconds: 5_000_000_000)
        } catch is CancellationError {
          await videoTracker.recordCancellation()
          throw CancellationError()
        }
        return Blob(type: "blob", ref: ATProtoLink(cid: CID.fromDAGCBOR(Data("v".utf8))), mimeType: "video/mp4", size: 1)
      }

      await #expect(throws: TestUploadError.injectedFailure) {
        _ = try await model.createVideoEmbed()
      }
      #expect(await videoTracker.cancelled == 1, "Video upload must cancel when caption upload fails")
    }

    // Case B: video fails -> caption upload is cancelled.
    do {
      let (model, manager) = makeModelWithVideo()
      let captionTracker = ConcurrencyTracker()
      manager.videoUploadForTesting = { _, _, _ in
        try await Task.sleep(nanoseconds: 25_000_000)
        throw TestUploadError.injectedFailure
      }
      manager.captionUploadForTesting = { caption in
        _ = await captionTracker.enter()
        do {
          try await Task.sleep(nanoseconds: 5_000_000_000)
        } catch is CancellationError {
          await captionTracker.recordCancellation()
          throw CancellationError()
        }
        return AppBskyEmbedVideo.Caption(
          lang: caption.lang,
          file: Blob(type: "blob", ref: ATProtoLink(cid: CID.fromDAGCBOR(Data("c".utf8))), mimeType: "text/vtt", size: 1)
        )
      }

      await #expect(throws: TestUploadError.injectedFailure) {
        _ = try await model.createVideoEmbed()
      }
      #expect(await captionTracker.cancelled == 1, "Caption upload must cancel when video upload fails")
    }

    // Case C: ownership changes (video removed) -> sibling upload is cancelled.
    do {
      let (model, manager) = makeModelWithVideo()
      let videoTracker = ConcurrencyTracker()
      let captionBlob = makeBlob(seed: Data("caption-owner".utf8), mimeType: "text/vtt")
      manager.captionUploadForTesting = { [weak model] caption in
        try await Task.sleep(nanoseconds: 25_000_000)
        await MainActor.run {
          model?.videoItem = nil
        }
        return AppBskyEmbedVideo.Caption(lang: caption.lang, file: captionBlob)
      }
      manager.videoUploadForTesting = { _, _, _ in
        _ = await videoTracker.enter()
        do {
          try await Task.sleep(nanoseconds: 5_000_000_000)
        } catch is CancellationError {
          await videoTracker.recordCancellation()
          throw CancellationError()
        }
        return Blob(type: "blob", ref: ATProtoLink(cid: CID.fromDAGCBOR(Data("v".utf8))), mimeType: "video/mp4", size: 1)
      }

      await #expect(throws: CancellationError.self) {
        _ = try await model.createVideoEmbed()
      }
      #expect(await videoTracker.cancelled == 1, "Sibling upload must cancel when ownership changes")
    }
  }

  // MARK: - 4. Thread Bounded Concurrency & Serialized Videos

  @Test("createThread overlaps facets and non-video embeds, preserves entry order, and serializes video entries")
  func threadConcurrentPreparationAndSerializedVideos() async throws {
    let appState = await ageClearedAppState()
    let model = PostComposerViewModel(appState: appState)
    let client = try #require(appState.atProtoClient)
    let manager = MediaUploadManager(client: client)
    model.mediaUploadManager = manager

    let videoURL1 = FileManager.default.temporaryDirectory
      .appendingPathComponent("thread-video-1-\(UUID().uuidString).mp4")
    let videoURL2 = FileManager.default.temporaryDirectory
      .appendingPathComponent("thread-video-2-\(UUID().uuidString).mp4")
    try Data("mp4-1".utf8).write(to: videoURL1)
    try Data("mp4-2".utf8).write(to: videoURL2)
    defer {
      try? FileManager.default.removeItem(at: videoURL1)
      try? FileManager.default.removeItem(at: videoURL2)
    }

    var entry0 = ThreadEntry(text: "Post 0 @alice.test")
    entry0.mediaItems = [try makeLoadedPhoto(width: 24, altText: "thread-photo-0")]

    let cardURL = "https://example.com/article"
    let cardImageURL = "https://example.com/thumb.jpg"
    let urlCard = URLCardResponse(
      error: "", likelyType: "html", url: cardURL,
      title: "Example Article", description: "Card description", image: cardImageURL
    )
    var entry1 = ThreadEntry(text: "Post 1 @bob.test \(cardURL)")
    entry1.urlCards = [cardURL: urlCard]
    entry1.selectedEmbedURL = cardURL

    var entry2 = ThreadEntry(text: "Post 2 @carol.test")
    var video1 = PostComposerViewModel.MediaItem(url: videoURL1)
    video1.altText = "video-1"
    video1.isLoading = false
    entry2.videoItem = video1

    var entry3 = ThreadEntry(text: "Post 3 @dave.test")
    entry3.mediaItems = [try makeLoadedPhoto(width: 32, altText: "thread-photo-3")]

    var entry4 = ThreadEntry(text: "Post 4 @erin.test")
    var video2 = PostComposerViewModel.MediaItem(url: videoURL2)
    video2.altText = "video-2"
    video2.isLoading = false
    entry4.videoItem = video2

    model.isThreadMode = true
    model.threadEntries = [entry0, entry1, entry2, entry3, entry4]
    model.currentThreadIndex = 0
    model.loadEntryState()

    let thumbJPEG = try makeJPEG(width: 20, height: 20)
    let nonVideoTracker = ConcurrencyTracker()
    let videoTracker = ConcurrencyTracker()
    let capture = ThreadSubmitCapture()

    let profilesByHandle: [String: AppBskyActorDefs.ProfileViewBasic] = [
      "alice.test": try makeProfile(handle: "alice.test", did: "did:plc:alice000000000000000001"),
      "bob.test": try makeProfile(handle: "bob.test", did: "did:plc:bob00000000000000000002"),
      "carol.test": try makeProfile(handle: "carol.test", did: "did:plc:carol000000000000000003"),
      "dave.test": try makeProfile(handle: "dave.test", did: "did:plc:dave0000000000000000004"),
      "erin.test": try makeProfile(handle: "erin.test", did: "did:plc:erin0000000000000000005"),
    ]

    model.mentionSearchForTesting = { handle in
      _ = await nonVideoTracker.enter()
      do {
        try await Task.sleep(nanoseconds: 35_000_000)
      } catch {
        await nonVideoTracker.leave()
        throw error
      }
      await nonVideoTracker.leave()
      return profilesByHandle[handle]
    }

    model.thumbnailDownloadForTesting = { url in
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"]
      )!
      return (thumbJPEG, response)
    }

    model.imageBlobUploadForTesting = { data, mimeType in
      let sequence = await nonVideoTracker.enter()
      let delayMs = UInt64(max(15, (5 - sequence) * 15))
      do {
        try await Task.sleep(nanoseconds: delayMs * 1_000_000)
      } catch {
        await nonVideoTracker.leave()
        throw error
      }
      await nonVideoTracker.leave()
      return Blob(
        type: "blob",
        ref: ATProtoLink(cid: CID.fromDAGCBOR(data)),
        mimeType: mimeType,
        size: data.count
      )
    }

    manager.videoUploadForTesting = { url, alt, _ in
      _ = await videoTracker.enter()
      do {
        try await Task.sleep(nanoseconds: 30_000_000)
      } catch {
        await videoTracker.leave()
        throw error
      }
      await videoTracker.leave()
      return Blob(
        type: "blob",
        ref: ATProtoLink(cid: CID.fromDAGCBOR(Data((alt ?? url.lastPathComponent).utf8))),
        mimeType: "video/mp4",
        size: 128
      )
    }

    model.threadSubmitForTesting = { posts, facets, embeds in
      await capture.record(posts: posts, facets: facets, embeds: embeds)
    }

    let completed = try await model.createThread()
    #expect(completed)

    // Non-video work (mentions + image/link-card uploads) overlapped concurrently.
    #expect(await nonVideoTracker.peakInFlight >= 2, "Thread facets and non-video embeds should overlap")

    // Video entries ran strictly serially so MediaUploadManager never cancelled a concurrent video.
    #expect(await videoTracker.started == 2)
    #expect(await videoTracker.peakInFlight == 1, "Thread video entries must be serialized on MediaUploadManager")
    #expect(await videoTracker.cancelled == 0)

    // Exact entry ordering preserved across posts, facets, and embeds.
    let submittedPosts = await capture.posts
    let submittedFacets = await capture.facets
    let submittedEmbeds = await capture.embeds

    #expect(submittedPosts == [
      "Post 0 @alice.test",
      "Post 1 @bob.test \(cardURL)",
      "Post 2 @carol.test",
      "Post 3 @dave.test",
      "Post 4 @erin.test",
    ])
    #expect(submittedFacets.count == 5)
    #expect(submittedEmbeds.count == 5)

    // Check resolvedProfiles and thumbnailCache were merged safely on @MainActor.
    for handle in profilesByHandle.keys {
      #expect(model.resolvedProfiles[handle] != nil, "Resolved profile for \(handle) must be cached")
    }
    let cardCacheKey = ThumbnailCacheKey(
      accountDID: model.activePostingAccount.did,
      resolvedURL: cardURL
    )
    #expect(model.thumbnailCache[cardCacheKey] != nil, "Link card thumbnail must be cached on @MainActor")

    // Verify embed order matches each entry.
    if case .appBskyEmbedImages(let images0) = submittedEmbeds[0] {
      #expect(images0.images.first?.alt == "thread-photo-0")
    } else {
      Issue.record("Entry 0 must be images embed")
    }

    if case .appBskyEmbedExternal(let external1) = submittedEmbeds[1] {
      #expect(external1.external.title == "Example Article")
      #expect(external1.external.thumb != nil)
    } else {
      Issue.record("Entry 1 must be external link card embed")
    }

    if case .appBskyEmbedVideo(let videoEmbed2) = submittedEmbeds[2] {
      #expect(videoEmbed2.alt == "video-1")
    } else {
      Issue.record("Entry 2 must be video-1 embed")
    }

    if case .appBskyEmbedImages(let images3) = submittedEmbeds[3] {
      #expect(images3.images.first?.alt == "thread-photo-3")
    } else {
      Issue.record("Entry 3 must be images embed")
    }

    if case .appBskyEmbedVideo(let videoEmbed4) = submittedEmbeds[4] {
      #expect(videoEmbed4.alt == "video-2")
    } else {
      Issue.record("Entry 4 must be video-2 embed")
    }
  }
}
