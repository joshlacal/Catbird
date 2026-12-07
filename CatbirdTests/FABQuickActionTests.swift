import Testing
@testable import Catbird

@Suite("FAB Quick Action Tests")
struct FABQuickActionTests {
  @Test("Compose menu exposes exactly the four recovered actions in order")
  func recoveredActions() {
    #expect(FABQuickAction.allCases == [.newPost, .browseDrafts, .takePhoto, .recordVideo])
    #expect(FABQuickAction.allCases.map(\.title) == [
      "New Post",
      "Browse Drafts",
      "Take Photo",
      "Record Video",
    ])
    #expect(FABQuickAction.productionMenuActions == FABQuickAction.allCases)
  }

  @Test("Camera capture modes have stable distinct identities")
  func cameraModeIdentity() {
    #expect(CameraCaptureMode.photo.id != CameraCaptureMode.video.id)
  }

  @Test("FAB Ask Catbird menu hooks default to nil and gate on availability, account, and age")
  @MainActor
  func askCatbirdFABGatingAndDefaultInit() {
    let defaultFAB = FAB(
      composeAction: {},
      feedsAction: {},
      showFeedsButton: false,
      newPostAction: {},
      showDraftsAction: {},
      takePhotoAction: {},
      recordVideoAction: {}
    )
    #expect(defaultFAB.askCatbirdAction == nil)
    #expect(defaultFAB.askCatbirdFeedAction == nil)

    #expect(FAB.allowsAskCatbird(isAvailable: true, userDID: "did:plc:alice", allowsGeneralContent: true))
    #expect(!FAB.allowsAskCatbird(isAvailable: false, userDID: "did:plc:alice", allowsGeneralContent: true))
    #expect(!FAB.allowsAskCatbird(isAvailable: true, userDID: "", allowsGeneralContent: true))
    #expect(!FAB.allowsAskCatbird(isAvailable: true, userDID: "did:plc:alice", allowsGeneralContent: false))
  }
}
