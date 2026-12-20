import CatbirdMLSCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Request

/// A tapped encrypted chat image, handed to whoever presents the full-screen viewer.
///
/// `thumbnail` is the decoded image already on screen, so the viewer opens at once;
/// `MLSFullscreenImageView` then swaps in the full-resolution original.
struct MLSChatImageViewerRequest {
  let thumbnail: PlatformImage
  let imageEmbed: MLSImageEmbed
  let conversationID: String?
  #if os(iOS)
  /// Resolves the live UIKit view backing the tapped chat image for a zoom transition.
  let zoomSource: NativeRowMediaZoomSource?

  init(
    thumbnail: PlatformImage,
    imageEmbed: MLSImageEmbed,
    conversationID: String?,
    zoomSource: NativeRowMediaZoomSource? = nil
  ) {
    self.thumbnail = thumbnail
    self.imageEmbed = imageEmbed
    self.conversationID = conversationID
    self.zoomSource = zoomSource
  }
  #else
  init(
    thumbnail: PlatformImage,
    imageEmbed: MLSImageEmbed,
    conversationID: String?
  ) {
    self.thumbnail = thumbnail
    self.imageEmbed = imageEmbed
    self.conversationID = conversationID
  }
  #endif
}

// MARK: - Tap Policy

/// When a chat image opens the full-screen viewer.
///
/// Only a decoded image that is visible opens it: a placeholder, a failed or expired
/// load, and a sensitive image still behind its cover never do. A failed load keeps
/// its own Tap to retry.
enum MLSChatImageTapPolicy {
  enum Display: Equatable {
    case placeholder
    case loaded
    case expired
    case failed
  }

  enum Cover: Equatable {
    /// No sensitive-content intervention applies.
    case none
    /// A blurred image with a Show button.
    case blurred(revealed: Bool)
    /// A description card that opens the sensitive-content sheet.
    case described(revealed: Bool)
  }

  static func opensViewer(display: Display, cover: Cover) -> Bool {
    guard display == .loaded else { return false }
    switch cover {
    case .none:
      return true
    case .blurred(let revealed), .described(let revealed):
      return revealed
    }
  }
}

// MARK: - Environment

extension EnvironmentValues {
  /// Presents a tapped chat image full screen from outside the message row.
  ///
  /// The iOS transcript hosts each row in a reusable `UIHostingConfiguration` cell, so
  /// it presents the viewer from its own view controller rather than from the cell.
  /// Hosts that leave this unset present the viewer from the image view itself.
  @Entry var mlsChatImageViewerPresenter: (@MainActor (MLSChatImageViewerRequest) -> Void)?
}
