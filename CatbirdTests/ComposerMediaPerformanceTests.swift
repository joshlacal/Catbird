import CatbirdShared
import CryptoKit
import Foundation
import ImageIO
import Petrel
import SwiftUI
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Catbird

@Suite("Composer media performance")
@MainActor
struct ComposerMediaPerformanceTests {
  private func makeViewModel() async -> PostComposerViewModel {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let state = AppState(userDID: "did:plc:composermediaperftest", client: client)
    return PostComposerViewModel(appState: state)
  }

  /// Renders at scale 1, so `size` is the pixel size.
  private func jpeg(color: UIColor, size: CGSize = CGSize(width: 64, height: 48)) throws -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
      color.setFill()
      context.fill(CGRect(origin: .zero, size: size))
    }
    return try #require(image.jpegData(compressionQuality: 0.9))
  }

  private func imageItem(_ data: Data) -> PostComposerViewModel.MediaItem {
    var item = PostComposerViewModel.MediaItem()
    item.rawData = data
    item.isLoading = false
    if let preview = ComposerImagePreparation.makePreviewSynchronously(from: data) {
      item.applyPreview(preview)
    }
    return item
  }

  /// A saved draft attachment whose bytes live in a draft file, as a restored or picked photo has.
  private func restoredItem(_ data: Data) throws -> PostComposerViewModel.MediaItem {
    let urlString = try #require(CodableMediaItem.persistImageData(data))
    let saved = CodableMediaItem(
      altText: "", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
      rawVideoURLString: nil, rawImageURLString: urlString
    )
    return saved.toMediaItem()
  }

  /// A two-frame GIF, which the composer turns into a video.
  private func animatedGIF() throws -> Data {
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, 2, nil)
    )
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    for color in [UIColor.systemRed, UIColor.systemBlue] {
      let frame = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format).image { context in
        color.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
      }
      let properties = [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]
      ] as CFDictionary
      CGImageDestinationAddImage(destination, try #require(frame.cgImage), properties)
    }
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<50 where !condition() {
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  // MARK: - Lifetime

  @Test("A composer that processed text is released once its owner lets go")
  func composerIsReleasedAfterTextProcessing() async throws {
    weak var released: PostComposerViewModel?
    do {
      let model = await makeViewModel()
      model.mediaItems = [imageItem(try jpeg(color: .systemTeal))]
      model.postText = "Checking the composer for leaks"
      released = model
    }
    // Let the 300 ms text debounce fire and any short-lived work finish.
    for _ in 0..<40 where released != nil {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(released == nil)
  }

  @Test("A composer with a pending link-card debounce is released once its owner lets go")
  func composerIsReleasedWithPendingLinkCardDebounce() async throws {
    weak var released: PostComposerViewModel?
    do {
      let model = await makeViewModel()
      model.mediaItems = [imageItem(try jpeg(color: .systemTeal))]
      model.postText = "A link to check https://example.com/composer-lifetime"
      // The text pass runs after 300 ms and schedules the 500 ms card debounce; let go before
      // that fires, so no card request (which would hold the model) starts.
      try await Task.sleep(for: .milliseconds(400))
      #expect(model.urlCardDebounceTask != nil)
      released = model
    }
    for _ in 0..<40 where released != nil {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(released == nil)
  }

  // MARK: - Draft image files

  @Test("Repeated draft saves reuse each image's file until its bytes change")
  func draftSavesReuseImageFiles() async throws {
    let model = await makeViewModel()
    let original = try jpeg(color: .systemOrange)
    var item = imageItem(original)
    model.mediaItems = [item]

    let first = model.saveDraftState().mediaItems.first?.rawImageURLString
    let firstURL = try #require(first.flatMap(URL.init(string:)))
    #expect(try Data(contentsOf: firstURL) == original)

    model.postText = "An edit that changes the draft"
    let second = model.saveDraftState().mediaItems.first?.rawImageURLString
    #expect(second == first)

    // A crop or edit replaces the bytes, which must produce a new file.
    let edited = try jpeg(color: .systemPurple)
    item.rawData = edited
    model.mediaItems = [item]
    let third = model.saveDraftState().mediaItems.first?.rawImageURLString
    let thirdURL = try #require(third.flatMap(URL.init(string:)))
    #expect(third != first)
    #expect(try Data(contentsOf: thirdURL) == edited)
  }

  @Test("A draft file removed from disk is written again on the next save")
  func missingDraftFileIsRewritten() async throws {
    let model = await makeViewModel()
    let data = try jpeg(color: .systemGreen, size: CGSize(width: 31, height: 17))
    model.mediaItems = [imageItem(data)]
    let saved = try #require(model.saveDraftState().mediaItems.first?.rawImageURLString)
    let url = try #require(URL(string: saved))
    try FileManager.default.removeItem(at: url)

    model.postText = "Saved again"
    let resaved = model.saveDraftState().mediaItems.first?.rawImageURLString

    #expect(resaved == saved)
    #expect(try Data(contentsOf: url) == data)
  }

  @Test("A draft file removed from disk is written again off the main actor on the next autosave")
  func missingDraftFileIsRewrittenOnAutosave() async throws {
    let model = await makeViewModel()
    let data = try jpeg(color: .systemCyan, size: CGSize(width: 33, height: 19))
    model.mediaItems = [imageItem(data)]
    let saved = try #require(model.saveDraftState().mediaItems.first?.rawImageURLString)
    let url = try #require(URL(string: saved))
    defer { try? FileManager.default.removeItem(at: url) }
    try FileManager.default.removeItem(at: url)

    model.postText = "Autosaved again"
    let resaved = model.saveDraftState(allowSynchronousImageWrite: false).mediaItems.first?.rawImageURLString

    #expect(resaved == saved)
    try await waitUntil { FileManager.default.fileExists(atPath: url.path) }
    #expect(try Data(contentsOf: url) == data)
  }

  @Test("Thread entries reuse the active post's image file")
  func threadCopiesShareImageFile() async throws {
    let model = await makeViewModel()
    let item = imageItem(try jpeg(color: .systemPink))
    model.mediaItems = [item]
    model.isThreadMode = true
    model.threadEntries = [ThreadEntry(mediaItems: [item])]

    let draft = model.saveDraftState()

    #expect(draft.mediaItems.first?.rawImageURLString != nil)
    #expect(draft.threadEntries.first?.mediaItems.first?.rawImageURLString == draft.mediaItems.first?.rawImageURLString)
  }

  @Test("A photo restored from its draft file and then changed saves its new bytes")
  func restoredThenEditedDraftSavesNewBytes() async throws {
    let model = await makeViewModel()
    let original = try jpeg(color: .systemYellow, size: CGSize(width: 41, height: 29))
    var item = try restoredItem(original)
    let restoredURL = try #require(item.rawImageURL)
    #expect(item.rawData == original)

    let edited = try jpeg(color: .systemBrown, size: CGSize(width: 41, height: 29))
    item.rawData = edited
    model.mediaItems = [item]

    let saved = try #require(model.saveDraftState().mediaItems.first?.rawImageURLString)
    #expect(saved != restoredURL.absoluteString)
    #expect(try Data(contentsOf: try #require(URL(string: saved))) == edited)
  }

  /// Restored images hydrate off the main actor and seed `draftImageFiles` upon completion so
  /// saves both during and after hydration reuse the restored draft file without re-hashing.
  @Test("A restored draft's saves preserve and reuse its files without re-hashing")
  func restoredDraftSaveReusesItsFiles() async throws {
    let template = await makeViewModel().saveDraftState()
    let data = try jpeg(color: .systemIndigo, size: CGSize(width: 43, height: 31))
    // A draft file whose name is not the hash of its bytes: only a save that reuses the restored
    // file keeps this URL; hashing the bytes again would name a different file.
    let hashed = try #require(CodableMediaItem.persistImageData(data).flatMap(URL.init(string:)))
    let restoredFile = hashed.deletingLastPathComponent()
      .appendingPathComponent("draft_image_restore-reuse-\(UUID().uuidString).jpg")
    try data.write(to: restoredFile)
    defer { try? FileManager.default.removeItem(at: restoredFile) }
    let attachment = CodableMediaItem(
      altText: "", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
      rawVideoURLString: nil, rawImageURLString: restoredFile.absoluteString
    )
    let draft = PostComposerDraft(
      postText: "Reopened", mediaItems: [attachment], videoItem: nil, selectedGif: nil,
      selectedLanguages: [], selectedLabels: [], outlineTags: [], threadEntries: template.threadEntries,
      isThreadMode: false, currentThreadIndex: 0, parentPostURI: nil, quotedPostURI: nil
    )
    let model = await makeViewModel()

    model.restoreDraftState(draft, hydrateRemoteReferences: false)
    // Immediately after restore, bytes are not read synchronously on MainActor, yet autosave is lossless.
    #expect(model.mediaItems.first?.isLoading == true)
    #expect(model.mediaItems.first?.rawData == nil)
    #expect(model.saveDraftState().mediaItems.first?.rawImageURLString == restoredFile.absoluteString)

    await model.awaitDraftMediaHydration()
    #expect(model.mediaItems.first?.isLoading == false)
    #expect(model.mediaItems.first?.rawData == data)
    #expect(model.mediaItems.first?.image != nil)

    let saved = model.saveDraftState().mediaItems.first?.rawImageURLString
    #expect(saved == restoredFile.absoluteString)
    #expect(saved != hashed.absoluteString)
    #expect(try Data(contentsOf: restoredFile) == data)
  }

  private func makeTwoPostThreadDraft(firstURL: URL, secondURL: URL) -> PostComposerDraft {
    var firstItem = CodableMediaItem(
      altText: "First photo", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
      rawVideoURLString: nil, rawImageURLString: firstURL.absoluteString
    )
    firstItem.attachmentID = UUID()
    var secondItem = CodableMediaItem(
      altText: "Second photo", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
      rawVideoURLString: nil, rawImageURLString: secondURL.absoluteString
    )
    secondItem.attachmentID = UUID()

    var entry1 = ThreadEntry(text: "Post one")
    entry1.mediaItems = [firstItem.toMediaItemPlaceholder()]
    var entry2 = ThreadEntry(text: "Post two")
    entry2.mediaItems = [secondItem.toMediaItemPlaceholder()]

    return PostComposerDraft(
      postText: "Post one",
      mediaItems: [firstItem],
      videoItem: nil,
      selectedGif: nil,
      selectedLanguages: [],
      selectedLabels: [],
      outlineTags: [],
      threadEntries: [
        CodableThreadEntry(from: entry1, parentPost: nil, quotedPost: nil),
        CodableThreadEntry(from: entry2, parentPost: nil, quotedPost: nil)
      ],
      isThreadMode: true,
      currentThreadIndex: 0,
      parentPostURI: nil,
      quotedPostURI: nil
    )
  }

  @Test("Multi-post thread drafts hydrate images progressively off the main actor with lossless autosave")
  func threadDraftHydratesProgressively() async throws {
    let firstData = try jpeg(color: .systemRed, size: CGSize(width: 80, height: 60))
    let secondData = try jpeg(color: .systemBlue, size: CGSize(width: 100, height: 50))
    let firstURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("thread-hydrate-1-\(UUID().uuidString).jpg")
    let secondURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("thread-hydrate-2-\(UUID().uuidString).jpg")
    try firstData.write(to: firstURL)
    try secondData.write(to: secondURL)
    defer {
      try? FileManager.default.removeItem(at: firstURL)
      try? FileManager.default.removeItem(at: secondURL)
    }

    let draft = makeTwoPostThreadDraft(firstURL: firstURL, secondURL: secondURL)

    let model = await makeViewModel()
    model.restoreDraftState(draft, hydrateRemoteReferences: false)

    // Non-I/O placeholder phase: loading state blocks submit and autosave preserves all URLs.
    #expect(model.mediaItems.first?.isLoading == true)
    #expect(model.mediaItems.first?.rawData == nil)
    #expect(model.threadEntries[1].mediaItems.first?.isLoading == true)
    #expect(model.threadEntries[1].mediaItems.first?.rawData == nil)
    #expect(model.submitValidationState.reason == .mediaPreparing)
    let midHydrationSave = model.saveDraftState()
    #expect(midHydrationSave.mediaItems.first?.rawImageURLString == firstURL.absoluteString)
    #expect(midHydrationSave.threadEntries[1].mediaItems.first?.rawImageURLString == secondURL.absoluteString)

    await model.awaitDraftMediaHydration()

    #expect(model.mediaItems.first?.isLoading == false)
    #expect(model.mediaItems.first?.rawData == firstData)
    #expect(model.mediaItems.first?.image != nil)
    #expect(model.threadEntries[0].mediaItems.first?.rawData == firstData)
    #expect(model.threadEntries[0].mediaItems.first?.isLoading == false)
    #expect(model.threadEntries[1].mediaItems.first?.rawData == secondData)
    #expect(model.threadEntries[1].mediaItems.first?.image != nil)
    #expect(model.threadEntries[1].mediaItems.first?.isLoading == false)
    #expect(model.canSubmitPost)
  }

  @Test("Switching drafts or clearing cancels pending draft hydration cleanly")
  func draftSwitchAndClearCancelPendingHydration() async throws {
    let firstData = try jpeg(color: .systemOrange, size: CGSize(width: 64, height: 64))
    let secondData = try jpeg(color: .systemTeal, size: CGSize(width: 64, height: 64))
    let firstURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("cancel-hydrate-1-\(UUID().uuidString).jpg")
    let secondURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("cancel-hydrate-2-\(UUID().uuidString).jpg")
    try firstData.write(to: firstURL)
    try secondData.write(to: secondURL)
    defer {
      try? FileManager.default.removeItem(at: firstURL)
      try? FileManager.default.removeItem(at: secondURL)
    }

    let firstDraft = PostComposerDraft(
      postText: "First draft",
      mediaItems: [
        CodableMediaItem(
          altText: "First", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
          rawVideoURLString: nil, rawImageURLString: firstURL.absoluteString
        )
      ],
      videoItem: nil, selectedGif: nil, selectedLanguages: [], selectedLabels: [], outlineTags: [],
      threadEntries: [], isThreadMode: false, currentThreadIndex: 0, parentPostURI: nil, quotedPostURI: nil
    )
    let secondDraft = PostComposerDraft(
      postText: "Second draft",
      mediaItems: [
        CodableMediaItem(
          altText: "Second", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
          rawVideoURLString: nil, rawImageURLString: secondURL.absoluteString
        )
      ],
      videoItem: nil, selectedGif: nil, selectedLanguages: [], selectedLabels: [], outlineTags: [],
      threadEntries: [], isThreadMode: false, currentThreadIndex: 0, parentPostURI: nil, quotedPostURI: nil
    )

    let model = await makeViewModel()
    model.restoreDraftState(firstDraft, hydrateRemoteReferences: false)
    model.restoreDraftState(secondDraft, hydrateRemoteReferences: false)
    await model.awaitDraftMediaHydration()

    #expect(model.postText == "Second draft")
    #expect(model.mediaItems.count == 1)
    #expect(model.mediaItems.first?.altText == "Second")
    #expect(model.mediaItems.first?.rawData == secondData)

    model.restoreDraftState(firstDraft, hydrateRemoteReferences: false)
    model.clearAll()
    await model.awaitDraftMediaHydration()
    #expect(model.mediaItems.isEmpty)
    #expect(model.postText.isEmpty)
  }

  @Test("Failed GIF retry semantics are preserved during async draft hydration")
  func failedGifPreservedDuringAsyncHydration() async throws {
    let gifData = try animatedGIF()
    let gifURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("failed-gif-hydrate-\(UUID().uuidString).gif")
    try gifData.write(to: gifURL)
    defer { try? FileManager.default.removeItem(at: gifURL) }

    let draft = PostComposerDraft(
      postText: "GIF retry",
      mediaItems: [
        CodableMediaItem(
          altText: "Animated", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
          isGifConversion: true, rawVideoURLString: nil, rawImageURLString: gifURL.absoluteString
        )
      ],
      videoItem: nil, selectedGif: nil, selectedLanguages: [], selectedLabels: [], outlineTags: [],
      threadEntries: [], isThreadMode: false, currentThreadIndex: 0, parentPostURI: nil, quotedPostURI: nil
    )

    let model = await makeViewModel()
    model.restoreDraftState(draft, hydrateRemoteReferences: false)
    await model.awaitDraftMediaHydration()

    let restored = try #require(model.mediaItems.first)
    #expect(restored.isGifConversion)
    #expect(restored.rawData == gifData)
    #expect(restored.image == nil)
    #expect(!restored.isLoading)
    #expect(model.submitValidationState.reason == .mediaUnavailable)
  }

  @Test("Non-blocking autosave enqueues off-main draft file writes for uncached attachments")
  func nonBlockingAutosaveEnqueuesOffMainDraftWrite() async throws {
    let model = await makeViewModel()
    let data = try jpeg(color: .systemMint, size: CGSize(width: 48, height: 32))
    model.mediaItems = [imageItem(data)]

    // Non-blocking save returns immediately without hashing or writing synchronously on MainActor.
    let immediate = model.saveDraftState(allowSynchronousImageWrite: false)
    #expect(immediate.mediaItems.first?.rawImageURLString == nil)

    try await waitUntil {
      model.saveDraftState(allowSynchronousImageWrite: false).mediaItems.first?.rawImageURLString != nil
    }
    let persisted = try #require(
      model.saveDraftState(allowSynchronousImageWrite: false).mediaItems.first?.rawImageURLString
    )
    let persistedURL = try #require(URL(string: persisted))
    defer { try? FileManager.default.removeItem(at: persistedURL) }
    #expect(try Data(contentsOf: persistedURL) == data)
  }

  @Test("A composer that doesn't own a saved draft writes no draft file when a photo loads")
  func previewLoadWithoutDraftOwnershipWritesNoFile() async throws {
    let model = await makeViewModel()
    #expect(!model.ownsEditingDraft)
    let data = try jpeg(color: .systemTeal, size: CGSize(width: 37, height: 23))
    var item = PostComposerViewModel.MediaItem()
    item.rawData = data
    model.mediaItems = [item]

    await model.loadImageForItem(withId: item.id)

    let loaded = try #require(model.mediaItems.first)
    #expect(loaded.image != nil)
    #expect(!loaded.isLoading)
    #expect(loaded.rawImageURL == nil)
    let container = try #require(FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: AppGroupConstants.suiteName
    ))
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let expected = container.appendingPathComponent("SharedDrafts/draft_image_\(digest).jpg")
    #expect(!FileManager.default.fileExists(atPath: expected.path))
  }

  // MARK: - Thumbnails

  @Test("Restored draft images show a downsampled thumbnail with the full aspect ratio")
  func restoredDraftUsesThumbnail() throws {
    let data = try jpeg(color: .systemBlue, size: CGSize(width: 2400, height: 1200))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("composer-thumb-\(UUID()).jpg")
    try data.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let saved = CodableMediaItem(
      altText: "", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
      rawVideoURLString: nil, rawImageURLString: url.absoluteString
    )

    let restored = saved.toMediaItem()

    #expect(restored.image != nil)
    #expect(restored.rawData == data)
    #expect(restored.aspectRatio == CGSize(width: 2400, height: 1200))
  }

  @Test("Removing an earlier photo while a later one decodes leaves the later photo its own thumbnail")
  func previewLandsOnItsOwnPhotoAfterEarlierRemoval() async throws {
    let model = await makeViewModel()
    let first = imageItem(try jpeg(color: .systemRed, size: CGSize(width: 50, height: 50)))
    var second = PostComposerViewModel.MediaItem()
    second.rawData = try jpeg(color: .systemBlue, size: CGSize(width: 3000, height: 2000))
    model.mediaItems = [first, second]

    let load = Task { await model.loadImageForItem(withId: second.id) }
    for _ in 0..<100 where model.mediaItems.last?.isLoading != true {
      await Task.yield()
    }
    // The load is suspended in its background decode; nothing else runs on the main actor
    // until this test awaits again.
    try #require(model.mediaItems.last?.isLoading == true)
    try #require(model.mediaItems.last?.image == nil)
    model.removeMediaItem(withId: first.id)
    await load.value

    #expect(model.mediaItems.count == 1)
    let remaining = try #require(model.mediaItems.first)
    #expect(remaining.id == second.id)
    #expect(remaining.image != nil)
    #expect(remaining.aspectRatio == CGSize(width: 3000, height: 2000))
    #expect(!remaining.isLoading)
  }

  // MARK: - Crop

  @Test("Cropping blocks submit until the square photo replaces the original")
  func cropBlocksSubmitUntilApplied() async throws {
    let model = await makeViewModel()
    let original = try jpeg(color: .systemIndigo, size: CGSize(width: 1200, height: 800))
    let item = imageItem(original)
    model.mediaItems = [item]
    model.postText = "Cropping"

    model.cropMediaItemToSquare(id: item.id)

    #expect(model.mediaItems.first?.isLoading == true)
    #expect(model.submitValidationState.reason == .mediaPreparing)
    try await waitUntil { model.mediaItems.first?.isLoading != true }
    let cropped = try #require(model.mediaItems.first)
    #expect(!cropped.isLoading)
    #expect(cropped.rawData != original)
    #expect(cropped.aspectRatio == CGSize(width: 800, height: 800))
    #expect(cropped.image != nil)
  }

  @Test("A cropped photo that already had a draft file comes back cropped from the draft")
  func cropSurvivesDraftRoundTrip() async throws {
    let model = await makeViewModel()
    let original = try jpeg(color: .systemMint, size: CGSize(width: 120, height: 80))
    let item = try restoredItem(original)
    #expect(item.rawImageURL != nil)
    model.mediaItems = [item]
    _ = model.saveDraftState()

    model.cropMediaItemToSquare(id: item.id)
    try await waitUntil { model.mediaItems.first?.isLoading != true }
    let cropped = try #require(model.mediaItems.first?.rawData)
    #expect(cropped != original)

    let reopened = try #require(model.saveDraftState().mediaItems.first).toMediaItem()
    #expect(reopened.rawData == cropped)
    #expect(reopened.aspectRatio == CGSize(width: 80, height: 80))
  }

  @Test("A crop updates the thread entry's copy of the photo as well")
  func cropUpdatesThreadEntryCopy() async throws {
    let model = await makeViewModel()
    let original = try jpeg(color: .systemCyan, size: CGSize(width: 90, height: 60))
    let item = imageItem(original)
    model.isThreadMode = true
    model.mediaItems = [item]
    model.threadEntries = [ThreadEntry(mediaItems: [item])]

    model.cropMediaItemToSquare(id: item.id)
    try await waitUntil { model.mediaItems.first?.isLoading != true }

    let active = try #require(model.mediaItems.first)
    let entryCopy = try #require(model.threadEntries.first?.mediaItems.first)
    #expect(active.rawData != original)
    #expect(entryCopy.rawData == active.rawData)
    #expect(entryCopy.aspectRatio == CGSize(width: 60, height: 60))
    #expect(!entryCopy.isLoading)
  }

  @Test("A photo that can't be cropped keeps its bytes and says so")
  func failedCropKeepsPhoto() async throws {
    let model = await makeViewModel()
    let bytes = Data("Not an image".utf8)
    var item = PostComposerViewModel.MediaItem()
    item.rawData = bytes
    item.isLoading = false
    model.mediaItems = [item]

    model.cropMediaItemToSquare(id: item.id)
    try await waitUntil { model.mediaItems.first?.isLoading != true }

    #expect(model.mediaItems.first?.isLoading == false)
    #expect(model.mediaItems.first?.rawData == bytes)
    #expect(model.alertItem != nil)
  }

  @Test("A crop that finishes after the composer was cleared changes nothing")
  func cropAfterClearIsDropped() async throws {
    let model = await makeViewModel()
    let original = try jpeg(color: .systemRed, size: CGSize(width: 1200, height: 800))
    var item = imageItem(original)
    model.mediaItems = [item]

    model.cropMediaItemToSquare(id: item.id)
    model.clearAll()
    // The same attachment and bytes come back, as a re-opened draft would bring them. The
    // stale crop only stops this copy from reading as preparing.
    item.isLoading = true
    model.mediaItems = [item]
    try await waitUntil { model.mediaItems.first?.isLoading != true }

    #expect(model.mediaItems.first?.isLoading == false)
    #expect(model.mediaItems.first?.rawData == original)
    #expect(model.mediaItems.first?.aspectRatio == CGSize(width: 1200, height: 800))
    #expect(model.alertItem == nil)
  }

  // MARK: - Text pass

  @Test("Parsing without language detection keeps facets and skips the language")
  func parserCanSkipLanguageDetection() {
    let text = "Bonjour à tous, voici un lien https://example.com et un #tag"
    let detected = PostParser.parsePostContent(text, resolvedProfiles: [:])
    let skipped = PostParser.parsePostContent(text, resolvedProfiles: [:], detectLanguage: false)

    // CreatePostIntent relies on the default detecting the language.
    #expect(detected.detectedLanguage == "fr")
    #expect(!detected.facets.isEmpty)
    #expect(detected.urls == ["https://example.com"])
    #expect(detected.hashtags == ["tag"])
    #expect(skipped.detectedLanguage == nil)
    #expect(skipped.facets == detected.facets)
    #expect(skipped.urls == detected.urls)
    #expect(skipped.hashtags == detected.hashtags)
  }

  // MARK: - Paste

  @Test("Pasting an animated GIF and a still together attaches only the GIF")
  func pastedGIFThenStillAttachesOnlyTheGIF() async throws {
    let model = await makeViewModel()
    let gif = try animatedGIF()
    try #require(model.isDataAnimatedGIF(gif))
    let still = try jpeg(color: .systemGreen)
    let providers = [gif, still].map { NSItemProvider(item: $0 as NSData, typeIdentifier: "public.image") }

    await model.handleMediaPaste(providers)

    // The GIF either became the video or stayed as a retryable GIF conversion; the still
    // must not sit next to it, where posting would silently drop one of them.
    #expect(!model.mediaItems.contains { !$0.isGifConversion })
    #expect(model.videoItem != nil || model.mediaItems.contains { $0.isGifConversion })
    #expect(model.alertItem != nil)
  }

  // MARK: - GIF picker

  private func tenorGif(formats: TenorMediaFormats) -> TenorGif {
    TenorGif(
      id: "gif", title: "", content_description: "", itemurl: "", url: "https://example.com/gif",
      tags: [], media_formats: formats, created: 0, flags: [], hasaudio: false,
      content_description_source: ""
    )
  }

  private func format(_ name: String, width: Int, ext: String = "mp4") -> TenorMediaItem {
    TenorMediaItem(url: "https://media.example/\(name).\(ext)", dims: [width, width], duration: 1, preview: "", size: nil)
  }

  @Test("Grid tiles stream the smallest sharp rendition, never the looped one")
  func tilesPickSmallestSharpRendition() {
    let gif = tenorGif(formats: TenorMediaFormats(
      gif: nil, mediumgif: nil, tinygif: nil, nanogif: nil,
      mp4: format("mp4", width: 498), loopedmp4: format("loopedmp4", width: 498),
      tinymp4: format("tinymp4", width: 220), nanomp4: format("nanomp4", width: 90),
      webm: nil, tinywebm: nil, nanowebm: nil, webp: nil, gifpreview: nil, tinygifpreview: nil, nanogifpreview: nil
    ))

    #expect(GifVideoView.videoURL(for: gif, rendition: .tile(pixelWidth: 100))?.lastPathComponent == "nanomp4.mp4")
    #expect(GifVideoView.videoURL(for: gif, rendition: .tile(pixelWidth: 280))?.lastPathComponent == "tinymp4.mp4")
    #expect(GifVideoView.videoURL(for: gif, rendition: .tile(pixelWidth: 510))?.lastPathComponent == "mp4.mp4")
    #expect(GifVideoView.videoURL(for: gif, rendition: .tile(pixelWidth: 2000))?.lastPathComponent == "mp4.mp4")
    #expect(GifVideoView.videoURL(for: gif, rendition: .full)?.lastPathComponent == "loopedmp4.mp4")

    // With no other MP4, a tile falls back to the full rendition rather than showing nothing.
    let loopedOnly = tenorGif(formats: TenorMediaFormats(
      gif: nil, mediumgif: nil, tinygif: nil, nanogif: nil,
      mp4: nil, loopedmp4: format("loopedmp4", width: 498), tinymp4: nil, nanomp4: nil,
      webm: nil, tinywebm: nil, nanowebm: nil, webp: nil, gifpreview: nil, tinygifpreview: nil, nanogifpreview: nil
    ))
    #expect(GifVideoView.videoURL(for: loopedOnly, rendition: .tile(pixelWidth: 300))?.lastPathComponent == "loopedmp4.mp4")
  }

  @Test("Tiles show the small poster and full views the full-size preview")
  func posterMatchesRendition() {
    let gif = tenorGif(formats: TenorMediaFormats(
      gif: nil, mediumgif: nil, tinygif: nil, nanogif: nil,
      mp4: format("mp4", width: 498), loopedmp4: nil, tinymp4: nil, nanomp4: nil,
      webm: nil, tinywebm: nil, nanowebm: nil, webp: nil,
      gifpreview: format("gifpreview", width: 498, ext: "png"),
      tinygifpreview: format("tinygifpreview", width: 220, ext: "png"),
      nanogifpreview: format("nanogifpreview", width: 90, ext: "png")
    ))

    #expect(GifVideoView.posterURL(for: gif, rendition: .tile(pixelWidth: 300))?.lastPathComponent == "tinygifpreview.png")
    #expect(GifVideoView.posterURL(for: gif, rendition: .full)?.lastPathComponent == "gifpreview.png")
  }

  // MARK: - Link-card thumbnails

  private func linkCard(_ url: String, image: String) -> URLCardResponse {
    URLCardResponse(error: "", likelyType: "html", url: url, title: "Card", description: "", image: image)
  }

  @Test("A failed link-card thumbnail upload is dropped, so the next request tries again")
  func failedThumbnailUploadIsRetried() async throws {
    let model = await makeViewModel()
    let url = "https://example.com/article"
    // Nothing listens on port 1, so the thumbnail download fails at once.
    let card = linkCard(url, image: "http://127.0.0.1:1/thumb.png")
    model.urlCards[url] = card
    model.selectedEmbedURL = url

    let first = try #require(model.thumbnailUploadTasks[model.thumbnailCacheKey(for: card.resolvedURL)])
    let blob = await first.value
    #expect(blob == nil)
    #expect(model.thumbnailUploadTasks.isEmpty)
    #expect(model.thumbnailCache[model.thumbnailCacheKey(for: card.resolvedURL)] == nil)

    model.preUploadThumbnails()
    let second = try #require(model.thumbnailUploadTasks[model.thumbnailCacheKey(for: card.resolvedURL)])
    _ = await second.value
    #expect(model.thumbnailUploadTasks.isEmpty)
  }

  @Test("Only the selected link card's thumbnail uploads, and clearing the composer cancels it")
  func onlySelectedCardThumbnailUploads() async throws {
    let model = await makeViewModel()
    let selected = linkCard("https://example.com/a", image: "http://127.0.0.1:1/a.png")
    let other = linkCard("https://example.com/b", image: "http://127.0.0.1:1/b.png")
    model.urlCards = [selected.url: selected, other.url: other]
    #expect(model.thumbnailUploadTasks.isEmpty)

    model.selectedEmbedURL = selected.url

    #expect(Set(model.thumbnailUploadTasks.keys) == [model.thumbnailCacheKey(for: selected.resolvedURL)])
    model.clearAll()
    #expect(model.thumbnailUploadTasks.isEmpty)
  }

  @Test("Link-card thumbnails are labelled by their bytes when the server doesn't name an image type")
  func thumbnailUploadMIMEType() {
    let webp = Data([0x52, 0x49, 0x46, 0x46, 0x10, 0, 0, 0, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x20])
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let type = PostComposerViewModel.thumbnailUploadMIMEType(declared:data:reencoded:)

    #expect(type("application/octet-stream", webp, false) == "image/webp")
    #expect(type(nil, png, false) == "image/png")
    #expect(type("Image/PNG", png, false) == "image/png")
    #expect(type("image/webp", webp, false) == "image/webp")
    // Bytes re-encoded to fit the blob limit are JPEG, whatever the server said.
    #expect(type("image/png", png, true) == "image/jpeg")
  }
}
