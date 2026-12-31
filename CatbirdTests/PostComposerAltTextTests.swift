import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Composer alt text")
@MainActor
struct PostComposerAltTextTests {
  private func makeEditor() async -> PostComposerViewModel {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let state = AppState(userDID: "did:plc:alttextcomposer", client: client)
    return PostComposerViewModel(appState: state)
  }

  @Test("PostComposer alt text accepts up to 2,000 characters for images and video and caps longer input")
  func altTextLimitForImagesAndVideo() async {
    let viewModel = await makeEditor()

    #expect(PostComposerViewModel.maxAltTextLength == 2000)
    #expect(viewModel.maxAltTextLength == 2000)

    let mediaItem = PostComposerViewModel.MediaItem()
    viewModel.mediaItems = [mediaItem]

    let longValidAlt = String(repeating: "a", count: 1500)
    viewModel.updateAltText(longValidAlt, for: mediaItem.id)
    #expect(viewModel.mediaItems[0].altText == longValidAlt)

    let maxValidAlt = String(repeating: "b", count: 2000)
    viewModel.updateAltText(maxValidAlt, for: mediaItem.id)
    #expect(viewModel.mediaItems[0].altText == maxValidAlt)
    #expect(viewModel.mediaItems[0].altText.count == 2000)

    let overLimitAlt = String(repeating: "c", count: 2050)
    let cappedOverLimitAlt = String(repeating: "c", count: 2000)
    viewModel.updateAltText(overLimitAlt, for: mediaItem.id)
    #expect(viewModel.mediaItems[0].altText == cappedOverLimitAlt)
    #expect(viewModel.mediaItems[0].altText.count == 2000)

    let videoItem = PostComposerViewModel.MediaItem()
    viewModel.videoItem = videoItem

    viewModel.updateAltText(longValidAlt, for: videoItem.id)
    #expect(viewModel.videoItem?.altText == longValidAlt)

    viewModel.updateAltText(maxValidAlt, for: videoItem.id)
    #expect(viewModel.videoItem?.altText == maxValidAlt)
    #expect(viewModel.videoItem?.altText.count == 2000)

    viewModel.updateAltText(overLimitAlt, for: videoItem.id)
    #expect(viewModel.videoItem?.altText == cappedOverLimitAlt)
    #expect(viewModel.videoItem?.altText.count == 2000)
  }
}
