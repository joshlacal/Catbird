import Testing
import SwiftUI
import UIKit
import Petrel
@testable import Catbird

@MainActor
private func makeCapturedMediaTestAppState() async -> AppState {
  let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
  return AppState(userDID: "did:plc:test0000000000000000000001", client: client)
}

@Suite("Captured Media Ingest Tests")
struct CapturedMediaIngestTests {
  @MainActor
  @Test("Ingesting a captured photo adds a loading image item and hydrates its preview off MainActor")
  func ingestCapturedPhotoAddsImage() async throws {
    let appState = await makeCapturedMediaTestAppState()
    let viewModel = PostComposerViewModel(appState: appState)
    let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { context in
      UIColor.red.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    let data = try #require(image.jpegData(compressionQuality: 0.9))

    viewModel.ingestCapturedPhoto(data)

    #expect(viewModel.mediaItems.count == 1)
    #expect(viewModel.mediaItems.first?.rawData == data)
    #expect(viewModel.mediaItems.first?.isLoading == true)
    #expect(viewModel.videoItem == nil)

    for _ in 0..<50 where viewModel.mediaItems.first?.isLoading == true {
      try await Task.sleep(for: .milliseconds(50))
    }

    #expect(viewModel.mediaItems.first?.isLoading == false)
    #expect(viewModel.mediaItems.first?.image != nil)
  }

  @MainActor
  @Test("Removing a captured photo before preparation completes cancels cleanly")
  func removingCapturedPhotoDuringPreparationCancelsCleanly() async throws {
    let appState = await makeCapturedMediaTestAppState()
    let viewModel = PostComposerViewModel(appState: appState)
    let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { context in
      UIColor.green.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    }
    let data = try #require(image.jpegData(compressionQuality: 0.9))

    viewModel.ingestCapturedPhoto(data)
    let capturedID = try #require(viewModel.mediaItems.first?.id)
    viewModel.removeMediaItem(withId: capturedID)
    try await Task.sleep(for: .milliseconds(100))

    #expect(viewModel.mediaItems.isEmpty)
  }

  @MainActor
  @Test("Ingesting a captured photo respects the image limit")
  func ingestCapturedPhotoRespectsLimit() async throws {
    let appState = await makeCapturedMediaTestAppState()
    let viewModel = PostComposerViewModel(appState: appState)
    let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { context in
      UIColor.blue.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    let data = try #require(image.jpegData(compressionQuality: 0.9))

    for _ in 0..<(viewModel.maxImagesAllowed + 2) {
      viewModel.ingestCapturedPhoto(data)
    }

    #expect(viewModel.mediaItems.count == viewModel.maxImagesAllowed)
  }

  @Test("Captured video media uses its managed URL without eager movie data")
  func capturedVideoUsesURLWithoutEagerData() {
    let url = URL(fileURLWithPath: "/managed/SharedDrafts/CapturedMedia/video.mov")

    let item = PostComposerViewModel.MediaItem.capturedVideo(url: url)

    #expect(item.rawVideoURL == url)
    #expect(item.videoData == nil)
  }
}
