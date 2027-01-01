import CatbirdMLSCore
import Foundation
import Petrel
import SwiftUI
import Testing
#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#elseif os(macOS)
import AppKit
#endif
@testable import Catbird

@Suite("Sensitive clipboard and invite preview cache", .serialized)
@MainActor
struct SensitiveClipboardAndInviteCacheTests {

  private static let sampleInviteURL =
    "https://catbird.blue/join#pGFpUBEREREiIkMzhERVVVVVVVVha1ggAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9hc3gZZGlkOndlYjpjaGF0LmNhdGJpcmQuYmx1ZWF2AQ"

  private func makeSamplePreview() -> InviteLinkPreviewInfo {
    InviteLinkPreviewInfo(
      inviteLinkId: "11111111-2222-4333-8444-555555555555",
      sequencerDid: "did:web:chat.catbird.blue",
      active: true,
      inactiveReason: nil,
      mode: .open,
      conversationId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      title: "Encrypted Group",
      description: nil,
      inviterHandle: nil,
      memberCount: 3,
      expiresAt: nil,
      restrictedByAllowlist: false
    )
  }

  private func makeBlueskyMessageView(id: String, text: String) throws -> ChatBskyConvoDefs.MessageView {
    ChatBskyConvoDefs.MessageView(
      id: id,
      rev: "rev1",
      text: text,
      facets: nil,
      embed: nil,
      reactions: nil,
      replyTo: nil,
      sender: ChatBskyConvoDefs.MessageViewSender(did: try DID(didString: "did:plc:peer")),
      sentAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
    )
  }

  // MARK: - PlatformApplication.copySensitiveToClipboard

  #if os(iOS)
  @Test("iOS copySensitiveToClipboard sets localOnly and expirationDate options")
  func iosCopySensitiveSetsLocalOnlyAndExpiry() throws {
    var capturedItems: [[String: Any]]?
    var capturedOptions: [UIPasteboard.OptionsKey: Any]?
    PlatformApplication.sensitivePasteboardWriterForTesting = { items, options in
      capturedItems = items
      capturedOptions = options
    }
    defer { PlatformApplication.sensitivePasteboardWriterForTesting = nil }

    let before = Date()
    PlatformApplication.copySensitiveToClipboard("secret-recovery-code", expiry: 90)
    let after = Date()

    #expect(capturedItems?.count == 1)
    #expect(capturedItems?.first?[UTType.utf8PlainText.identifier] as? String == "secret-recovery-code")
    #expect(capturedOptions?[.localOnly] as? Bool == true)
    let expirationDate = try #require(capturedOptions?[.expirationDate] as? Date)
    #expect(expirationDate >= before.addingTimeInterval(89))
    #expect(expirationDate <= after.addingTimeInterval(91))
  }

  @Test("BackupClipboard.copy delegates to copySensitiveToClipboard with default expiry")
  func backupClipboardDelegatesToSensitiveCopy() throws {
    var capturedItems: [[String: Any]]?
    var capturedOptions: [UIPasteboard.OptionsKey: Any]?
    PlatformApplication.sensitivePasteboardWriterForTesting = { items, options in
      capturedItems = items
      capturedOptions = options
    }
    defer { PlatformApplication.sensitivePasteboardWriterForTesting = nil }

    let before = Date()
    BackupClipboard.copy("ABCD-EFGH-1234-5678")
    let after = Date()

    #expect(capturedItems?.first?[UTType.utf8PlainText.identifier] as? String == "ABCD-EFGH-1234-5678")
    #expect(capturedOptions?[.localOnly] as? Bool == true)
    let expirationDate = try #require(capturedOptions?[.expirationDate] as? Date)
    #expect(expirationDate >= before.addingTimeInterval(BackupClipboard.expiry - 1))
    #expect(expirationDate <= after.addingTimeInterval(BackupClipboard.expiry + 1))
  }

    private func makeHostedController<DataSource: UnifiedChatDataSource>(
      dataSource: DataSource,
      appState: AppState
    ) -> (ChatCollectionViewController<DataSource>, UIWindow) {
      let controller = ChatCollectionViewController(
        dataSource: dataSource,
        navigationPath: .constant(CatbirdNavigationPath()),
        appState: appState,
        sceneContext: SceneNavigationContext(appState: appState, sceneID: UUID())
      )
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.rootViewController = controller
      window.makeKeyAndVisible()
      controller.loadViewIfNeeded()
      return (controller, window)
    }

    @Test("iOS UnifiedChat message copy delegates to copySensitiveToClipboard")
    func iosUnifiedChatMessageCopyUsesSensitiveClipboard() async throws {
      var capturedItems: [[String: Any]]?
      var capturedOptions: [UIPasteboard.OptionsKey: Any]?
      PlatformApplication.sensitivePasteboardWriterForTesting = { items, options in
        capturedItems = items
        capturedOptions = options
      }
      defer { PlatformApplication.sensitivePasteboardWriterForTesting = nil }

      let userDID = "did:plc:sensitivecopytest"
      let baseURL = try #require(URL(string: "https://example.com"))
      let client = await ATProtoClient(baseURL: baseURL)
      let appState = AppState(userDID: userDID, client: client)
      let source = MLSConversationDataSource(
        conversationId: "550e8400-e29b-41d4-a716-446655440000",
        currentUserDID: userDID,
        appState: nil
      )
      let message = MLSMessageAdapter(
        id: "msg-sensitive-copy",
        text: "Top secret MLS message",
        senderDID: "did:plc:peer",
        currentUserDID: userDID,
        sentAt: Date(timeIntervalSince1970: 1_700_000_000),
        isSystemMessage: false,
        sendState: .sent
      )
      source.ingestConfirmedMessageForTesting(message)

      let (controller, window) = makeHostedController(dataSource: source, appState: appState)
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      let before = Date()
      #expect(source.copiesMessageTextAsSensitive == true)
      controller.performMessageMenuActionForTesting(.copy, messageID: message.diffableID)
      let after = Date()

      #expect(capturedItems?.count == 1)
      #expect(capturedItems?.first?[UTType.utf8PlainText.identifier] as? String == "Top secret MLS message")
      #expect(capturedOptions?[.localOnly] as? Bool == true)
      let expirationDate = try #require(capturedOptions?[.expirationDate] as? Date)
      #expect(expirationDate >= before.addingTimeInterval(119))
      #expect(expirationDate <= after.addingTimeInterval(121))
    }

    @Test("iOS Bluesky UnifiedChat message copy uses ordinary clipboard without expiry or sensitivity")
    func iosBlueskyUnifiedChatMessageCopyUsesOrdinaryClipboard() async throws {
      var sensitiveWriteCalled = false
      PlatformApplication.sensitivePasteboardWriterForTesting = { _, _ in
        sensitiveWriteCalled = true
      }
      defer { PlatformApplication.sensitivePasteboardWriterForTesting = nil }

      let previousPasteboard = UIPasteboard.general.string
      defer { UIPasteboard.general.string = previousPasteboard }
      UIPasteboard.general.string = ""

      let userDID = "did:plc:ordinarycopytest"
      let baseURL = try #require(URL(string: "https://example.com"))
      let client = await ATProtoClient(baseURL: baseURL)
      let appState = AppState(userDID: userDID, client: client)
      let messageView = try makeBlueskyMessageView(id: "msg-bluesky-copy", text: "Regular Bluesky DM message")
      let manager = ChatManager(
        client: client,
        messagePageLoader: { _, _ in
          (200, .init(cursor: nil, messages: [.chatBskyConvoDefsMessageView(messageView)]))
        }
      )
      defer { manager.stopAllPolling() }
      let source = BlueskyConversationDataSource(
        chatManager: manager,
        convoID: "convo-bluesky-copy",
        currentUserDID: userDID
      )
      await source.loadMessages()
      #expect(source.copiesMessageTextAsSensitive == false)

      let (controller, window) = makeHostedController(dataSource: source, appState: appState)
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      controller.performMessageMenuActionForTesting(.copy, messageID: messageView.id)

      #expect(sensitiveWriteCalled == false)
      #expect(UIPasteboard.general.string == "Regular Bluesky DM message")
    }
  #elseif os(macOS)
  @Test("macOS copySensitiveToClipboard sets TransientType and ConcealedType and clears after expiry when unchanged")
  func macOSCopySensitiveMarksAndExpiresWhenUnchanged() async throws {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    PlatformApplication.copySensitiveToClipboard("secret-recovery-code", expiry: 0.15, pasteboard: pasteboard)

    #expect(pasteboard.string(forType: .string) == "secret-recovery-code")
    let item = try #require(pasteboard.pasteboardItems?.first)
    #expect(item.types.contains(.string))
    #expect(item.types.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))
    #expect(item.types.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")))

    try await Task.sleep(for: .milliseconds(350))
    #expect(pasteboard.string(forType: .string) == nil)
  }

  @Test("macOS copySensitiveToClipboard does not clear pasteboard if changeCount advances before expiry")
  func macOSCopySensitivePreservesLaterCopy() async throws {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    PlatformApplication.copySensitiveToClipboard("secret-recovery-code", expiry: 0.15, pasteboard: pasteboard)
    #expect(pasteboard.string(forType: .string) == "secret-recovery-code")

    pasteboard.clearContents()
    pasteboard.setString("unrelated-user-copy", forType: .string)

    try await Task.sleep(for: .milliseconds(350))
    #expect(pasteboard.string(forType: .string) == "unrelated-user-copy")
  }

    @Test("macOS UnifiedChat message copy delegates to copySensitiveToClipboard")
    func macOSUnifiedChatMessageCopyUsesSensitiveClipboard() async throws {
      let pasteboard = NSPasteboard.withUniqueName()
      defer { pasteboard.releaseGlobally() }

      PlatformApplication.sensitivePasteboardForTesting = pasteboard
      PlatformApplication.sensitivePasteboardExpiryForTesting = 0.15
      defer {
        PlatformApplication.sensitivePasteboardForTesting = nil
        PlatformApplication.sensitivePasteboardExpiryForTesting = nil
      }

      let userDID = "did:plc:sensitivecopytest"
      let source = MLSConversationDataSource(
        conversationId: "550e8400-e29b-41d4-a716-446655440000",
        currentUserDID: userDID,
        appState: nil
      )
      let message = MLSMessageAdapter(
        id: "msg-sensitive-copy-mac",
        text: "Top secret macOS MLS message",
        senderDID: "did:plc:peer",
        currentUserDID: userDID,
        sentAt: Date(timeIntervalSince1970: 1_700_000_000),
        isSystemMessage: false,
        sendState: .sent
      )
      let view = ChatListView(
        dataSource: source,
        navigationPath: .constant(CatbirdNavigationPath())
      )

      #expect(source.copiesMessageTextAsSensitive == true)
      view.performMenuActionForTesting(.copy, for: message)

      #expect(pasteboard.string(forType: .string) == "Top secret macOS MLS message")
      let item = try #require(pasteboard.pasteboardItems?.first)
      #expect(item.types.contains(.string))
      #expect(item.types.contains(PlatformApplication.transientPasteboardType))
      #expect(item.types.contains(PlatformApplication.concealedPasteboardType))

      try await Task.sleep(for: .milliseconds(350))
      #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test("macOS Bluesky UnifiedChat message copy uses ordinary clipboard without expiry or sensitivity")
    func macOSBlueskyUnifiedChatMessageCopyUsesOrdinaryClipboard() async throws {
      let standardPasteboard = NSPasteboard.withUniqueName()
      let sensitivePasteboard = NSPasteboard.withUniqueName()
      defer {
        standardPasteboard.releaseGlobally()
        sensitivePasteboard.releaseGlobally()
      }

      PlatformApplication.standardPasteboardForTesting = standardPasteboard
      PlatformApplication.sensitivePasteboardForTesting = sensitivePasteboard
      PlatformApplication.sensitivePasteboardExpiryForTesting = 0.15
      defer {
        PlatformApplication.standardPasteboardForTesting = nil
        PlatformApplication.sensitivePasteboardForTesting = nil
        PlatformApplication.sensitivePasteboardExpiryForTesting = nil
      }

      let userDID = "did:plc:ordinarycopytest"
      let baseURL = try #require(URL(string: "https://example.com"))
      let client = await ATProtoClient(baseURL: baseURL)
      let manager = ChatManager(client: client)
      defer { manager.stopAllPolling() }
      let source = BlueskyConversationDataSource(
        chatManager: manager,
        convoID: "convo-bluesky-copy-mac",
        currentUserDID: userDID
      )
      let messageView = try makeBlueskyMessageView(
        id: "msg-bluesky-copy-mac",
        text: "Regular macOS Bluesky DM message"
      )
      let message = BlueskyMessageAdapter(messageView: messageView, currentUserDID: userDID)
      let view = ChatListView(
        dataSource: source,
        navigationPath: .constant(CatbirdNavigationPath())
      )

      #expect(source.copiesMessageTextAsSensitive == false)
      view.performMenuActionForTesting(.copy, for: message)

      #expect(sensitivePasteboard.string(forType: .string) == nil)
      #expect(standardPasteboard.string(forType: .string) == "Regular macOS Bluesky DM message")
      let item = try #require(standardPasteboard.pasteboardItems?.first)
      #expect(item.types.contains(.string))
      #expect(!item.types.contains(PlatformApplication.transientPasteboardType))
      #expect(!item.types.contains(PlatformApplication.concealedPasteboardType))

      try await Task.sleep(for: .milliseconds(350))
      #expect(standardPasteboard.string(forType: .string) == "Regular macOS Bluesky DM message")
    }
  #endif

  // MARK: - MLSInviteLinkPreviewCache Logout & Retirement Invalidation

  @Test("AppStateManager.logout invalidates MLSInviteLinkPreviewCache.shared")
  func logoutInvalidatesInvitePreviewCache() async {
    let preview = makeSamplePreview()
    await MLSInviteLinkPreviewCache.shared.store(preview, for: Self.sampleInviteURL)
    #expect(await MLSInviteLinkPreviewCache.shared.cachedPreview(for: Self.sampleInviteURL) == preview)

    let manager = AppStateManager.isolatedForTesting()
    await manager.logout(isManual: true)

    #expect(await MLSInviteLinkPreviewCache.shared.cachedPreview(for: Self.sampleInviteURL) == nil)
  }

  @Test("AppStateManager.retireSessionEndedAccount invalidates MLSInviteLinkPreviewCache.shared")
  func retireSessionEndedAccountInvalidatesInvitePreviewCache() async {
    let preview = makeSamplePreview()
    await MLSInviteLinkPreviewCache.shared.store(preview, for: Self.sampleInviteURL)
    #expect(await MLSInviteLinkPreviewCache.shared.cachedPreview(for: Self.sampleInviteURL) == preview)

    let manager = AppStateManager.isolatedForTesting()
    await manager.retireSessionEndedAccountForTesting("did:plc:retiredsessiontest000000")

    #expect(await MLSInviteLinkPreviewCache.shared.cachedPreview(for: Self.sampleInviteURL) == nil)
  }
}
