import CatbirdMLSCore
import Foundation
import Testing
#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#elseif os(macOS)
import AppKit
#endif
@testable import Catbird

/// Parent of the sensitive clipboard and UnifiedChat copy suites. Serialized so their tests
/// never interleave on shared pasteboard test hooks or `UIPasteboard.general`.
@MainActor
@Suite("Sensitive clipboard", .serialized)
enum SensitiveClipboardTestSuite {}

extension SensitiveClipboardTestSuite {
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
    #elseif os(macOS)
      @Test(
        "macOS copySensitiveToClipboard sets TransientType and ConcealedType and clears after expiry when unchanged"
      )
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
}
