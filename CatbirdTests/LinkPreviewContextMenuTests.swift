#if os(iOS)
import SafariServices
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Catbird

@Suite("Link preview context menu", .serialized)
@MainActor
struct LinkPreviewContextMenuTests {
  private let webURL = URL(string: "https://example.org/read/42")!

  private final class StubBrowser: LinkPreviewBrowsing {
    var opensLinksInApp = true
    var committed: [(UIViewController, URL)] = []
    var acceptsCommit = true

    func makeLinkPreview(for url: URL) -> UIViewController? { UIViewController() }

    func commitLinkPreview(_ preview: UIViewController, for url: URL) -> Bool {
      committed.append((preview, url))
      return acceptsCommit
    }
  }

  private func makeWindow() -> UIWindow {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    window.rootViewController = UIViewController()
    window.isHidden = false
    window.rootViewController?.view.layoutIfNeeded()
    return window
  }

  // MARK: - Menu Configuration

  @Test func webLinkGetsAMenuIdentifiedByItsURL() throws {
    let browser = StubBrowser()
    let menu = LinkPreviewContextMenu()
    menu.browser = browser
    menu.openLink = { _ in }
    let url = webURL
    menu.target = { _ in LinkPreviewContextMenu.Target(url: url) }
    let view = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
    view.addInteraction(menu.interaction)

    let configuration = try #require(
      menu.contextMenuInteraction(menu.interaction, configurationForMenuAtLocation: .zero))
    #expect((configuration.identifier as? NSURL) as URL? == url)
  }

  @Test(arguments: ["mention://did%3Aplc%3Aabc", "tag://catbird", "mailto:someone@example.org"])
  func nonWebLinksGetNoMenu(_ string: String) throws {
    let menu = LinkPreviewContextMenu()
    menu.browser = StubBrowser()
    menu.openLink = { _ in }
    let url = try #require(URL(string: string))
    menu.target = { _ in LinkPreviewContextMenu.Target(url: url) }
    #expect(menu.contextMenuInteraction(menu.interaction, configurationForMenuAtLocation: .zero) == nil)
  }

  @Test func pointsOffALinkGetNoMenu() {
    let menu = LinkPreviewContextMenu()
    menu.browser = StubBrowser()
    menu.openLink = { _ in }
    menu.target = { _ in nil }
    #expect(menu.contextMenuInteraction(menu.interaction, configurationForMenuAtLocation: .zero) == nil)
  }

  // MARK: - Native Views

  @Test func feedTextOffersTheMenuOnlyOnItsLinkRun() throws {
    let window = makeWindow()
    defer { window.isHidden = true }
    let font = FeedRowTypography.resolved(fontManager: FontManager(), boldText: false, contentSize: .large).body
    let text = NSMutableAttributedString(string: "read this ", attributes: [.font: font])
    text.append(NSAttributedString(string: "example.org/read/42", attributes: [.font: font, .feedLink: webURL]))
    let textView = FeedPostTextView(frame: CGRect(x: 0, y: 0, width: 360, height: 40))
    textView.attributedText = text
    textView.onOpenLink = { _ in }
    window.rootViewController?.view.addSubview(textView)
    let browser = StubBrowser()
    textView.linkPreviewBrowser = browser
    let interaction = try #require(textView.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
    let delegate = try #require(interaction.delegate)

    let linkPoint = CGPoint(x: 200, y: 10)
    #expect(textView.link(at: linkPoint) == webURL)
    let configuration = try #require(
      delegate.contextMenuInteraction(interaction, configurationForMenuAtLocation: linkPoint))
    #expect((configuration.identifier as? NSURL) as URL? == webURL)
    #expect(delegate.contextMenuInteraction(interaction, configurationForMenuAtLocation: CGPoint(x: 4, y: 10)) == nil)

    textView.linkPreviewBrowser = nil
    #expect(delegate.contextMenuInteraction(interaction, configurationForMenuAtLocation: linkPoint) == nil)
  }

    @Test("A mismatched link cannot load a preview or open before consent")
    func misleadingFeedLink() async throws {
      let window = makeWindow()
      defer { window.isHidden = true }
      let host = try #require(window.rootViewController)
      let font = FeedRowTypography.resolved(fontManager: FontManager(), boldText: false, contentSize: .large).body
      let textView = FeedPostTextView(frame: CGRect(x: 0, y: 0, width: 360, height: 40))
      textView.attributedText = NSAttributedString(
        string: "elsewhere.example", attributes: [.font: font, .feedLink: webURL]
      )
      var opened: [URL] = []
      textView.onOpenLink = { opened.append($0) }
      let browser = StubBrowser()
      textView.linkPreviewBrowser = browser
      host.view.addSubview(textView)
      let point = CGPoint(x: 10, y: 10)
      #expect(textView.link(at: point) == webURL)
      let menu = try #require(textView.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
      let delegate = try #require(menu.delegate)
      #expect(delegate.contextMenuInteraction(menu, configurationForMenuAtLocation: point) == nil)

      textView.activateLink(at: point)
      #expect(opened.isEmpty)
      let alert = try #require(host.presentedViewController as? UIAlertController)
      #expect(alert.message?.contains(webURL.absoluteString) == true)
      #expect(alert.actions.contains { $0.style == .cancel })
      await withCheckedContinuation { continuation in
        alert.dismiss(animated: false) { continuation.resume() }
      }
      #expect(opened.isEmpty)
    }

    // MARK: - URLHandler

  @Test func previewIsTheSystemBrowserForWebLinksOnly() throws {
    let handler = URLHandler()
    #expect(handler.makeLinkPreview(for: webURL) is SFSafariViewController)
    #expect(handler.makeLinkPreview(for: try #require(URL(string: "mention://did%3Aplc%3Aabc"))) == nil)
  }

    private final class RecordingPresenterViewController: UIViewController {
      var presented: [(controller: UIViewController, animated: Bool)] = []

      override func present(
        _ viewControllerToPresent: UIViewController,
        animated flag: Bool,
        completion: (() -> Void)? = nil
      ) {
        presented.append((viewControllerToPresent, flag))
        completion?()
      }
    }

    @Test func committingPresentsThePreviewItself() throws {
    let handler = URLHandler()
      let presenter = RecordingPresenterViewController()
    let window = makeWindow()
      window.rootViewController = presenter
      window.layoutIfNeeded()
    defer { window.isHidden = true }
    handler.registerPresentationWindow(window)
    let preview = try #require(handler.makeLinkPreview(for: webURL))

      // Intercept at the presenter boundary so CI never spins up SafariViewService
      // or blocks waiting for a real SFSafariViewController dismissal completion.
    #expect(handler.commitLinkPreview(preview, for: webURL))
      #expect(presenter.presented.count == 1)
      #expect(presenter.presented.first?.controller === preview)
      #expect(presenter.presented.first?.animated == true)
  }

  @Test func commitDeclinesBlueskyLinksAndTheSystemBrowserSetting() throws {
    let handler = URLHandler()
    let window = makeWindow()
    defer { window.isHidden = true }
    handler.registerPresentationWindow(window)

    let bsky = try #require(URL(string: "https://bsky.app/profile/example.org"))
    let bskyPreview = try #require(handler.makeLinkPreview(for: bsky))
    #expect(handler.commitLinkPreview(bskyPreview, for: bsky) == false)

    handler.useInAppBrowser = false
    #expect(handler.opensLinksInApp == false)
    let preview = try #require(handler.makeLinkPreview(for: webURL))
    #expect(handler.commitLinkPreview(preview, for: webURL) == false)
    #expect(window.rootViewController?.presentedViewController == nil)
  }

  @Test func commitDeclinesLinksWithANativeIntent() throws {
    let handler = URLHandler()
    let window = makeWindow()
    defer { window.isHidden = true }
    handler.registerPresentationWindow(window)

    let invite = try #require(URL(string: "https://catbird.blue/join#AbC123-_xyz"))
    #expect(ExternalURLIntent.parse(from: invite) != nil)
    #expect(handler.makeLinkPreview(for: invite) == nil)
    let preview = try #require(handler.makeLinkPreview(for: webURL))
    #expect(handler.commitLinkPreview(preview, for: invite) == false)
    #expect(window.rootViewController?.presentedViewController == nil)
  }

  @Test func encryptedInviteMenuOmitsOpenInBrowserAndCopiesSensitively() throws {
    let browser = StubBrowser()
    browser.opensLinksInApp = true
    let menu = LinkPreviewContextMenu()
    menu.browser = browser
    menu.openLink = { _ in }

    let invite = try #require(URL(string: "https://catbird.blue/join#AbC123-_xyz"))
    let inviteMenu = menu.menu(for: invite, sourceView: nil)
    let inviteTitles = inviteMenu.children.compactMap { ($0 as? UIAction)?.title }
    #expect(inviteTitles.contains(String(localized: "Open Link", comment: "Link context menu action that opens the link")))
    #expect(!inviteTitles.contains(String(localized: "Open in Browser", comment: "Link context menu action that opens the link in the default browser")))
    #expect(inviteTitles.contains(String(localized: "Copy Link", comment: "Link context menu action that copies the link")))

    let webMenu = menu.menu(for: webURL, sourceView: nil)
    let webTitles = webMenu.children.compactMap { ($0 as? UIAction)?.title }
    #expect(webTitles.contains(String(localized: "Open in Browser", comment: "Link context menu action that opens the link in the default browser")))

    var capturedItems: [[String: Any]]?
    var capturedOptions: [UIPasteboard.OptionsKey: Any]?
    PlatformApplication.sensitivePasteboardWriterForTesting = { items, options in
      capturedItems = items
      capturedOptions = options
    }
    defer { PlatformApplication.sensitivePasteboardWriterForTesting = nil }

    let copyAction = try #require(
      inviteMenu.children
        .compactMap { $0 as? UIAction }
        .first { $0.title == String(localized: "Copy Link", comment: "Link context menu action that copies the link") }
    )
    copyAction.performWithSender(nil, target: nil)

    #expect(capturedItems?.first?[UTType.utf8PlainText.identifier] as? String == invite.absoluteString)
    #expect(capturedOptions?[.localOnly] as? Bool == true)
    #expect(capturedOptions?[.expirationDate] is Date)
  }
}
#endif
