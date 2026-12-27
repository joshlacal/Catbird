import Foundation

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

// MARK: - TileProtocolCapabilities

/// Declares which optional DASL Web Tiles host protocols are exposed in this context.
struct TileProtocolCapabilities: Equatable, Sendable {
  // periphery:ignore - read only through the synthesized Equatable conformance.
  var supportsData: Bool = false

  /// Standalone feed, thread, quote, and chat embed mode (`tp-data` returns HTTP 404).
  static let standalone = TileProtocolCapabilities(supportsData: false)
}

extension TileProtocolBridge {
  static func isAssistiveActivationRunning() -> Bool {
    #if os(iOS)
      return UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    #elseif os(macOS)
      return NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
    #else
      return false
    #endif
  }
}
