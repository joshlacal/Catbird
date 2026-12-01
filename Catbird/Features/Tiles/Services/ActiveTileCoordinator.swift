import Foundation
import Observation

// MARK: - ActiveTileCoordinator

/// Scene-level coordinator ensuring at most one inline Web Tile WebView runs at a time.
@MainActor
@Observable
final class ActiveTileCoordinator {
  private(set) var activeInlineTileID: String?

  func activate(_ id: String) {
    activeInlineTileID = id
  }

  func deactivate(_ id: String) {
    guard activeInlineTileID == id else { return }
    activeInlineTileID = nil
  }

  func isActive(_ id: String) -> Bool {
    activeInlineTileID == id
  }

  func clear() {
    activeInlineTileID = nil
  }
}

// MARK: - TileEmbedActionPolicy

/// Resolved user-tap action for a Web Tile embed card.
enum TileEmbedAction: Equatable, Sendable {
  case openExternalBrowser(URL)
  case unavailableNotice
  case presentSheet
  case activateInline
}

/// Pure activation policy separating WebView preference and presentation mode from SwiftUI state.
enum TileEmbedActionPolicy {
  static func resolveAction(
    useWebViewEmbeds: Bool,
    presentationMode: TilePresentationMode,
    sourceURL: URL?
  ) -> TileEmbedAction {
    guard useWebViewEmbeds else {
      if let sourceURL {
        return .openExternalBrowser(sourceURL)
      }
      return .unavailableNotice
    }

    switch presentationMode {
    case .sheetOnly:
      return .presentSheet
    case .inlineWithSheetExpand:
      return .activateInline
    }
  }
}
