#if os(macOS)
  import AppKit
  import Foundation

  extension PlatformApplication {
    #if DEBUG
      // periphery:ignore - used by SensitiveClipboardAndInviteCacheTests on macOS.
      static var sensitivePasteboardForTesting: NSPasteboard?
      // periphery:ignore - used by SensitiveClipboardAndInviteCacheTests on macOS.
      static var sensitivePasteboardExpiryForTesting: TimeInterval?
      // periphery:ignore - used by SensitiveClipboardAndInviteCacheTests on macOS.
      static var standardPasteboardForTesting: NSPasteboard?
    #endif

    static func standardPasteboardForCopy() -> NSPasteboard {
      #if DEBUG
        standardPasteboardForTesting ?? .general
      #else
        .general
      #endif
    }

    static func copySensitiveToDefaultPasteboard(_ text: String, expiry: TimeInterval) {
      #if DEBUG
        let pasteboard = sensitivePasteboardForTesting ?? .general
        let effectiveExpiry = sensitivePasteboardExpiryForTesting ?? expiry
        copySensitiveToClipboard(text, expiry: effectiveExpiry, pasteboard: pasteboard)
      #else
        copySensitiveToClipboard(text, expiry: expiry, pasteboard: .general)
      #endif
    }
  }
#endif
