import SwiftUI

#if os(iOS)
  import UIKit
#endif

extension View {
  /// Tap and long-press handling for an external link card.
  ///
  /// On iOS the long press shows the system link menu with a live preview of the page (the
  /// system browser view); tapping the preview opens that same page. It is a UIKit
  /// interaction rather than `.contextMenu(menuItems:preview:)`, which cannot open its preview.
  /// On macOS the card has the link actions without a preview.
  func linkCardInteractions(
    url: URL?,
    browser: LinkCardBrowser,
    onTap: @escaping @MainActor () -> Void,
    open: @escaping @MainActor (URL) -> Void
  ) -> some View {
    modifier(LinkCardInteractions(url: url, browser: browser, onTap: onTap, open: open))
  }
}

extension EnvironmentValues {
  /// Whether a long press on a link card shows the link menu. Containers with their own
  /// long-press menu, such as chat bubbles, turn it off so their menu wins; taps still open the link.
  @Entry var linkCardShowsLinkMenu = true
}

/// Where a link card's preview comes from and whether links open in Catbird.
struct LinkCardBrowser {
  // periphery:ignore - read only by the macOS link menu, which the iOS scan does not see.
  let opensInAppBrowser: Bool
  #if os(iOS)
    weak var previews: LinkPreviewBrowsing?
  #endif
}

struct LinkCardInteractions: ViewModifier {
  @Environment(\.linkCardShowsLinkMenu) private var showsLinkMenu
  let url: URL?
  let browser: LinkCardBrowser
  let onTap: @MainActor () -> Void
  let open: @MainActor (URL) -> Void

  func body(content: Content) -> some View {
    #if os(iOS)
      content.overlay {
        LinkCardInteractionView(
          url: webURL, browser: browser.previews, showsLinkMenu: showsLinkMenu, onTap: onTap, open: open)
      }
    #else
      if let webURL {
        content
          .onTapGesture { onTap() }
          .contextMenu { menuItems(for: webURL) }
      } else {
        content.onTapGesture { onTap() }
      }
    #endif
  }

  private var webURL: URL? {
    guard let url, URLSchemePolicy.isWeb(url) else { return nil }
    return url
  }

  #if os(macOS)
    @ViewBuilder
    private func menuItems(for url: URL) -> some View {
      Button {
        open(url)
      } label: {
        Label("Open Link", systemImage: "arrow.up.right.square")
      }

      // When links already open in the system browser, "Open Link" covers this.
      if browser.opensInAppBrowser {
        Button {
          PlatformApplication.open(url)
        } label: {
          Label("Open in Browser", systemImage: "safari")
        }
      }

      Button {
        PlatformApplication.copyToClipboard(url)
      } label: {
        Label("Copy Link", systemImage: "doc.on.doc")
      }

      ShareLink(item: url) {
        Label("Share…", systemImage: "square.and.arrow.up")
      }
    }
  #endif
}

#if os(iOS)
  // MARK: - Link Card Interaction View

  /// A transparent layer over a SwiftUI link card that takes its taps and long presses. The card
  /// stays the accessibility element; this layer is hidden from VoiceOver.
  private struct LinkCardInteractionView: UIViewRepresentable {
    let url: URL?
    weak var browser: LinkPreviewBrowsing?
    let showsLinkMenu: Bool
    let onTap: @MainActor () -> Void
    let open: @MainActor (URL) -> Void

    func makeUIView(context: Context) -> LinkCardInteractionUIView {
      LinkCardInteractionUIView()
    }

    func updateUIView(_ view: LinkCardInteractionUIView, context: Context) {
      view.url = url
      view.onTap = onTap
      view.linkMenu.openLink = open
      view.linkMenu.browser = browser
      view.showsLinkMenu = showsLinkMenu
    }
  }

  final class LinkCardInteractionUIView: UIView {
    var url: URL?
    var onTap: (@MainActor () -> Void)?
    let linkMenu = LinkPreviewContextMenu()
    /// Without the link menu the press falls through to an enclosing menu.
    var showsLinkMenu = true {
      didSet {
        guard showsLinkMenu != oldValue else { return }
        if showsLinkMenu { addInteraction(linkMenu.interaction) } else { removeInteraction(linkMenu.interaction) }
      }
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      isAccessibilityElement = false
      accessibilityElementsHidden = true
      addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
      linkMenu.target = { [weak self] _ in
        guard let self, let url = self.url, self.linkMenu.browser != nil else { return nil }
        return LinkPreviewContextMenu.Target(url: url, cornerRadius: .md, liftsSnapshot: true)
      }
      addInteraction(linkMenu.interaction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func handleTap() {
      onTap?()
    }
  }
#endif
