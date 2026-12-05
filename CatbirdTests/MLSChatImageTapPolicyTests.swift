import Testing
@testable import Catbird

@Suite("Chat image tap opens the full-screen viewer")
struct MLSChatImageTapPolicyTests {
  @Test("A loaded image with no sensitive cover opens the viewer")
  func loadedImageOpens() {
    #expect(MLSChatImageTapPolicy.opensViewer(display: .loaded, cover: .none))
  }

  @Test(
    "A placeholder, an expired image or a failed load never opens the viewer",
    arguments: [
      MLSChatImageTapPolicy.Display.placeholder,
      .expired,
      .failed,
    ]
  )
  func unloadedImageDoesNotOpen(display: MLSChatImageTapPolicy.Display) {
    #expect(!MLSChatImageTapPolicy.opensViewer(display: display, cover: .none))
    #expect(!MLSChatImageTapPolicy.opensViewer(display: display, cover: .blurred(revealed: true)))
  }

  @Test("A sensitive image opens the viewer only after it is shown")
  func sensitiveImageOpensOnlyWhenRevealed() {
    #expect(!MLSChatImageTapPolicy.opensViewer(display: .loaded, cover: .blurred(revealed: false)))
    #expect(!MLSChatImageTapPolicy.opensViewer(display: .loaded, cover: .described(revealed: false)))
    #expect(MLSChatImageTapPolicy.opensViewer(display: .loaded, cover: .blurred(revealed: true)))
    #expect(MLSChatImageTapPolicy.opensViewer(display: .loaded, cover: .described(revealed: true)))
  }
}
