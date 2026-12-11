#if os(iOS)
import UIKit

// MARK: - Link Preview Browsing

/// Where a long-pressed link's live preview comes from and where it goes when the viewer taps
/// it. `URLHandler` is the app's implementation; it follows the "Open Links in Catbird" setting.
@MainActor
protocol LinkPreviewBrowsing: AnyObject {
  /// Whether links open in Catbird's in-app browser rather than the default browser.
  var opensLinksInApp: Bool { get }
  /// The live page shown while the link is pressed, or `nil` for a link with no page.
  func makeLinkPreview(for url: URL) -> UIViewController?
  /// Opens `preview` itself, so the page does not load again. Returns `false` when the link
  /// opens somewhere else instead, such as a native screen or the default browser.
  func commitLinkPreview(_ preview: UIViewController, for url: URL) -> Bool
}

// MARK: - Link Preview Context Menu

/// The long-press menu of a link: a live preview of the page (the system browser view), with
/// Open Link, Open in Browser, Copy Link and Share. Tapping the preview opens that same page.
///
/// One instance drives one `UIContextMenuInteraction`. The owning view answers which link is
/// at a point and which part of it lifts; the menu does the rest, so text links and link cards
/// behave the same.
@MainActor
final class LinkPreviewContextMenu: NSObject, UIContextMenuInteractionDelegate {
  /// A link under the press and the part of the view that lifts while its menu is shown.
  struct Target {
    let url: URL
    /// Rectangles in the interaction view's coordinates, such as one per line of a text link.
    /// Empty lifts the whole view.
    var rects: [CGRect] = []
    var cornerRadius: Radius?
    /// Lift a snapshot of what the view covers, for a transparent view laid over content
    /// drawn elsewhere (a SwiftUI card under a UIKit interaction layer).
    var liftsSnapshot = false
  }

  private(set) lazy var interaction = UIContextMenuInteraction(delegate: self)

  /// The link at a point of the interaction's view, or `nil` for no menu there.
  var target: ((CGPoint) -> Target?)?
  /// Opens a link the way a tap on it does.
  var openLink: ((URL) -> Void)?
  weak var browser: LinkPreviewBrowsing?

  /// The target whose menu is showing, kept until the menu has finished dismissing so the
  /// dismissal returns to the same place it lifted from.
  private var activeTarget: Target?

  // MARK: - UIContextMenuInteractionDelegate

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let target = target?(location), URLSchemePolicy.isWeb(target.url), openLink != nil else {
      return nil
    }
    activeTarget = target
    let url = target.url
    let previewProvider: UIContextMenuContentPreviewProvider = { [weak self] in
      self?.browser?.makeLinkPreview(for: url)
    }
    return UIContextMenuConfiguration(identifier: url as NSURL, previewProvider: previewProvider) {
      [weak self] _ in
      self?.menu(for: url, sourceView: interaction.view)
    }
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    highlightPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    targetedPreview(in: interaction)
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configuration: UIContextMenuConfiguration,
    dismissalPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? {
    targetedPreview(in: interaction)
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
    animator: any UIContextMenuInteractionCommitAnimating
  ) {
    guard let url = (configuration.identifier as? NSURL) as URL? else { return }
    let preview = animator.previewViewController
    animator.preferredCommitStyle = .pop
    animator.addCompletion { [weak self] in
      guard let self else { return }
      if let preview, let browser = self.browser, browser.commitLinkPreview(preview, for: url) {
        return
      }
      self.openLink?(url)
    }
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    willEndFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    guard let animator else {
      activeTarget = nil
      return
    }
    animator.addCompletion { [weak self] in
      self?.activeTarget = nil
    }
  }

  // MARK: - Menu

  func menu(for url: URL, sourceView: UIView?) -> UIMenu {
    let isEncryptedInvite: Bool
    if case .encryptedGroupJoin = ExternalURLIntent.parse(from: url) {
      isEncryptedInvite = true
    } else {
      isEncryptedInvite = false
    }

    var children: [UIMenuElement] = [
      UIAction(
        title: String(localized: "Open Link", comment: "Link context menu action that opens the link"),
        image: UIImage(systemName: "arrow.up.right.square")
      ) { [weak self] _ in
        self?.openLink?(url)
      }
    ]
    // When links already open in the default browser, "Open Link" covers this.
    // Encrypted group invite links carry bearer secrets in their fragment and must not open in a browser.
    if browser?.opensLinksInApp == true, !isEncryptedInvite {
      children.append(
        UIAction(
          title: String(localized: "Open in Browser", comment: "Link context menu action that opens the link in the default browser"),
          image: UIImage(systemName: "safari")
        ) { _ in
          PlatformApplication.open(url)
        })
    }
    children.append(
      UIAction(
        title: String(localized: "Copy Link", comment: "Link context menu action that copies the link"),
        image: UIImage(systemName: "doc.on.doc")
      ) { _ in
        if isEncryptedInvite {
          PlatformApplication.copySensitiveToClipboard(url)
        } else {
          PlatformApplication.copyToClipboard(url)
        }
      })
    children.append(
      UIAction(
        title: String(localized: "Share…", comment: "Link context menu action that shares the link"),
        image: UIImage(systemName: "square.and.arrow.up")
      ) { [weak sourceView] _ in
        PlatformApplication.presentSharing(items: [url], from: sourceView)
      })
    return UIMenu(children: children)
  }

  // MARK: - Targeted Preview

  private func targetedPreview(in interaction: UIContextMenuInteraction) -> UITargetedPreview? {
    guard let view = interaction.view, view.window != nil, let target = activeTarget else { return nil }
    let rects = target.rects.filter { !$0.isEmpty }
    if !rects.isEmpty {
      let parameters = UIPreviewParameters(textLineRects: rects.map { NSValue(cgRect: $0) })
      return UITargetedPreview(view: view, parameters: parameters)
    }
    let parameters = UIPreviewParameters()
    if let radius = target.cornerRadius {
      parameters.visiblePath = UIBezierPath(roundedRect: view.bounds, cornerRadius: radius.value)
    }
    if target.liftsSnapshot, let window = view.window,
      let snapshot = window.resizableSnapshotView(
        from: view.convert(view.bounds, to: window), afterScreenUpdates: false, withCapInsets: .zero)
    {
      snapshot.frame = view.bounds
      let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
      return UITargetedPreview(
        view: snapshot, parameters: parameters, target: UIPreviewTarget(container: view, center: center))
    }
    return UITargetedPreview(view: view, parameters: parameters)
  }
}
#endif
