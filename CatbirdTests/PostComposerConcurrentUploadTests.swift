import CoreGraphics
import Foundation
import ImageIO
import Petrel
import SwiftUI
import Testing
@testable import Catbird

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@Suite("PostComposer concurrent uploads")
@MainActor
struct PostComposerConcurrentUploadTests {
  private enum TestUploadError: Error, Equatable {
    case injectedFailure(String)
  }

  /// Tracks active and peak concurrency plus cancellation counts across child tasks.
  private actor ConcurrencyRecorder {
    private(set) var current = 0
    private(set) var maxConcurrent = 0
    private(set) var totalStarted = 0
    private(set) var cancelledCount = 0

    func begin() -> Int {
      current += 1
      totalStarted += 1
      if current > maxConcurrent {
        maxConcurrent = current
      }
      return totalStarted
    }

    func end() {
      current = max(0, current - 1)
    }

    func recordCancellation() {
      cancelledCount += 1
    }
  }

  /// One-shot async signal to synchronize deterministic sibling-in-flight checks without timing races.
  private actor AsyncSignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
      guard !signaled else { return }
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
        waiters.append(continuation)
      }
    }
  }

  /// Releases waiting callers only once `target` callers have arrived concurrently,
  /// proving genuine overlap rather than serial execution.
  private actor OverlapGate {
    private let target: Int
    private var arrived = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(target: Int) {
      self.target = target
    }

    func arrive() async {
      arrived += 1
      if arrived >= target {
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

  @MainActor
  private final class CapturedThreadSubmission {
    var posts: [String] = []
    var facets: [[AppBskyRichtextFacet]] = []
    var embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?] = []
  }

  private func makeViewModel(circleService: CircleService? = nil) async -> PostComposerViewModel {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:9")!)
    let appState = await writableTestAppState(userDID: "did:plc:concurrentuploadtest", client: client)
    let model = PostComposerViewModel(appState: appState, circleService: circleService)
    model.mediaUploadManager = MediaUploadManager(client: client)
    return model
  }

  private func makeJPEG(width: Int = 16, height: Int = 16, seed: Int = 0) throws -> Data {
    let context = try #require(CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    let r = CGFloat((seed * 37) % 255) / 255.0
    let g = CGFloat((seed * 73) % 255) / 255.0
    let b = CGFloat((seed * 109) % 255) / 255.0
    context.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private func makeImageItem(altText: String, seed: Int) throws -> PostComposerViewModel.MediaItem {
    let data = try makeJPEG(width: 16 + seed, height: 16 + seed, seed: seed)
    var item = PostComposerViewModel.MediaItem()
    item.rawData = data
    #if os(iOS)
    item.image = Image(uiImage: try #require(UIImage(data: data)))
    #elseif os(macOS)
    item.image = Image(nsImage: try #require(NSImage(data: data)))
    #endif
    item.altText = altText
    item.aspectRatio = CGSize(width: 16 + seed, height: 16 + seed)
    item.isLoading = false
    return item
  }

  private func makeVideoItem(altText: String, withCaption: Bool) -> PostComposerViewModel.MediaItem {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-video-\(UUID().uuidString).mp4")
    var item = PostComposerViewModel.MediaItem(url: url)
    item.altText = altText
    item.aspectRatio = CGSize(width: 1280, height: 720)
    item.isLoading = false
    if withCaption {
      item.caption = VideoCaption(
        lang: LanguageCodeContainer(languageCode: "en"),
        filename: "captions.vtt",
        content: "WEBVTT\n\n00:00.000 --> 00:01.000\nHello world\n"
      )
    }
    return item
  }

  private static func fakeBlob(seed: String, mimeType: String = "image/jpeg", size: Int = 128) -> Blob {
    Blob(
      type: "blob",
      ref: ATProtoLink(cid: CID.fromDAGCBOR(Data(seed.utf8))),
      mimeType: mimeType,
      size: size
    )
  }

  // MARK: - 1. Public multi-photo gallery uploads

  @Test("createImagesEmbed runs up to 4 concurrent uploads for a 10-photo gallery and preserves exact order")
  func createImagesEmbedBoundedConcurrencyAndOrder() async throws {
    let model = await makeViewModel()
    let items = try (0..<10).map { index in
      try makeImageItem(altText: "photo-\(index)", seed: index)
    }
    let recorder = ConcurrencyRecorder()

    model.imageBlobUploadForTesting = { data, mimeType in
      let seq = await recorder.begin()
      do {
        // Stagger completion so earlier photos finish after later ones, proving index-based ordering.
        let delayMs = max(10, (11 - seq) * 12)
        try await Task.sleep(for: .milliseconds(delayMs))
        await recorder.end()
        return Self.fakeBlob(seed: "img-\(data.count)-\(seq)", mimeType: mimeType, size: data.count)
      } catch {
        await recorder.end()
        throw error
      }
    }

    let embed = try await model.createImagesEmbed(items: items)

    let maxConcurrent = await recorder.maxConcurrent
    #expect(maxConcurrent >= 2)
    #expect(maxConcurrent <= PostComposerViewModel.maxConcurrentImageUploads)
    #expect(await recorder.totalStarted == 10)

    guard case .appBskyEmbedGallery(let gallery) = embed else {
      Issue.record("Expected 10-photo upload to promote to app.bsky.embed.gallery")
      return
    }
    let alts = gallery.items.compactMap { item -> String? in
      if case .appBskyEmbedGalleryImage(let image) = item {
        return image.alt
      }
      return nil
    }
    #expect(alts == (0..<10).map { "photo-\($0)" })
  }

  @Test("createImagesEmbed cancels sibling uploads immediately when one fails")
  func createImagesEmbedCancelsSiblingsOnError() async throws {
    let model = await makeViewModel()
    let items = try (0..<6).map { index in
      try makeImageItem(altText: "cancel-\(index)", seed: index + 10)
    }
    let recorder = ConcurrencyRecorder()
    let siblingStarted = AsyncSignal()

    model.imageBlobUploadForTesting = { _, _ in
      let seq = await recorder.begin()
      do {
        if seq == 1 {
          await siblingStarted.wait()
          throw TestUploadError.injectedFailure("image-failed")
        }
        await siblingStarted.signal()
        try await Task.sleep(for: .seconds(10))
        await recorder.end()
        return Self.fakeBlob(seed: "unexpected-\(seq)")
      } catch {
        if Task.isCancelled || error is CancellationError {
          await recorder.recordCancellation()
        }
        await recorder.end()
        throw error
      }
    }

    await #expect(throws: TestUploadError.injectedFailure("image-failed")) {
      _ = try await model.createImagesEmbed(items: items)
    }
    #expect(await recorder.cancelledCount >= 1)
  }

  // MARK: - 2. Encrypted Circle images

  @Test("createEncryptedCircleImages runs concurrently for 4 photos and preserves attachment order")
  func createEncryptedCircleImagesConcurrencyAndOrder() async throws {
    let service = CircleService(transport: MockCircleTransport())
    let model = await makeViewModel(circleService: service)
    let items = try (0..<4).map { index in
      try makeImageItem(altText: "enc-\(index)", seed: index + 20)
    }
    let recorder = ConcurrencyRecorder()

    model.encryptedBlobUploadForTesting = { data, mimeType in
      let seq = await recorder.begin()
      do {
        // Reverse completion order to verify deterministic attachment reassembly.
        let delayMs = max(10, (5 - seq) * 20)
        try await Task.sleep(for: .milliseconds(delayMs))
        await recorder.end()
        return Self.fakeBlob(seed: "enc-\(seq)-\(data.count)", mimeType: mimeType, size: data.count)
      } catch {
        await recorder.end()
        throw error
      }
    }

    let encryptedMedia = try await model.createEncryptedCircleImages(items: items)

    let maxConcurrent = await recorder.maxConcurrent
    #expect(maxConcurrent >= 2)
    #expect(maxConcurrent <= CirclePostSealer.maxAttachments)
    #expect(encryptedMedia.map(\.alt) == ["enc-0", "enc-1", "enc-2", "enc-3"])
  }

  @Test("createEncryptedCircleImages cancels sibling tasks immediately on first upload error")
  func createEncryptedCircleImagesCancelsSiblingsOnError() async throws {
    let service = CircleService(transport: MockCircleTransport())
    let model = await makeViewModel(circleService: service)
    let items = try (0..<4).map { index in
      try makeImageItem(altText: "fail-\(index)", seed: index + 40)
    }
    let recorder = ConcurrencyRecorder()
    let siblingStarted = AsyncSignal()

    model.encryptedBlobUploadForTesting = { _, _ in
      let seq = await recorder.begin()
      do {
        if seq == 1 {
          await siblingStarted.wait()
          throw TestUploadError.injectedFailure("first-encrypted-failed")
        }
        await siblingStarted.signal()
        try await Task.sleep(for: .seconds(10))
        await recorder.end()
        return Self.fakeBlob(seed: "unexpected-\(seq)", mimeType: "application/octet-stream")
      } catch {
        if Task.isCancelled || error is CancellationError {
          await recorder.recordCancellation()
        }
        await recorder.end()
        throw error
      }
    }

    await #expect(throws: TestUploadError.injectedFailure("first-encrypted-failed")) {
      _ = try await model.createEncryptedCircleImages(items: items)
    }
    #expect(await recorder.cancelledCount >= 1)
  }

  // MARK: - 3. Video + caption overlap and sibling cancellation

  @Test("createVideoEmbed overlaps caption upload with video upload and passes returned blob explicitly")
  func createVideoEmbedOverlapsCaptionAndVideo() async throws {
    let model = await makeViewModel()
    let manager = try #require(model.mediaUploadManager)
    model.videoItem = makeVideoItem(altText: "captioned-video", withCaption: true)

    let gate = OverlapGate(target: 2)
    let expectedVideoBlob = Self.fakeBlob(seed: "video-blob-1", mimeType: "video/mp4", size: 4096)
    let expectedCaptionBlob = Self.fakeBlob(seed: "caption-blob-1", mimeType: "text/vtt", size: 64)

    manager.captionBlobUploadForTesting = { caption in
      await gate.arrive()
      return AppBskyEmbedVideo.Caption(lang: caption.lang, file: expectedCaptionBlob)
    }
    manager.videoUploadForTesting = { _, _ in
      await gate.arrive()
      return expectedVideoBlob
    }

    let embed = try await model.createVideoEmbed()

    guard case .appBskyEmbedVideo(let videoEmbed) = embed else {
      Issue.record("Expected video embed")
      return
    }
    #expect(videoEmbed.video.ref?.cid == expectedVideoBlob.ref?.cid)
    #expect(videoEmbed.captions?.count == 1)
    #expect(videoEmbed.captions?.first?.file.ref?.cid == expectedCaptionBlob.ref?.cid)
    #expect(videoEmbed.alt == "captioned-video")
  }

  @Test("createVideoEmbed cancels video upload immediately when caption upload fails")
  func createVideoEmbedCancelsVideoWhenCaptionFails() async throws {
    let model = await makeViewModel()
    let manager = try #require(model.mediaUploadManager)
    model.videoItem = makeVideoItem(altText: "caption-fails", withCaption: true)

    let recorder = ConcurrencyRecorder()
    let videoStarted = AsyncSignal()

    manager.captionBlobUploadForTesting = { _ in
      await videoStarted.wait()
      throw TestUploadError.injectedFailure("caption-failed")
    }
    manager.videoUploadForTesting = { _, _ in
      _ = await recorder.begin()
      await videoStarted.signal()
      do {
        try await Task.sleep(for: .seconds(10))
        await recorder.end()
        return Self.fakeBlob(seed: "never", mimeType: "video/mp4")
      } catch {
        if Task.isCancelled || error is CancellationError {
          await recorder.recordCancellation()
        }
        await recorder.end()
        throw error
      }
    }

    await #expect(throws: TestUploadError.injectedFailure("caption-failed")) {
      _ = try await model.createVideoEmbed()
    }
    #expect(await recorder.cancelledCount == 1)
  }

  @Test("createVideoEmbed cancels caption upload immediately when video upload fails")
  func createVideoEmbedCancelsCaptionWhenVideoFails() async throws {
    let model = await makeViewModel()
    let manager = try #require(model.mediaUploadManager)
    model.videoItem = makeVideoItem(altText: "video-fails", withCaption: true)

    let recorder = ConcurrencyRecorder()
    let captionStarted = AsyncSignal()

    manager.videoUploadForTesting = { _, _ in
      await captionStarted.wait()
      throw TestUploadError.injectedFailure("video-failed")
    }
    manager.captionBlobUploadForTesting = { caption in
      _ = await recorder.begin()
      await captionStarted.signal()
      do {
        try await Task.sleep(for: .seconds(10))
        await recorder.end()
        return AppBskyEmbedVideo.Caption(lang: caption.lang, file: Self.fakeBlob(seed: "never", mimeType: "text/vtt"))
      } catch {
        if Task.isCancelled || error is CancellationError {
          await recorder.recordCancellation()
        }
        await recorder.end()
        throw error
      }
    }

    await #expect(throws: TestUploadError.injectedFailure("video-failed")) {
      _ = try await model.createVideoEmbed()
    }
    #expect(await recorder.cancelledCount == 1)
  }

  @Test("createVideoEmbed cancels sibling upload when attachment ownership changes mid-flight")
  func createVideoEmbedCancelsSiblingOnOwnershipChange() async throws {
    let model = await makeViewModel()
    let manager = try #require(model.mediaUploadManager)
    model.videoItem = makeVideoItem(altText: "ownership-change", withCaption: true)

    let recorder = ConcurrencyRecorder()
    let videoStarted = AsyncSignal()

    manager.captionBlobUploadForTesting = { caption in
      await videoStarted.wait()
      // Change ownership while video upload is still suspended in flight.
      await MainActor.run {
        model.videoItem = nil
      }
      return AppBskyEmbedVideo.Caption(lang: caption.lang, file: Self.fakeBlob(seed: "cap", mimeType: "text/vtt"))
    }
    manager.videoUploadForTesting = { _, _ in
      _ = await recorder.begin()
      await videoStarted.signal()
      do {
        try await Task.sleep(for: .seconds(10))
        await recorder.end()
        return Self.fakeBlob(seed: "never", mimeType: "video/mp4")
      } catch {
        if Task.isCancelled || error is CancellationError {
          await recorder.recordCancellation()
        }
        await recorder.end()
        throw error
      }
    }

    await #expect(throws: CancellationError.self) {
      _ = try await model.createVideoEmbed()
    }
    #expect(await recorder.cancelledCount == 1)
  }

  // MARK: - 4. Thread creation concurrency, ordering, and serialized video entries

  @Test("createThread overlaps facets and non-video embeds, preserves entry order, and serializes video entries")
  func createThreadOverlapsNonVideoPreservesOrderAndSerializesVideos() async throws {
    let model = await makeViewModel()
    let manager = try #require(model.mediaUploadManager)
    let thumbJPEG = try makeJPEG(width: 20, height: 20, seed: 99)

    let cardURL = "https://example.com/thread-card"
    let card = URLCardResponse(
      error: "",
      likelyType: "html",
      url: cardURL,
      title: "Thread Card",
      description: "Card description",
      image: "https://example.com/thumb.jpg"
    )

    var entry0 = ThreadEntry()
    entry0.text = "Entry 0 mentions @alice.test"
    entry0.mediaItems = [try makeImageItem(altText: "entry-0-img", seed: 1)]

    var entry1 = ThreadEntry()
    entry1.text = "Entry 1 mentions @bob.test"
    entry1.urlCards = [cardURL: card]
    entry1.selectedEmbedURL = cardURL

    var entry2 = ThreadEntry()
    entry2.text = "Entry 2 mentions @carol.test"
    entry2.mediaItems = [try makeImageItem(altText: "entry-2-img", seed: 2)]

    var entry3 = ThreadEntry()
    entry3.text = "Entry 3 video one"
    entry3.videoItem = makeVideoItem(altText: "entry-3-vid", withCaption: false)

    var entry4 = ThreadEntry()
    entry4.text = "Entry 4 video two"
    entry4.videoItem = makeVideoItem(altText: "entry-4-vid", withCaption: false)

    model.isThreadMode = true
    model.threadEntries = [entry0, entry1, entry2, entry3, entry4]
    model.currentThreadIndex = 0
    model.postText = entry0.text
    model.mediaItems = entry0.mediaItems

    let nonVideoRecorder = ConcurrencyRecorder()
    let videoRecorder = ConcurrencyRecorder()

    model.mentionResolveForTesting = { handle in
      _ = await nonVideoRecorder.begin()
      do {
        try await Task.sleep(for: .milliseconds(30))
        let did = try DID(didString: "did:plc:\(handle.replacingOccurrences(of: ".", with: ""))")
        let parsedHandle = try Handle(handleString: handle)
        await nonVideoRecorder.end()
        return AppBskyActorDefs.ProfileViewBasic(
          did: did,
          handle: parsedHandle,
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
      } catch {
        await nonVideoRecorder.end()
        throw error
      }
    }

    model.thumbnailDownloadForTesting = { url in
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: nil,
        headerFields: ["Content-Type": "image/jpeg"]
      )!
      return (thumbJPEG, response)
    }

    model.imageBlobUploadForTesting = { data, mimeType in
      let seq = await nonVideoRecorder.begin()
      do {
        try await Task.sleep(for: .milliseconds(30))
        await nonVideoRecorder.end()
        return Self.fakeBlob(seed: "thread-img-\(seq)-\(data.count)", mimeType: mimeType, size: data.count)
      } catch {
        await nonVideoRecorder.end()
        throw error
      }
    }

    manager.videoUploadForTesting = { _, owner in
      let seq = await videoRecorder.begin()
      do {
        try await Task.sleep(for: .milliseconds(25))
        await videoRecorder.end()
        return Self.fakeBlob(seed: "thread-vid-\(seq)-\(owner.mediaID)", mimeType: "video/mp4", size: 2048)
      } catch {
        await videoRecorder.end()
        throw error
      }
    }

    let captured = CapturedThreadSubmission()
    model.threadSubmitForTesting = { posts, facets, embeds in
      captured.posts = posts
      captured.facets = facets
      captured.embeds = embeds
    }

    _ = try await model.createThread()

    // Non-video facet resolution and embed uploads overlapped across entries.
    #expect(await nonVideoRecorder.maxConcurrent >= 2)
    // Video entries ran strictly serially so MediaUploadManager never cancelled an active upload.
    #expect(await videoRecorder.totalStarted == 2)
    #expect(await videoRecorder.maxConcurrent == 1)

    // Resolved profiles and cached thumbnails merged safely on @MainActor.
    #expect(model.resolvedProfiles["alice.test"] != nil)
    #expect(model.resolvedProfiles["bob.test"] != nil)
    #expect(model.resolvedProfiles["carol.test"] != nil)
    #expect(model.thumbnailCache[card.resolvedURL] != nil)

    // Exact entry ordering preserved.
    #expect(captured.posts == [
      "Entry 0 mentions @alice.test",
      "Entry 1 mentions @bob.test",
      "Entry 2 mentions @carol.test",
      "Entry 3 video one",
      "Entry 4 video two",
    ])
    #expect(captured.facets.count == 5)
    #expect(!captured.facets[0].isEmpty)
    #expect(!captured.facets[1].isEmpty)
    #expect(!captured.facets[2].isEmpty)

    #expect(captured.embeds.count == 5)
    if case .appBskyEmbedImages(let imgs0) = captured.embeds[0] {
      #expect(imgs0.images.first?.alt == "entry-0-img")
    } else {
      Issue.record("Expected images embed at index 0")
    }
    if case .appBskyEmbedExternal(let ext1) = captured.embeds[1] {
      #expect(ext1.external.uri.uriString() == card.resolvedURL)
      #expect(ext1.external.thumb != nil)
    } else {
      Issue.record("Expected external link card embed at index 1")
    }
    if case .appBskyEmbedImages(let imgs2) = captured.embeds[2] {
      #expect(imgs2.images.first?.alt == "entry-2-img")
    } else {
      Issue.record("Expected images embed at index 2")
    }
    if case .appBskyEmbedVideo(let vid3) = captured.embeds[3] {
      #expect(vid3.alt == "entry-3-vid")
    } else {
      Issue.record("Expected video embed at index 3")
    }
    if case .appBskyEmbedVideo(let vid4) = captured.embeds[4] {
      #expect(vid4.alt == "entry-4-vid")
    } else {
      Issue.record("Expected video embed at index 4")
    }
  }
}
