#if os(iOS)
import Testing
import UIKit
@testable import Catbird

@MainActor
@Suite("Composer draft around edit mode")
struct ChatComposerHostDraftTests {
  private let key = ChatComposerDraftKey(accountDID: "did:plc:me", conversationID: "convo-1")

  private func makeHost(store: ChatComposerDraftStore) -> (ChatComposerHost, UIView) {
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    return (ChatComposerHost(containerView: container, draftStore: store), container)
  }

  @Test("Leaving edit mode puts the displaced draft back")
  func draftReturnsAfterEditing() throws {
    let store = ChatComposerDraftStore()
    let (host, container) = makeHost(store: store)
    let fontManager = FontManager()
    var mirrored: String?
    var config = InlineComposerConfig(onSend: { _ in }, onAttachTapped: {})
    config.draftKey = key
    config.onTextChanged = { mirrored = $0 }
    store.save("half a thought", for: key)

    host.update(config: config, fontManager: fontManager)
    let composer = try #require(host.composer)
    #expect(composer.text == "half a thought")

    config.isEditMode = true
    config.editMessageText = "older message"
    host.update(config: config, fontManager: fontManager)
    #expect(composer.text == "older message")

    config.isEditMode = false
    config.editMessageText = nil
    host.update(config: config, fontManager: fontManager)
    #expect(composer.text == "half a thought")
    #expect(mirrored == "half a thought")
    #expect(store.text(for: key) == "half a thought")
    withExtendedLifetime(container) {}
  }

  @Test("Leaving edit mode with no draft leaves the field empty")
  func emptyWithoutDraft() throws {
    let store = ChatComposerDraftStore()
    let (host, container) = makeHost(store: store)
    let fontManager = FontManager()
    var config = InlineComposerConfig(onSend: { _ in }, onAttachTapped: {})
    config.draftKey = key
    config.isEditMode = true
    config.editMessageText = "older message"
    host.update(config: config, fontManager: fontManager)
    config.isEditMode = false
    config.editMessageText = nil
    host.update(config: config, fontManager: fontManager)
    #expect(try #require(host.composer).text.isEmpty)
    withExtendedLifetime(container) {}
  }
}
#endif
