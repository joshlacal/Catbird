#if os(iOS)
import Foundation
import Petrel
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import Catbird

@MainActor
@Suite("Native feed post cell")
struct NativeFeedPostCellTests {
  @Test("The native repost banner draws Apple's secondary lettering", arguments: [false, true])
  func repostUsesSystemSecondaryText(bold: Bool) async throws {
    let manager = FontManager()
    let typography = FeedRowTypography.resolved(fontManager: manager, boldText: bold, contentSize: .large)
    let name = "grimm"
    let title = "Reposted by grimm"
    let banner = FeedPostRepostBannerView(frame: CGRect(x: 0, y: 120, width: 300, height: FeedRowMetrics.repostBannerHeight))
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let controller = UIViewController()
    window.rootViewController = controller
    controller.view.backgroundColor = .white
    controller.view.addSubview(banner)
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }
    banner.configure(.init(reposterDID: "did:plc:fixture", reposterName: name, verification: nil,
                           accessibilityLabel: title),
                     typography: typography, metadataColor: .black, accentColor: .tintColor)
    window.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(200))

    // Compare ink rather than row height. A regular font at 85% filled the same banner frame.
    let scale = scene.screen.scale
    let reference = ImageRenderer(content: Text(verbatim: title)
      .appFont(AppTextRole.body).textScale(.secondary)
      .environment(\.fontManager, manager).environment(\.legibilityWeight, bold ? .bold : .regular)
      .dynamicTypeSize(.large).foregroundStyle(.black).fixedSize())
    reference.scale = scale
    let expected = try RenderedPixels(image: #require(reference.cgImage), scale: scale)
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    let region = banner.convert(banner.bounds, to: window)
    var drewWindow = false
    let image = UIGraphicsImageRenderer(size: region.size, format: format).image { context in
      context.cgContext.translateBy(x: -region.minX, y: -region.minY)
      drewWindow = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    try #require(drewWindow)
    // The symbol precedes the label, and their gap is always clear. Count only the lettering.
    let pixels = try RenderedPixels(image: #require(image.cgImage), scale: scale)
    let symbol = try #require(UIImage(systemName: "arrow.2.squarepath",
      withConfiguration: UIImage.SymbolConfiguration(font: typography.subheadline)))
    let gap = FeedRowMetrics.repostBannerLeadInset + symbol.size.width + Space.xs / 2
    func lettering(_ pixels: RenderedPixels, startingAt start: Int) -> (width: Int, ink: Int) {
      var first = pixels.width
      var last = 0
      var ink = 0
      for x in start..<pixels.width {
        for y in 0..<pixels.height where pixels.color(column: x, row: y).isDark(threshold: 128) {
          first = min(first, x)
          last = x
          ink += 1
        }
      }
      return (max(0, last - first + 1), ink)
    }
    let actual = lettering(pixels, startingAt: Int(gap * scale))
    let referenceInk = lettering(expected, startingAt: 0)
    #expect(referenceInk.ink > 0)
    #expect(abs(actual.width - referenceInk.width) <= 1)
    #expect(abs(actual.ink - referenceInk.ink) < max(8, referenceInk.ink / 20))
  }

  @Test("Preferred height is the layout height, without measuring subviews")
  func preferredHeightFromLayout() throws {
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello world")
    let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
    attributes.frame = CGRect(x: 0, y: 0, width: content.layout.width, height: 44)
    #expect(cell.preferredLayoutAttributesFitting(attributes).size.height == content.layout.height)
  }

  @Test("Subviews sit at the layout's frames")
  func framesApplied() throws {
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello world")
    cell.frame = CGRect(x: 0, y: 0, width: content.layout.width, height: content.layout.height)
    cell.layoutIfNeeded()
    #expect(cell.textViewForTesting.frame == content.layout.textFrame)
    #expect(cell.avatarViewForTesting.frame == content.layout.avatarFrame)
    #expect(cell.actionBarForTesting.frame == content.layout.actionBarFrame)
    #expect(cell.dividerForTesting.frame == content.layout.dividerFrame)
  }

  @Test("The options button covers its glyph's frame and is at least a button's height, centered on it")
  func optionsButtonTouchArea() throws {
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello world")
    cell.frame = CGRect(x: 0, y: 0, width: content.layout.width, height: content.layout.height)
    cell.layoutIfNeeded()
    let glyph = content.layout.optionsButtonFrame
    let button = cell.optionsButtonForTesting.frame
    // The hosted row's button is the size the overlay gives it: the padded glyph's width and the
    // button's own intrinsic height.
    #expect(button.width == glyph.width)
    #expect(button.height == max(glyph.height, PostOptionsMenuButtonView().intrinsicContentSize.height))
    #expect(abs(button.midY - glyph.midY) < 0.001)
    #expect(button.minX == glyph.minX)
  }

  @Test("The header spans the content view, so its labels sit at the layout's own frames")
  func headerSpansContentView() throws {
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello world")
    layOut(cell, content)
    let header = cell.headerViewForTesting
    #expect(header.frame == cell.contentView.bounds)
    #expect(header.nameLabelForTesting.frame == content.layout.nameFrame)
    #expect(header.timeLabelForTesting.frame == content.layout.timeFrame)
    #expect(header.isUserInteractionEnabled == false)
  }

  @Test("Reuse clears the previous post, and leaves the text for the next configuration to replace")
  func reuseClears() throws {
    let (cell, first) = try NativeFeedRowTestFactory.configuredCell(text: "first")
    cell.prepareForReuse()
    #expect(cell.postURI == nil)
    #expect(cell.hasOptionsMenuForTesting == false)
    // `configure` always sets the text, so reuse does not pay for clearing it.
    #expect(cell.textViewForTesting.attributedText === first.text)

    let second = try NativeFeedRowTestFactory.content(text: "second", postKey: "b")
    cell.configure(
      second, typography: NativeFeedRowTestFactory.typography(contentSize: .large),
      actions: NativeFeedRowTestFactory.noOpActions, shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    #expect(cell.textViewForTesting.attributedText === second.text)
    #expect(cell.textViewForTesting.accessibilityLabel == "second")
  }

  @Test("A reused cell that is not configured shows none of the previous post's text")
  func unconfiguredReuseShowsNoText() throws {
    let (cell, _) = try NativeFeedRowTestFactory.configuredCell(text: "first")
    cell.prepareForReuse()
    cell.clearContent()
    #expect(cell.textViewForTesting.attributedText == nil)
    #expect(cell.textViewForTesting.accessibilityLabel == nil)
  }

  @Test("Accessibility matches the hosted row")
  func accessibility() throws {
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello")
    #expect(cell.contentView.accessibilityIdentifier == "post.\(content.post.uri.uriString())")
    #expect(cell.avatarViewForTesting.accessibilityLabel?.hasSuffix(", view profile") == true)
    #expect(cell.avatarViewForTesting.accessibilityLabel == "\(NativeFeedRowTestFactory.displayName), view profile")
  }

  @Test("Height follows the content size category", arguments: [
    UIContentSizeCategory.small, .large, .accessibilityExtraExtraExtraLarge,
  ])
  func heightTracksDynamicType(category: UIContentSizeCategory) throws {
    let (_, content) = try NativeFeedRowTestFactory.configuredCell(
      text: String(repeating: "dynamic type ", count: 20), contentSize: category)
    let label = UILabel()
    label.numberOfLines = 0
    label.attributedText = content.text
    let fitted = label.sizeThatFits(CGSize(width: content.layout.textFrame.width, height: .greatestFiniteMagnitude))
    // Never shorter than the label needs, and less than a point taller (the text is rounded up
    // to a whole pixel of the input's display scale).
    #expect(content.layout.textFrame.height >= fitted.height - 0.001)
    #expect(content.layout.textFrame.height - fitted.height < 1)
  }

  // MARK: - Accessibility

  @Test("VoiceOver reads the row in the hosted row's order")
  func accessibilityReadingOrder() throws {
    let (cell, _) = try NativeFeedRowTestFactory.configuredCell(text: "hello", verification: .regular)
    let elements = try #require(cell.contentView.accessibilityElements as? [UIView])
    #expect(elements == [
      cell.avatarViewForTesting, cell.headerViewForTesting, cell.optionsButtonForTesting,
      cell.textViewForTesting, cell.actionBarForTesting,
    ])
    let header = cell.headerViewForTesting
    let headerElements = try #require(header.accessibilityElements as? [UIView])
    #expect(headerElements == [
      header.nameLabelForTesting, header.badgeViewForTesting, header.handleLabelForTesting,
      header.timeLabelForTesting,
    ])
  }

  @Test("VoiceOver can open the post from the row")
  func openPostAccessibilityAction() throws {
    let recorder = ActionRecorder()
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello", actions: recorder.actions)
    let action = try #require(cell.contentView.accessibilityCustomActions?.first { $0.name == "Open post" })
    let handler = try #require(action.actionHandler)
    #expect(handler(action))
    #expect(recorder.openedPosts == [content.post.uri.uriString()])

    cell.prepareForReuse()
    #expect(handler(action) == false)
    #expect(recorder.openedPosts.count == 1)
  }

  @Test("VoiceOver offers Open post on the text and the author's name")
  func openPostOnFocusableElements() throws {
    let recorder = ActionRecorder()
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello", actions: recorder.actions)
    let textAction = try #require(cell.textViewForTesting.accessibilityCustomActions?.first { $0.name == "Open post" })
    let nameLabel = cell.headerViewForTesting.nameLabelForTesting
    let nameAction = try #require(nameLabel.accessibilityCustomActions?.first { $0.name == "Open post" })
    #expect(textAction.actionHandler?(textAction) == true)
    #expect(nameAction.actionHandler?(nameAction) == true)
    #expect(recorder.openedPosts == [content.post.uri.uriString(), content.post.uri.uriString()])
  }

  @Test("Open post comes before the text's link actions")
  func openPostBeforeLinkActions() throws {
    let base = try NativeFeedRowTestFactory.content(text: "read this")
    let linked = NSMutableAttributedString(attributedString: base.text)
    linked.addAttribute(.feedLink, value: try #require(URL(string: "https://example.test")), range: NSRange(location: 5, length: 4))
    let content = NativeFeedRowContent(
      post: base.post, layout: base.layout, text: linked, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor, actionBarCounts: base.actionBarCounts,
      avatarURL: base.avatarURL)
    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(
      content, typography: NativeFeedRowTestFactory.typography(contentSize: .large),
      actions: NativeFeedRowTestFactory.noOpActions, shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    #expect(cell.textViewForTesting.accessibilityCustomActions?.map(\.name) == ["Open post", "this"])
  }

  @Test("Action bar buttons keep the identifiers UI tests use")
  func actionBarIdentifiers() throws {
    let (cell, _) = try NativeFeedRowTestFactory.configuredCell(text: "hello")
    let identifiers = Set(cell.actionBarForTesting.subviews.compactMap(\.accessibilityIdentifier))
    #expect(identifiers.isSuperset(of: ["replyButton", "repostButton", "likeButton", "shareButton"]))
    #expect(cell.optionsButtonForTesting.accessibilityLabel == "Post Options")
  }

  // MARK: - Taps

  @Test("Taps on text and header open the post; controls, the avatar and links keep theirs")
  func tapRouting() throws {
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "plain words with no links at all")
    layOut(cell, content)
    let layout = content.layout
    #expect(cell.tapOpensPost(at: center(of: layout.textFrame)))
    #expect(cell.tapOpensPost(at: center(of: layout.nameFrame)))
    #expect(cell.tapOpensPost(at: center(of: layout.timeFrame)))
    #expect(cell.tapOpensPost(at: center(of: layout.avatarFrame)) == false)
    #expect(cell.tapOpensPost(at: center(of: layout.optionsButtonFrame)) == false)
    let like = try #require(cell.actionBarForTesting.subviews.first { $0.accessibilityIdentifier == "likeButton" })
    let likeCenter = cell.contentView.convert(CGPoint(x: like.bounds.midX, y: like.bounds.midY), from: like)
    #expect(cell.tapOpensPost(at: likeCenter) == false)
  }

  @Test("A tap on a link does not open the post")
  func linkTapIsTheLinks() throws {
    let base = try NativeFeedRowTestFactory.content(text: "every word here is one link")
    let linked = NSMutableAttributedString(attributedString: base.text)
    linked.addAttribute(
      .feedLink, value: try #require(URL(string: "https://example.test")), range: NSRange(location: 0, length: linked.length))
    let content = NativeFeedRowContent(
      post: base.post, layout: base.layout, text: linked, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor, actionBarCounts: base.actionBarCounts,
      avatarURL: base.avatarURL)
    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(
      content, typography: NativeFeedRowTestFactory.typography(contentSize: .large),
      actions: NativeFeedRowTestFactory.noOpActions, shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    layOut(cell, content)
    #expect(cell.tapOpensPost(at: center(of: content.layout.textFrame)) == false)
  }

  @Test("The avatar opens the author's profile")
  func avatarOpensProfile() throws {
    let recorder = ActionRecorder()
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello", actions: recorder.actions)
    #expect(cell.avatarViewForTesting.accessibilityActivate())
    #expect(recorder.openedProfiles == [content.post.author.did.didString()])
  }

  // MARK: - Reuse

  @Test("A reused cell's menu and actions belong to the new post")
  func reuseRebindsActions() throws {
    let recorder = ActionRecorder()
    let (cell, _) = try NativeFeedRowTestFactory.configuredCell(text: "first", postKey: "a", actions: recorder.actions)
    cell.prepareForReuse()
    let second = try NativeFeedRowTestFactory.content(text: "second", postKey: "b")
    cell.configure(
      second, typography: NativeFeedRowTestFactory.typography(contentSize: .large), actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    _ = cell.optionsButtonForTesting.makeItems?()
    let openPost = try #require(cell.contentView.accessibilityCustomActions?.first { $0.name == "Open post" })
    _ = openPost.actionHandler?(openPost)
    #expect(recorder.menuPosts == [second.post.uri.uriString()])
    #expect(recorder.openedPosts == [second.post.uri.uriString()])
    #expect(cell.postURI == second.post.uri.uriString())
  }

  @Test("The verification badge resolved for the row is drawn")
  func verificationBadge() throws {
    let (verified, _) = try NativeFeedRowTestFactory.configuredCell(text: "hello", verification: .regular)
    #expect(verified.headerViewForTesting.badgeViewForTesting.isHidden == false)
    let (plain, _) = try NativeFeedRowTestFactory.configuredCell(text: "hello")
    #expect(plain.headerViewForTesting.badgeViewForTesting.isHidden)
  }

  // MARK: - Width

  @Test("Laying out at the layout's width reports nothing")
  func matchingWidthIsQuiet() throws {
    let recorder = ActionRecorder()
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello", actions: recorder.actions)
    layOut(cell, content)
    #expect(content.layout.width == 390)
    #expect(recorder.widthChanges.isEmpty)
  }

  @Test("Laying out at another width reports it once, and again after reconfiguration")
  func widthMismatchIsReported() throws {
    let recorder = ActionRecorder()
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello", actions: recorder.actions)
    let uri = content.post.uri.uriString()
    cell.frame = CGRect(x: 0, y: 0, width: 320, height: content.layout.height)
    cell.layoutIfNeeded()
    #expect(recorder.widthChanges == [ActionRecorder.WidthChange(postURI: uri, width: 320)])
    cell.setNeedsLayout()
    cell.layoutIfNeeded()
    #expect(recorder.widthChanges.count == 1)

    cell.configure(
      content, typography: NativeFeedRowTestFactory.typography(contentSize: .large), actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    cell.layoutIfNeeded()
    #expect(recorder.widthChanges.count == 2)
  }

  @Test("Self-sizing at another width reports it")
  func selfSizingWidthMismatchIsReported() throws {
    let recorder = ActionRecorder()
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello", actions: recorder.actions)
    let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
    attributes.frame = CGRect(x: 0, y: 0, width: 600, height: 44)
    _ = cell.preferredLayoutAttributesFitting(attributes)
    #expect(recorder.widthChanges == [ActionRecorder.WidthChange(postURI: content.post.uri.uriString(), width: 600)])
  }

  @Test("Self-sizing subtracts horizontal safe-area insets to match contentView width")
  func selfSizingSubtractsHorizontalSafeAreaInsets() throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 932, height: 430)
    let root = UIViewController()
    root.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 59, bottom: 0, right: 59)
    window.rootViewController = root
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    let recorder = ActionRecorder()
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let base = try NativeFeedRowTestFactory.layoutInput(text: "landscape row")
    let input = FeedRowLayoutInput(
      postID: base.postID, width: 814, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: base.contentSignature,
      maxContentWidth: FeedRowMetrics.maxRegularWidthContent, displayScale: 3)
    let layout = FeedRowLayoutEngine.layout(input)
    let post = try FeedRowTestPosts.cachedPost(text: "landscape row").feedViewPost.post
    let barState = NativeFeedRowTestFactory.actionBarState(for: post)
    let content = NativeFeedRowContent(
      post: post, layout: layout, text: input.text, displayName: base.displayName,
      handle: base.handle, timeText: base.timeText,
      timeAccessibilityLabel: NativeFeedRowTestFactory.timeAccessibilityLabel,
      verification: nil, actionBarState: barState, metadataColor: .secondaryLabel,
      actionBarCounts: FeedActionBarCounts(
        replyCount: barState.replyCount, repostCount: barState.repostCount, likeCount: barState.likeCount,
        fonts: barState.fonts),
      avatarURL: post.author.finalAvatarURL())
    let cell = NativeFeedPostCell(frame: CGRect(x: 0, y: 0, width: 932, height: layout.height))
    cell.configure(
      content, typography: typography, actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    root.view.addSubview(cell)
    window.layoutIfNeeded()

    let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
    attributes.frame = CGRect(x: 0, y: 0, width: 932, height: 44)
    let fitted = cell.preferredLayoutAttributesFitting(attributes)
    #expect(fitted.size.height == layout.height)
    #expect(recorder.widthChanges.isEmpty)
  }

  // MARK: - Live Counts

  @Test("Shadow updates refresh the action bar")
  func shadowUpdatesApply() async throws {
    let (stream, continuation) = AsyncStream<AppBskyFeedDefs.PostView>.makeStream()
    let (cell, content) = try NativeFeedRowTestFactory.configuredCell(text: "hello", shadowUpdates: { _ in stream })
    let like = try #require(cell.actionBarForTesting.subviews.first { $0.accessibilityIdentifier == "likeButton" })
    #expect(like.accessibilityLabel == "Like, 0 likes")
    continuation.yield(try liked(content.post, likeCount: 5))
    try await waitUntil { like.accessibilityLabel == "Unlike, 5 likes" }
    #expect(like.accessibilityLabel == "Unlike, 5 likes")
    continuation.finish()
  }

  @Test("Reuse stops observing the previous post's shadow")
  func reuseEndsShadowObservation() async throws {
    let probe = ShadowStreamProbe()
    let (stream, continuation) = AsyncStream<AppBskyFeedDefs.PostView>.makeStream()
    continuation.onTermination = { _ in probe.markTerminated() }
    let (cell, _) = try NativeFeedRowTestFactory.configuredCell(text: "hello", shadowUpdates: { _ in
      probe.markRequested()
      return stream
    })
    try await waitUntil { probe.isRequested }
    #expect(probe.isRequested)
    #expect(probe.isTerminated == false)
    cell.prepareForReuse()
    try await waitUntil { probe.isTerminated }
    #expect(probe.isTerminated)
  }

  @Test("A deallocated cell stops observing its post's shadow")
  func deallocationEndsShadowObservation() async throws {
    let probe = ShadowStreamProbe()
    let (stream, continuation) = AsyncStream<AppBskyFeedDefs.PostView>.makeStream()
    continuation.onTermination = { _ in probe.markTerminated() }
    weak var released: NativeFeedPostCell?
    try autoreleasepool {
      let (cell, _) = try NativeFeedRowTestFactory.configuredCell(text: "hello", shadowUpdates: { _ in
        probe.markRequested()
        return stream
      })
      released = cell
    }
    try await waitUntil { released == nil && probe.isRequested && probe.isTerminated }
    #expect(released == nil)
    #expect(probe.isTerminated)
  }

  // MARK: - Phase 2: Reposts, Images, External Links, Quotes & RecordWithMedia

  @Test("Repost banner renders, blocks row tap, and opens reposter profile")
  func repostBannerInteractionAndReuse() throws {
    let recorder = ActionRecorder()
    let base = try NativeFeedRowTestFactory.content(text: "reposted post")
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let input = FeedRowLayoutInput(
      postID: "repost-1", width: NativeFeedRowTestFactory.width, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3, hasRepostBanner: true)
    let layout = FeedRowLayoutEngine.layout(input)
    let repost = NativeFeedRowRepostContent(
      reposterDID: "did:plc:reposter", reposterName: "Bob", verification: nil,
      accessibilityLabel: "Reposted by Bob")
    let content = NativeFeedRowContent(
      post: base.post, layout: layout, text: base.text, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL, repost: repost)

    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(content, typography: typography, actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    layOut(cell, content)
    let banner = try #require(cell.repostBannerViewForTesting)
    #expect(!banner.isHidden)
    #expect(banner.frame == layout.repostBannerFrame)
    let bannerHit = banner.effectiveHitTargetBounds
    #expect(bannerHit.height >= ControlHeight.minHitTarget)
    #expect(banner.frame.minY + bannerHit.minY >= 0)
    let bannerProbeX = banner.frame.midX
    let bannerTopPt = CGPoint(x: bannerProbeX, y: banner.frame.minY + bannerHit.minY + 1)
    let bannerBottomPt = CGPoint(x: bannerProbeX, y: banner.frame.minY + bannerHit.maxY - 1)
    #expect(cell.contentView.hitTest(bannerTopPt, with: nil) === banner)
    #expect(cell.contentView.hitTest(bannerBottomPt, with: nil) === banner)
    #expect(cell.contentView.hitTest(center(of: layout.avatarFrame), with: nil)?.isDescendant(of: cell.avatarViewForTesting) == true)
    #expect(cell.tapOpensPost(at: center(of: banner.frame)) == false)
    #expect(banner.accessibilityActivate())
    #expect(recorder.openedProfiles == ["did:plc:reposter"])

    cell.prepareForReuse()
    #expect(banner.isHidden)
  }

  @Test("Image grid configures 1–4 slots, routes taps to viewer, and hides on reuse")
  func imageGridInteractionAndReuse() throws {
    let recorder = ActionRecorder()
    let base = try NativeFeedRowTestFactory.content(text: "photos")
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    guard case .appBskyEmbedImagesView(let view) = FeedRowTestPosts.imagesEmbed(count: 3, alt: "Cat photo") else {
      Issue.record("Expected images embed")
      return
    }
    let ratio = ViewImageGridView.layoutAspectRatio(for: view.images)
    let input = FeedRowLayoutInput(
      postID: "img-1", width: NativeFeedRowTestFactory.width, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3, embed: .images(aspectRatio: ratio, count: 3))
    let layout = FeedRowLayoutEngine.layout(input)
    let content = NativeFeedRowContent(
      post: base.post, layout: layout, text: base.text, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL,
      embed: .images(.init(images: view.images, aspectRatio: ratio)))

    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(content, typography: typography, actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    layOut(cell, content)
    let grid = try #require(cell.imageGridViewForTesting)
    #expect(!grid.isHidden)
    #expect(grid.visibleSlotCountForTesting == 3)
    #expect(grid.isAltBadgeVisibleForTesting(at: 0))
    #expect(cell.tapOpensPost(at: center(of: grid.frame)) == false)
    let slot0 = try #require(grid.slotViewForTesting(at: 0))
    let altButton0 = try #require(grid.altButtonForTesting(at: 0))
    let altHit0 = try #require(grid.altButtonHitRectForTesting(at: 0))
    #expect(altHit0.width >= ControlHeight.minHitTarget)
    #expect(altHit0.height >= ControlHeight.minHitTarget)
    #expect(slot0.bounds.contains(altHit0))
    let altTopLeftInCell = slot0.convert(CGPoint(x: altHit0.minX + 1, y: altHit0.minY + 1), to: cell.contentView)
    let altBottomRightInCell = slot0.convert(CGPoint(x: altHit0.maxX - 1, y: altHit0.maxY - 1), to: cell.contentView)
    #expect(cell.contentView.hitTest(altTopLeftInCell, with: nil) === altButton0)
    #expect(cell.contentView.hitTest(altBottomRightInCell, with: nil) === altButton0)
    #expect(cell.tapOpensPost(at: altTopLeftInCell) == false)
    #expect(cell.tapOpensPost(at: altBottomRightInCell) == false)

    let slot1 = try #require(grid.slotViewForTesting(at: 1))
    #expect(slot1.accessibilityActivate())
    #expect(recorder.openedImagesCount == 3)
    #expect(recorder.openedImageIndices == [1])

    cell.prepareForReuse()
    #expect(grid.isHidden)
    #expect(grid.visibleSlotCountForTesting == 0)
  }

  @Test("External link card routes tap to openLink and blocks row tap")
  func externalLinkCardInteraction() throws {
    let recorder = ActionRecorder()
    let base = try NativeFeedRowTestFactory.content(text: "check this out")
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let url = try #require(URL(string: "https://example.com/news/1"))
    let authAttr = NSAttributedString(string: "example.com", attributes: [.font: typography.caption])
    let titleAttr = NSAttributedString(string: "Headline", attributes: [.font: typography.name])
    let descAttr = NSAttributedString(string: "Summary text", attributes: [.font: typography.subheadline])
    let extInput = FeedRowEmbedLayoutInput.ExternalInput(
      hasThumbnail: false, authorityText: authAttr, titleText: titleAttr, descriptionText: descAttr)
    let input = FeedRowLayoutInput(
      postID: "ext-1", width: NativeFeedRowTestFactory.width, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3, embed: .external(extInput))
    let layout = FeedRowLayoutEngine.layout(input)
    let extContent = NativeFeedRowEmbedContent.ExternalContent(
      url: url, authority: "example.com", thumbURL: nil, title: "Headline", description: "Summary text",
      authorityAttributedText: authAttr, titleAttributedText: titleAttr, descriptionAttributedText: descAttr)
    let content = NativeFeedRowContent(
      post: base.post, layout: layout, text: base.text, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL, embed: .external(extContent))

    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(content, typography: typography, actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    layOut(cell, content)
    let card = try #require(cell.externalEmbedViewForTesting)
    #expect(!card.isHidden)
    #expect(cell.tapOpensPost(at: center(of: card.frame)) == false)
    #expect(card.accessibilityActivate())
    #expect(recorder.openedLinks == [url])
  }

  @Test("Quote card opens quoted post URI on tap and blocks row tap")
  func quoteCardInteraction() throws {
    let recorder = ActionRecorder()
    let base = try NativeFeedRowTestFactory.content(text: "my take")
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let quoteURI = try ATProtocolURI(uriString: "at://did:plc:quoted/app.bsky.feed.post/q1")
    let bodyAttr = NSAttributedString(string: "Original post", attributes: [.font: typography.body])
    let quoteInput = FeedRowEmbedLayoutInput.QuoteInput(
      text: bodyAttr, mediaAspectRatio: nil, mediaCount: 0)
    let input = FeedRowLayoutInput(
      postID: "q-1", width: NativeFeedRowTestFactory.width, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3, embed: .quote(quoteInput))
    let layout = FeedRowLayoutEngine.layout(input)
    let quoteContent = NativeFeedRowEmbedContent.QuoteContent(
      uri: quoteURI, authorDID: "did:plc:quoted", displayName: "Quoted", handle: "@quoted.test",
      timeText: "5m", timeAccessibilityLabel: "5 minutes ago", verification: nil, avatarURL: nil,
      bodyAttributedText: bodyAttr, images: nil)
    let content = NativeFeedRowContent(
      post: base.post, layout: layout, text: base.text, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL, embed: .quote(quoteContent))

    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(content, typography: typography, actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    layOut(cell, content)
    let card = try #require(cell.quoteCardViewForTesting)
    #expect(!card.isHidden)
    #expect(cell.tapOpensPost(at: center(of: card.frame)) == false)
    #expect(card.accessibilityActivate())
    #expect(card.accessibilityContainerViewForTesting.accessibilityActivate())
    #expect(recorder.openedPostURIs == [quoteURI.uriString(), quoteURI.uriString()])
  }

  @Test("Repost banner sits behind avatarView and keeps its full 44pt hit target inside the cell")
  func repostBannerZOrderAndHitBounds() throws {
    let recorder = ActionRecorder()
    let base = try NativeFeedRowTestFactory.content(text: "reposted text")
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let input = FeedRowLayoutInput(
      postID: "rp-hit", width: NativeFeedRowTestFactory.width, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3, hasRepostBanner: true)
    let layout = FeedRowLayoutEngine.layout(input)
    let repost = NativeFeedRowRepostContent(
      reposterDID: "did:plc:reposter", reposterName: "Reposter", verification: nil,
      accessibilityLabel: "Reposted by Reposter")
    let content = NativeFeedRowContent(
      post: base.post, layout: layout, text: base.text, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL, repost: repost)

    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(content, typography: typography, actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    layOut(cell, content)

    let banner = try #require(cell.repostBannerViewForTesting)
    let bannerIndex = try #require(cell.contentView.subviews.firstIndex(of: banner))
    let avatarIndex = try #require(cell.contentView.subviews.firstIndex(of: cell.avatarViewForTesting))
    #expect(bannerIndex < avatarIndex)

    // Avatar sits above repostBannerView in z-order, so tapping the top of avatarView hits avatarView.
    let avatarTopInCell = CGPoint(x: cell.avatarViewForTesting.frame.midX, y: cell.avatarViewForTesting.frame.minY + 1)
    #expect(cell.contentView.hitTest(avatarTopInCell, with: nil)?.isDescendant(of: cell.avatarViewForTesting) == true)

    // The repost banner's expanded 44pt target stays inside contentView's top bound and is reachable.
    let hitBounds = banner.effectiveHitTargetBounds
    #expect(hitBounds.height >= ControlHeight.minHitTarget)
    #expect(banner.frame.minY + hitBounds.minY >= 0)
    let bannerTextX = banner.frame.midX
    #expect(cell.contentView.hitTest(CGPoint(x: bannerTextX, y: banner.frame.minY + hitBounds.minY + 1), with: nil) === banner)
    #expect(cell.contentView.hitTest(CGPoint(x: bannerTextX, y: banner.frame.minY + hitBounds.maxY - 1), with: nil) === banner)
  }

  @Test("Native 2-post reply cell renders parent and child independently and routes taps to each post")
  func twoPostReplyCellLayoutAndTapRouting() throws {
    let recorder = ActionRecorder()
    let cached = try FeedRowTestPosts.cachedPost(text: "Child reply text", langs: ["en"], asReply: true, postKey: "child")
    let item = try cached.feedViewPost
    guard case .appBskyFeedDefsPostView(let parentPost) = item.reply?.parent else {
      Issue.record("Expected parent post")
      return
    }
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let base = try NativeFeedRowTestFactory.content(text: "Child reply text")
    let parentText = NSAttributedString(string: "Parent post body", attributes: [.font: typography.body])
    let input = FeedRowLayoutInput(
      postID: "reply-cell", width: NativeFeedRowTestFactory.width, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3,
      parentPost: .init(
        displayName: "Parent Author", handle: "@parent.test", timeText: "10m",
        verificationSymbol: nil, text: parentText, embed: nil))
    let layout = FeedRowLayoutEngine.layout(input)
    let parentState = FeedActionBarState(
      postURI: parentPost.uri.uriString(), replyCount: 2, isReplyDisabled: false,
      repostCount: 1, isReposted: false, isQuoteDisabled: false, likeCount: 3, isLiked: false,
      isShareEnabled: true, canSendViaChat: true, canCopyLink: true, reduceMotion: false,
      fonts: base.actionBarState.fonts)
    let parentContent = NativeFeedRowContent.ParentPostContent(
      post: parentPost, text: parentText, displayName: "Parent Author", handle: "@parent.test",
      timeText: "10m", timeAccessibilityLabel: "10 minutes ago", verification: nil,
      actionBarState: parentState, actionBarCounts: nil, avatarURL: nil, embed: nil,
      presentation: nil)
    let content = NativeFeedRowContent(
      post: item.post, layout: layout, text: base.text, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL, parentPost: parentContent)

    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(content, typography: typography, actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    layOut(cell, content)

    let parentSection = try #require(cell.parentSectionViewForTesting)
    let threadLine = try #require(cell.threadLineViewForTesting)
    let parentLayout = try #require(layout.parentPostLayout)
    #expect(!parentSection.isHidden)
    #expect(!threadLine.isHidden)
    #expect(abs(parentSection.frame.minX - parentLayout.postContainerFrame.minX) < 0.001)
    #expect(abs(parentSection.frame.minY - parentLayout.postContainerFrame.minY) < 0.001)
    #expect(abs(parentSection.frame.width - parentLayout.postContainerFrame.width) < 0.001)
    #expect(abs(parentSection.frame.height - parentLayout.postContainerFrame.height) < 0.001)
    #expect(parentSection.accessibilityIdentifier == "post.\(parentPost.uri.uriString())")
    #expect(parentSection.textViewForTesting.accessibilityIdentifier == NativeFeedPostCell.textAccessibilityIdentifier)

    // Tap in parent post text opens parent post; tap in main post text opens main post.
    let parentTarget = cell.tapTargetPost(at: center(of: parentLayout.textFrame))
    #expect(parentTarget?.uri == parentPost.uri)
    let childTarget = cell.tapTargetPost(at: center(of: layout.textFrame))
    #expect(childTarget?.uri == item.post.uri)
    // Tap on parent avatar does NOT open post.
    #expect(cell.tapTargetPost(at: center(of: parentLayout.avatarFrame)) == nil)

    cell.prepareForReuse()
    #expect(parentSection.isHidden)
    #expect(threadLine.isHidden)
  }

    @Test(
      "Pronouns sit on the display name's text baseline at every Dynamic Type size",
      arguments: [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge])
    func pronounsShareNameBaseline(contentSize: UIContentSizeCategory) throws {
      let recorder = ActionRecorder()
      let typography = NativeFeedRowTestFactory.typography(contentSize: contentSize)
      let base = try NativeFeedRowTestFactory.content(text: "hello world", postKey: "pronounbaseline")
      // Short enough that the handle still fits beside the name and pronouns at the default size.
      let displayName = "Ana"
      let handle = "@ana.test"
      let input = FeedRowLayoutInput(
        postID: "pronounbaseline", width: NativeFeedRowTestFactory.width, typography: typography,
        displayName: displayName, handle: handle, timeText: base.timeText,
        verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
        displayScale: 3, pronounSize: typography.secondary.pronounSize("they/them"))
      let layout = FeedRowLayoutEngine.layout(input)
      let content = NativeFeedRowContent(
        post: base.post, layout: layout, text: base.text, displayName: displayName, handle: handle,
        timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
        actionBarState: base.actionBarState, metadataColor: base.metadataColor,
        actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL,
        pronouns: "they/them")

      let cell = NativeFeedPostCell(frame: .zero)
      cell.configure(content, typography: typography, actions: recorder.actions, shadowUpdates: nil)
      layOut(cell, content)

      let header = cell.headerViewForTesting
      let pronouns = try #require(header.pronounsLabelForTesting as? UILabel)
      // A one-line label without a fixed line height draws its line centered in its frame, so its
      // baseline lies half the font's ascender-plus-descender below the frame's middle.
      func baseline(_ label: UILabel, _ role: String) throws -> CGFloat {
        let text = try #require(label.attributedText, "\(role) label has no text")
        let font = try #require(
          text.length > 0 ? text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont : nil,
          "\(role) label has no font: \(text.string)")
        return label.frame.midY + (font.ascender + font.descender) / 2
      }
      #expect(typography.nameLine == nil)
      let nameBaseline = try baseline(header.nameLabelForTesting, "name")
      let pronounsBaseline = try baseline(pronouns, "pronouns")
      #expect(abs(nameBaseline - pronounsBaseline) <= 0.5, "name \(nameBaseline) vs pronouns \(pronounsBaseline)")
      // At the largest sizes the layout may drop the handle for room; whenever it shows, it shares the line too.
      if contentSize == .large {
        #expect(layout.handleFrame != nil)
      }
      if layout.handleFrame != nil {
        let handleBaseline = try baseline(header.handleLabelForTesting, "handle")
        #expect(
          abs(handleBaseline - pronounsBaseline) <= 0.5, "handle \(handleBaseline) vs pronouns \(pronounsBaseline)")
      }
    }

    @Test("Pronouns pill, reply indicator, direct shadow push, and lazy action bar labels work cleanly")
  func pronounsReplyIndicatorAndDirectShadowPush() throws {
    let recorder = ActionRecorder()
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let base = try NativeFeedRowTestFactory.content(text: "hello world", postKey: "directpush")
    let replyAttr = NSAttributedString(string: "In reply to @grandparent.test")
    let indicator = NativeFeedRowReplyIndicatorContent(
      targetDID: "did:plc:grandparent", targetHandle: "grandparent.test", attributedText: replyAttr)
    let input = FeedRowLayoutInput(
      postID: "directpush", width: NativeFeedRowTestFactory.width, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3, pronounSize: typography.secondary.pronounSize("she/her"), hasReplyIndicator: true)
    let layout = FeedRowLayoutEngine.layout(input)
    let content = NativeFeedRowContent(
      post: base.post, layout: layout, text: base.text, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL,
      pronouns: "she/her", replyIndicator: indicator)

    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(content, typography: typography, actions: recorder.actions, shadowUpdates: nil)
    layOut(cell, content)

    #expect(cell.headerViewForTesting.pronounsLabelForTesting?.accessibilityLabel == "she/her")
    let indicatorView = try #require(cell.replyIndicatorViewForTesting)
    #expect(!indicatorView.isHidden)
    #expect(indicatorView.accessibilityActivate())
    #expect(recorder.openedProfiles == ["did:plc:grandparent"])
    if let indFrame = layout.replyIndicatorFrame {
      let hitBounds = indicatorView.effectiveHitTargetBounds
      #expect(hitBounds.height >= ControlHeight.minHitTarget)
      #expect(hitBounds.width >= ControlHeight.minHitTarget)
      let probeX = indFrame.minX + 12
      let topTargetPoint = CGPoint(x: probeX, y: indFrame.minY + hitBounds.minY + 1)
      let bottomTargetPoint = CGPoint(x: probeX, y: indFrame.minY + hitBounds.maxY - 1)
      #expect(cell.contentView.hitTest(topTargetPoint, with: nil) === indicatorView)
      #expect(cell.contentView.hitTest(bottomTargetPoint, with: nil) === indicatorView)
      #expect(cell.tapOpensPost(at: center(of: indFrame)) == false)
      #expect(cell.tapOpensPost(at: topTargetPoint) == false)
      #expect(cell.tapOpensPost(at: bottomTargetPoint) == false)
      // Sibling controls above/below in z-order keep priority on their own frames.
      #expect(cell.contentView.hitTest(center(of: layout.optionsButtonFrame), with: nil) === cell.optionsButtonForTesting)
      #expect(cell.tapOpensPost(at: center(of: layout.textFrame)) == true)
    }

    // Lazy accessibility labels resolve accurately when queried.
    let likeButton = try #require(cell.actionBarForTesting.subviews.first { $0.accessibilityIdentifier == "likeButton" })
    #expect(likeButton.accessibilityLabel?.contains("Like") == true)

    // Coordinator-pushed shadow update updates action bar without per-cell async streams.
    let updated = try liked(base.post, likeCount: 42)
    cell.applyShadowUpdate(uri: base.post.uri.uriString(), merged: updated)
    #expect(likeButton.accessibilityLabel?.contains("Unlike") == true)
    #expect(likeButton.accessibilityLabel?.contains("42") == true)

    cell.prepareForReuse()
    #expect(indicatorView.isHidden)
  }

  @Test("Embed and quote cards enforce concentric .continuous corner radii")
  func concentricContinuousNestedCorners() throws {
    // Radius.concentricInner math strictly on the Catbird 4/8/12/16/24 scale.
    #expect(Radius.lg.concentricInner(inset: Space.sm) == .sm)
    #expect(Radius.md.concentricInner(inset: Space.xs) == .sm)
    #expect(Radius.sm.concentricInner(inset: Space.xs) == .xs)
    #expect(Radius.xs.concentricInner(inset: Space.sm) == .xs)

    // Standalone external card: 12pt -> 8pt thumb -> 4pt pill, all .continuous.
    let standaloneExternal = FeedPostExternalEmbedView()
    #expect(standaloneExternal.layer.cornerRadius == Radius.md.value)
    #expect(standaloneExternal.layer.cornerCurve == .continuous)
    #expect(standaloneExternal.thumbnailContainerForTesting.layer.cornerRadius == Radius.sm.value)
    #expect(standaloneExternal.thumbnailContainerForTesting.layer.cornerCurve == .continuous)
    #expect(standaloneExternal.authorityPillForTesting.layer.cornerRadius == Radius.xs.value)
    #expect(standaloneExternal.authorityPillForTesting.layer.cornerCurve == .continuous)

    // Standalone image grid: 12pt .continuous outer container, 0pt inner slots.
    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let standaloneGrid = FeedPostImageGridView()
    guard case .appBskyEmbedImagesView(let singleImg) = FeedRowTestPosts.imagesEmbed(count: 1) else {
      Issue.record("Expected single image embed")
      return
    }
    let standaloneGridLayout = FeedRowLayoutEngine.layoutImages(
      origin: .zero, width: 320, aspectRatio: 4.0 / 3.0, count: 1)
    standaloneGrid.configure(
      images: singleImg.images, layout: standaloneGridLayout, typography: typography,
      colors: .fallback, largerAltTextBadges: false)
    #expect(standaloneGrid.layer.cornerRadius == Radius.md.value)
    #expect(standaloneGrid.layer.cornerCurve == .continuous)
    #expect(standaloneGrid.slotViewForTesting(at: 0)?.layer.cornerRadius == 0)

    // Quote card (16pt, 8pt padding) wrapping nested external card (8pt -> 4pt thumb -> 4pt pill)
    // and nested image grid (8pt, 0pt inner slots).
    let recorder = ActionRecorder()
    let base = try NativeFeedRowTestFactory.content(text: "quoting link")
    let quoteURI = try ATProtocolURI(uriString: "at://did:plc:quoted/app.bsky.feed.post/q-nested")
    let linkURL = try #require(URL(string: "https://www.gimp.org/news/2026/11/"))
    let thumbURL = try #require(URL(string: "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:quoted/thumb@jpeg"))
    let authAttr = NSAttributedString(string: "www.gimp.org", attributes: [.font: typography.caption])
    let titleAttr = NSAttributedString(string: "GIMP Update", attributes: [.font: typography.name])
    let descAttr = NSAttributedString(string: "New shape tool", attributes: [.font: typography.subheadline])
    let bodyAttr = NSAttributedString(string: "Progress update", attributes: [.font: typography.body])

    let extInput = FeedRowEmbedLayoutInput.ExternalInput(
      hasThumbnail: true, authorityText: authAttr, titleText: titleAttr, descriptionText: descAttr)
    let quoteInput = FeedRowEmbedLayoutInput.QuoteInput(
      text: bodyAttr, mediaAspectRatio: nil, mediaCount: 0, external: extInput)
    let input = FeedRowLayoutInput(
      postID: "q-ext-concentric", width: NativeFeedRowTestFactory.width, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3, embed: .quote(quoteInput))
    let layout = FeedRowLayoutEngine.layout(input)
    let extContent = NativeFeedRowEmbedContent.ExternalContent(
      url: linkURL, authority: "www.gimp.org", thumbURL: thumbURL,
      title: "GIMP Update", description: "New shape tool",
      authorityAttributedText: authAttr, titleAttributedText: titleAttr, descriptionAttributedText: descAttr)
    let quoteContent = NativeFeedRowEmbedContent.QuoteContent(
      uri: quoteURI, authorDID: "did:plc:quoted", displayName: "GIMP", handle: "@gimp.org",
      timeText: "1d", timeAccessibilityLabel: "1 day ago", verification: nil, avatarURL: nil,
      bodyAttributedText: bodyAttr, images: nil, external: extContent)
    let content = NativeFeedRowContent(
      post: base.post, layout: layout, text: base.text, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL, embed: .quote(quoteContent))

    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(content, typography: typography, actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    layOut(cell, content)

    let quoteCard = try #require(cell.quoteCardViewForTesting)
    #expect(quoteCard.layer.cornerRadius == Radius.lg.value)
    #expect(quoteCard.layer.cornerCurve == .continuous)
    let nestedExternal = try #require(quoteCard.externalViewForTesting)
    #expect(nestedExternal.layer.cornerRadius == Radius.sm.value)
    #expect(nestedExternal.layer.cornerCurve == .continuous)
    #expect(nestedExternal.thumbnailContainerForTesting.layer.cornerRadius == Radius.xs.value)
    #expect(nestedExternal.thumbnailContainerForTesting.layer.cornerCurve == .continuous)
    #expect(nestedExternal.authorityPillForTesting.layer.cornerRadius == Radius.xs.value)
    #expect(nestedExternal.authorityPillForTesting.layer.cornerCurve == .continuous)

    // Quote card with nested images: 16pt quote -> 8pt .continuous nested grid, 0pt inner slots.
    guard case .appBskyEmbedImagesView(let imgView) = FeedRowTestPosts.imagesEmbed(count: 2) else {
      Issue.record("Expected images embed")
      return
    }
    let ratio = ViewImageGridView.layoutAspectRatio(for: imgView.images)
    let quoteImgInput = FeedRowEmbedLayoutInput.QuoteInput(
      text: bodyAttr, mediaAspectRatio: ratio, mediaCount: 2, external: nil)
    let imgLayout = FeedRowLayoutEngine.layout(FeedRowLayoutInput(
      postID: "q-img-concentric", width: NativeFeedRowTestFactory.width, typography: typography,
      displayName: base.displayName, handle: base.handle, timeText: base.timeText,
      verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3, embed: .quote(quoteImgInput)))
    let quoteImgContent = NativeFeedRowEmbedContent.QuoteContent(
      uri: quoteURI, authorDID: "did:plc:quoted", displayName: "GIMP", handle: "@gimp.org",
      timeText: "1d", timeAccessibilityLabel: "1 day ago", verification: nil, avatarURL: nil,
      bodyAttributedText: bodyAttr, images: .init(images: imgView.images, aspectRatio: ratio), external: nil)
    let imgCellContent = NativeFeedRowContent(
      post: base.post, layout: imgLayout, text: base.text, displayName: base.displayName, handle: base.handle,
      timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
      actionBarState: base.actionBarState, metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL, embed: .quote(quoteImgContent))
    cell.configure(imgCellContent, typography: typography, actions: recorder.actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates)
    layOut(cell, imgCellContent)

    let nestedGrid = try #require(quoteCard.imagesViewForTesting)
    #expect(nestedGrid.layer.cornerRadius == Radius.sm.value)
    #expect(nestedGrid.layer.cornerCurve == .continuous)
    #expect(nestedGrid.slotViewForTesting(at: 0)?.layer.cornerRadius == 0)
  }

    @Test("Parent section delegates shadow updates and preserves accessibility state across reuse")
    func parentSectionShadowUpdateAndReuseReset() throws {
      let recorder = ActionRecorder()
      let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
      let (parentPost, content) = try makeParentReplyFixture(
        postKey: "parent-reuse-child", typography: typography, parentLikeCount: 1)

      let cell = NativeFeedPostCell(frame: .zero)
      cell.configure(content, typography: typography, actions: recorder.actions, shadowUpdates: nil)
      layOut(cell, content)

      let parentSection = try #require(cell.parentSectionViewForTesting)
      let parentLike = try #require(
        parentSection.actionBarForTesting.subviews.first { $0.accessibilityIdentifier == "likeButton" })
      #expect(parentLike.accessibilityLabel == "Like, 1 like")

      cell.applyShadowUpdate(
        uri: parentPost.uri.uriString(), merged: try liked(parentPost, likeCount: 7), hasShadow: true)
      #expect(cell.hasAppliedShadow(forURI: parentPost.uri.uriString()))
      #expect(parentLike.accessibilityLabel == "Unlike, 7 likes")

      cell.prepareForReuse()
      #expect(parentSection.postURI == nil)
      #expect(parentSection.accessibilityIdentifier == nil)

      // Reconfigure with the same plain parent shape after reuse and verify accessibilityElements remain populated.
      cell.configure(content, typography: typography, actions: recorder.actions, shadowUpdates: nil)
      let parentElements = try #require(parentSection.accessibilityElements as? [UIView])
      #expect(
        parentElements == [
          parentSection.avatarViewForTesting, parentSection.headerViewForTesting,
          parentSection.optionsButtonForTesting, parentSection.textViewForTesting,
          parentSection.actionBarForTesting
        ])
    }

    // MARK: - Helpers

    private func makeParentReplyFixture(
      postKey: String,
      typography: FeedRowTypography,
      parentLikeCount: Int
    ) throws -> (parentPost: AppBskyFeedDefs.PostView, content: NativeFeedRowContent) {
      let cached = try FeedRowTestPosts.cachedPost(text: "Child reply", langs: ["en"], asReply: true, postKey: postKey)
      let item = try cached.feedViewPost
      guard case .appBskyFeedDefsPostView(let parentPost) = item.reply?.parent else {
        throw NSError(
          domain: "NativeFeedPostCellTests", code: 1,
          userInfo: [NSLocalizedDescriptionKey: "Expected parent post"])
      }
      let base = try NativeFeedRowTestFactory.content(text: "Child reply", postKey: postKey)
      let parentText = NSAttributedString(string: "Parent body", attributes: [.font: typography.body])
      let input = FeedRowLayoutInput(
        postID: postKey, width: NativeFeedRowTestFactory.width, typography: typography,
        displayName: base.displayName, handle: base.handle, timeText: base.timeText,
        verificationSymbol: nil, text: base.text, contentSignature: try FeedRowTestPosts.signature(),
        displayScale: 3,
        parentPost: .init(
          displayName: "Parent Author", handle: "@parent.test", timeText: "10m",
          verificationSymbol: nil, text: parentText, embed: nil))
      let layout = FeedRowLayoutEngine.layout(input)
      let parentState = FeedActionBarState(
        postURI: parentPost.uri.uriString(), replyCount: 0, isReplyDisabled: false,
        repostCount: 0, isReposted: false, isQuoteDisabled: false, likeCount: parentLikeCount, isLiked: false,
        isShareEnabled: true, canSendViaChat: true, canCopyLink: true, reduceMotion: false,
        fonts: base.actionBarState.fonts)
      let parentContent = NativeFeedRowContent.ParentPostContent(
        post: parentPost, text: parentText, displayName: "Parent Author", handle: "@parent.test",
        timeText: "10m", timeAccessibilityLabel: "10 minutes ago", verification: nil,
        actionBarState: parentState, actionBarCounts: nil, avatarURL: nil, embed: nil,
        presentation: nil)
      let content = NativeFeedRowContent(
        post: item.post, layout: layout, text: base.text, displayName: base.displayName, handle: base.handle,
        timeText: base.timeText, timeAccessibilityLabel: base.timeAccessibilityLabel, verification: nil,
        actionBarState: base.actionBarState, metadataColor: base.metadataColor,
        actionBarCounts: base.actionBarCounts, avatarURL: base.avatarURL, parentPost: parentContent)
      return (parentPost, content)
    }

  private func layOut(_ cell: NativeFeedPostCell, _ content: NativeFeedRowContent) {
    cell.frame = CGRect(x: 0, y: 0, width: content.layout.width, height: content.layout.height)
    cell.layoutIfNeeded()
  }

  private func center(of rect: CGRect) -> CGPoint {
    CGPoint(x: rect.midX, y: rect.midY)
  }

  private func liked(_ post: AppBskyFeedDefs.PostView, likeCount: Int) throws -> AppBskyFeedDefs.PostView {
    let like = try ATProtocolURI(uriString: "at://did:plc:viewer/app.bsky.feed.like/one")
    return AppBskyFeedDefs.PostView(
      uri: post.uri, cid: post.cid, author: post.author, record: post.record, embed: post.embed,
      bookmarkCount: post.bookmarkCount, replyCount: post.replyCount, repostCount: post.repostCount,
      likeCount: likeCount, quoteCount: post.quoteCount, indexedAt: post.indexedAt,
      viewer: AppBskyFeedDefs.ViewerState(like: like), labels: post.labels, threadgate: post.threadgate,
      debug: post.debug)
  }

  private func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}

// MARK: - Test Doubles

/// Records what a native row asked its actions to do.
@MainActor
private final class ActionRecorder {
  var openedPosts: [String] = []
  var openedPostURIs: [String] = []
  var openedProfiles: [String] = []
  var openedLinks: [URL] = []
  var openedImagesCount = 0
  var openedImageIndices: [Int] = []
  var menuPosts: [String] = []
  var widthChanges: [WidthChange] = []

  struct WidthChange: Equatable {
    let postURI: String
    let width: CGFloat
  }

  var actions: NativeFeedRowActions {
    NativeFeedRowActions(
      openPost: { [weak self] post in self?.openedPosts.append(post.uri.uriString()) },
      openPostURI: { [weak self] uri in self?.openedPostURIs.append(uri.uriString()) },
      openProfile: { [weak self] did in self?.openedProfiles.append(did) },
      openLink: { [weak self] url in self?.openedLinks.append(url) },
      openImages: { [weak self] images, index in
        self?.openedImagesCount = images.count
        self?.openedImageIndices.append(index)
      },
      actionBar: { _ in NativeFeedRowTestFactory.noOpActionBarActions },
      optionsMenu: { [weak self] post in
        self?.menuPosts.append(post.uri.uriString())
        return []
      },
      layoutWidthChanged: { [weak self] post, width in
        self?.widthChanges.append(WidthChange(postURI: post.uri.uriString(), width: width))
      })
  }
}

/// Records when a cell asks for a shadow stream and when that stream terminates. The
/// termination handler may run on any thread.
private final class ShadowStreamProbe: Sendable {
  private let requested = Mutex(false)
  private let terminated = Mutex(false)

  var isRequested: Bool { requested.withLock { $0 } }
  var isTerminated: Bool { terminated.withLock { $0 } }

  func markRequested() {
    requested.withLock { $0 = true }
  }

  func markTerminated() {
    terminated.withLock { $0 = true }
  }
}
#endif
