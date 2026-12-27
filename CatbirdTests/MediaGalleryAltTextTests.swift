import Foundation
import Testing

@testable import Catbird

@Suite("Composer gallery alt text")
@MainActor
struct MediaGalleryAltTextTests {
  @Test("A selected photo without a description never shows a different photo's text")
  func blankSelectionHidesCaption() {
    var described = PostComposerViewModel.MediaItem()
    described.altText = "Heron at the pond"
    var selected = PostComposerViewModel.MediaItem()
    for blank in ["", " \t\n"] {
      selected.altText = blank
      let items = [described, selected]
      #expect(MediaGalleryView.activeAltTextItem(in: items, selectedID: selected.id) == nil)
    }
  }

  @Test("Selection follows the photo through reordering, edits and removal")
  func selectionFollowsIdentity() {
    var first = PostComposerViewModel.MediaItem()
    first.altText = "Heron at the pond"
    var second = PostComposerViewModel.MediaItem()
    second.altText = "Finch on a branch"
    let selectedID = second.id
    #expect(MediaGalleryView.activeAltTextItem(in: [first, second], selectedID: selectedID)?.id == second.id)
    second.altText = "Goldfinch on a branch"
    #expect(MediaGalleryView.activeAltTextItem(in: [second, first], selectedID: selectedID)?.altText == second.altText)
    second.altText = ""
    #expect(MediaGalleryView.activeAltTextItem(in: [second, first], selectedID: selectedID) == nil)
    #expect(MediaGalleryView.activeAltTextItem(in: [first], selectedID: selectedID) == nil)
    #expect(MediaGalleryView.activeAltTextItem(in: [second, first], selectedID: nil)?.id == first.id)
  }
}
