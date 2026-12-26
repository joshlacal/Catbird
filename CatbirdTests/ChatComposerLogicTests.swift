import CoreGraphics
import Testing
@testable import Catbird

/// Pure logic behind the shared chat composer: what each chat kind offers,
/// when the character counter shows, and how the control row lines up.
@Suite("Chat composer logic")
struct ChatComposerLogicTests {
  // MARK: - Capabilities

  @Test("Bluesky DMs offer only post sharing and replies")
  func blueskyCapabilities() {
    let caps = ChatComposerCapabilities.bluesky(characterLimit: 1000)
    #expect(caps.attachments == [.post])
    #expect(!caps.allowsVoice)
    #expect(!caps.allowsEdit)
    #expect(caps.allowsReply)
    #expect(!caps.allowsImages)
    #expect(caps.characterLimit == 1000)
  }

  @Test("Encrypted chats offer images, GIFs, posts, voice, edit, and replies")
  func encryptedCapabilities() {
    let caps = ChatComposerCapabilities.encrypted
    #expect(caps.attachments == [.photo, .bluemoji, .gif, .post])
    #expect(caps.allowsVoice)
    #expect(caps.allowsEdit)
    #expect(caps.allowsReply)
    #expect(caps.allowsImages)
    #expect(caps.characterLimit == nil)
  }

  @Test("Every attachment kind names itself; only menu kinds have a menu title")
  func attachmentKindLabels() {
    for kind in ChatComposerAttachmentKind.allCases {
      #expect(!kind.title.isEmpty)
      #expect(!kind.systemImage.isEmpty)
    }
    #expect(ChatComposerAttachmentKind.voice.menuTitle == nil)
    #expect(ChatComposerAttachmentKind.post.title != ChatComposerAttachmentKind.photo.title)
  }

  // MARK: - Character Budget

  @Test("The counter appears in the last 100 graphemes and flags overflow")
  func characterBudget() {
    let quiet = ChatComposerCharacterBudget(text: String(repeating: "a", count: 900), limit: 1000)
    #expect(!quiet.showsCounter)
    #expect(!quiet.isOverLimit)

    let near = ChatComposerCharacterBudget(text: String(repeating: "a", count: 901), limit: 1000)
    #expect(near.showsCounter)
    #expect(!near.isOverLimit)

    let over = ChatComposerCharacterBudget(text: String(repeating: "a", count: 1001), limit: 1000)
    #expect(over.showsCounter)
    #expect(over.isOverLimit)
  }

  @Test("The budget counts trimmed graphemes, not UTF-16 units")
  func characterBudgetCountsGraphemes() {
    let budget = ChatComposerCharacterBudget(text: "  👩‍👩‍👧‍👦é\n", limit: 1000)
    #expect(budget.length == 2)
  }

  @Test("Without a limit there is never a counter")
  func characterBudgetWithoutLimit() {
    let budget = ChatComposerCharacterBudget(text: String(repeating: "a", count: 5000), limit: nil)
    #expect(!budget.showsCounter)
    #expect(!budget.isOverLimit)
  }

  // MARK: - Control Alignment

  @Test("Controls centre on a single text line and never go below the text")
  func controlBottomInset() {
    #expect(ChatComposerEditorMetrics.controlBottomInset(singleLineHeight: 36, controlSize: 32) == 2)
    #expect(ChatComposerEditorMetrics.controlBottomInset(singleLineHeight: 60, controlSize: 32) == 14)
    #expect(ChatComposerEditorMetrics.controlBottomInset(singleLineHeight: 28, controlSize: 32) == 0)
  }
}

/// The hold-to-record gesture locks to one axis, so diagonal drift can lock or
/// cancel, never both.
@Suite("Chat composer voice gesture")
struct ChatComposerVoiceGestureTests {
  @Test("Small movements keep recording without choosing an axis")
  func smallMovementTracks() {
    var gesture = ChatComposerVoiceGesture()
    #expect(gesture.update(translation: CGPoint(x: -5, y: -5)) == .tracking(cancelOffset: 0, cancelProgress: 0))
    #expect(gesture.axis == .undecided)
  }

  @Test("Sliding up past the lock distance locks the recording")
  func slideUpLocks() {
    var gesture = ChatComposerVoiceGesture()
    _ = gesture.update(translation: CGPoint(x: 0, y: -20))
    #expect(gesture.axis == .vertical)
    #expect(gesture.update(translation: CGPoint(x: -200, y: -61)) == .lock)
    #expect(gesture.isFinished)
  }

  @Test("Sliding left reports progress, then cancels past the cancel distance")
  func slideLeftCancels() {
    var gesture = ChatComposerVoiceGesture()
    #expect(gesture.update(translation: CGPoint(x: -40, y: 0)) == .tracking(cancelOffset: -40, cancelProgress: 0.5))
    #expect(gesture.axis == .horizontal)
    #expect(gesture.update(translation: CGPoint(x: -81, y: -200)) == .cancel)
    #expect(gesture.isFinished)
  }

  @Test("Once vertical, horizontal travel cannot cancel")
  func verticalAxisIgnoresCancel() {
    var gesture = ChatComposerVoiceGesture()
    _ = gesture.update(translation: CGPoint(x: -5, y: -15))
    #expect(gesture.update(translation: CGPoint(x: -300, y: -30)) == .tracking(cancelOffset: 0, cancelProgress: 0))
  }

  @Test("Rightward travel never counts toward cancel")
  func rightwardDoesNotCancel() {
    var gesture = ChatComposerVoiceGesture()
    #expect(gesture.update(translation: CGPoint(x: 200, y: 0)) == .tracking(cancelOffset: 0, cancelProgress: 0))
  }

  @Test("A finished gesture reports nothing further")
  func finishedGestureIsInert() {
    var gesture = ChatComposerVoiceGesture()
    _ = gesture.update(translation: CGPoint(x: -100, y: 0))
    #expect(gesture.update(translation: CGPoint(x: 0, y: -100)) == .tracking(cancelOffset: 0, cancelProgress: 0))
  }
}

/// Drafts live in memory per account and conversation, and leave with the account.
@Suite("Chat composer draft store")
@MainActor
struct ChatComposerDraftStoreTests {
  private let alice = ChatComposerDraftKey(accountDID: "did:plc:alice", conversationID: "convo-1")
  private let aliceOther = ChatComposerDraftKey(accountDID: "did:plc:alice", conversationID: "convo-2")
  private let bob = ChatComposerDraftKey(accountDID: "did:plc:bob", conversationID: "convo-1")

  @Test("Drafts are kept per account and conversation")
  func keepsDraftsSeparately() {
    let store = ChatComposerDraftStore()
    store.save("hello", for: alice)
    store.save("other", for: bob)
    #expect(store.text(for: alice) == "hello")
    #expect(store.text(for: bob) == "other")
    #expect(store.text(for: aliceOther) == nil)
  }

  @Test("Whitespace-only text removes the draft")
  func whitespaceClears() {
    let store = ChatComposerDraftStore()
    store.save("hello", for: alice)
    store.save("  \n ", for: alice)
    #expect(store.text(for: alice) == nil)
    #expect(store.isEmpty)
  }

  @Test("Keys without an account or conversation are ignored")
  func ignoresIncompleteKeys() {
    let store = ChatComposerDraftStore()
    store.save("x", for: ChatComposerDraftKey(accountDID: "", conversationID: "c"))
    store.save("x", for: ChatComposerDraftKey(accountDID: "did:plc:a", conversationID: ""))
    #expect(store.isEmpty)
  }

  @Test("Clearing one key leaves the others")
  func clearOne() {
    let store = ChatComposerDraftStore()
    store.save("a", for: alice)
    store.save("b", for: aliceOther)
    store.clear(alice)
    #expect(store.text(for: alice) == nil)
    #expect(store.text(for: aliceOther) == "b")
  }

  @Test("A stored draft fills an empty field")
  func restoresIntoEmptyField() {
    let action = ChatComposerDraftRestore.action(composerText: " ", storedDraft: "A", hasPendingPrefill: false)
    #expect(action == .restore("A"))
  }

  @Test("A waiting handoff wins over the stored draft")
  func handoffWinsOverStoredDraft() {
    let waiting = ChatComposerDraftRestore.action(composerText: "", storedDraft: "A", hasPendingPrefill: true)
    #expect(waiting == .leave)
    let alreadyFilled = ChatComposerDraftRestore.action(composerText: "B", storedDraft: "A", hasPendingPrefill: false)
    #expect(alreadyFilled == .adopt("B"))
  }

  @Test("A field that already shows the stored draft is left alone")
  func matchingFieldIsLeft() {
    let action = ChatComposerDraftRestore.action(composerText: "A", storedDraft: "A", hasPendingPrefill: false)
    #expect(action == .leave)
    let nothing = ChatComposerDraftRestore.action(composerText: "", storedDraft: nil, hasPendingPrefill: false)
    #expect(nothing == .leave)
  }

  @Test("Removing an account drops only that account's drafts")
  func removeAccount() {
    let store = ChatComposerDraftStore()
    store.save("a", for: alice)
    store.save("b", for: aliceOther)
    store.save("c", for: bob)
    store.removeAll(accountDID: "did:plc:alice")
    #expect(store.text(for: alice) == nil)
    #expect(store.text(for: aliceOther) == nil)
    #expect(store.text(for: bob) == "c")
  }
}

#if os(iOS)
import UIKit

/// Hardware Return sends only without modifiers; Shift-Return inserts a newline.
@Suite("Chat composer hardware Return")
@MainActor
struct ChatComposerHardwareReturnTests {
  @Test("Plain Return, Caps Lock and keypad Enter send")
  func plainReturnSends() {
    #expect(ChatComposerTextView.isPlainReturn([]))
    #expect(ChatComposerTextView.isPlainReturn([.alphaShift]))
    #expect(ChatComposerTextView.isPlainReturn([.numericPad]))
  }

  @Test("Modified Return does not send", arguments: [
    UIKeyModifierFlags.shift, .alternate, .command, .control
  ])
  func modifiedReturnDoesNotSend(flag: UIKeyModifierFlags) {
    #expect(!ChatComposerTextView.isPlainReturn(flag))
  }

  @Test("A paste is an image only when the pasteboard has an image and no text")
  func pasteChoosesTextOverImage() {
    #expect(ChatComposerTextView.pastesAsImage(acceptsImages: true, hasImages: true, hasStrings: false))
    #expect(!ChatComposerTextView.pastesAsImage(acceptsImages: true, hasImages: true, hasStrings: true))
    #expect(!ChatComposerTextView.pastesAsImage(acceptsImages: false, hasImages: true, hasStrings: false))
    #expect(!ChatComposerTextView.pastesAsImage(acceptsImages: true, hasImages: false, hasStrings: false))
  }
}
#endif
