#if os(iOS)
import Petrel
import UIKit

// MARK: - Feed Post Parent Section View

/// Pure UIKit parent post section stacked above the main post in a native 2-post reply context row
/// (`EnhancedFeedPost.FeedStandardThread` -> `FeedParentPostRow`).
///
/// Framed to `FeedRowPostSectionLayout.postContainerFrame` so its accessibility container carries
/// `post.<parent.uri>` at the exact bounds of the hosted SwiftUI `PostView`, and delegates all
/// post subview management, layout, embeds, shadow updates, hit-testing, and reuse to
/// `NativePostSectionController`.
final class FeedPostParentSectionView: UIView {
  private let sectionController = NativePostSectionController(isParent: true)

  var post: AppBskyFeedDefs.PostView? { sectionController.post }
  var hasAppliedShadow: Bool { sectionController.hasAppliedShadow }
  var postURI: String? { sectionController.postURI }
  var postBoxForShadowUpdate: NativeFeedRowPostBox? { sectionController.postBox }

  func applyShadowUpdate(merged: AppBskyFeedDefs.PostView, hasShadow: Bool = false) {
    sectionController.applyShadowUpdate(merged: merged, hasShadow: hasShadow)
  }

  var avatarViewForTesting: FeedPostAvatarView { sectionController.avatarView }
  var headerViewForTesting: FeedPostHeaderLineView { sectionController.headerView }
  var textViewForTesting: FeedPostTextView { sectionController.textView }
  var actionBarForTesting: FeedActionBarView { sectionController.actionBar }
  var optionsButtonForTesting: PostOptionsMenuButtonView { sectionController.optionsButton }
  var replyIndicatorViewForTesting: FeedPostReplyIndicatorView? { sectionController.replyIndicatorView }
  var imageGridViewForTesting: FeedPostImageGridView? { sectionController.imageGridView }
  var externalEmbedViewForTesting: FeedPostExternalEmbedView? { sectionController.externalEmbedView }
  var quoteCardViewForTesting: FeedPostQuoteCardView? { sectionController.quoteCardView }
  var videoEmbedViewForTesting: FeedPostVideoEmbedView? { sectionController.videoEmbedView }
  var galleryCarouselViewForTesting: FeedPostGalleryCarouselView? { sectionController.galleryCarouselView }

  func didEnterViewport(appSettings: AppSettings) {
    sectionController.didEnterViewport(appSettings: appSettings)
  }

  func didLeaveViewport() {
    sectionController.didLeaveViewport()
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    sectionController.mount(in: self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    _ content: NativeFeedRowContent.ParentPostContent,
    postID: String? = nil,
    layout: FeedRowPostSectionLayout,
    typography: FeedRowTypography,
    metadataColor: UIColor,
    cardColors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool,
    autoplayVideos: Bool = true,
    actions: NativeFeedRowActions,
    shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)? = nil
  ) {
    let sectionContent = NativePostSectionContent(
      parentContent: content,
      postID: postID,
      metadataColor: metadataColor,
      cardColors: cardColors,
      largerAltTextBadges: largerAltTextBadges,
      autoplayVideos: autoplayVideos)
    let postIdentifier = sectionController.configure(
      sectionContent,
      layout: layout,
      origin: layout.postContainerFrame.origin,
      typography: typography,
      displayScale: traitCollection.displayScale,
      actions: actions,
      shadowUpdates: shadowUpdates)
    accessibilityIdentifier = postIdentifier
    sectionController.applyAccessibilityIfNeeded(to: self)
    setNeedsLayout()
  }

  func prepareForReuse() {
    sectionController.prepareForReuse()
  }

  func clearContent() {
    sectionController.clearContent()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    sectionController.layoutSubviews()
  }

  /// Whether a tap at `point` (in this view's local coordinates) opens the parent post.
  func tapOpensPost(at point: CGPoint) -> Bool {
    sectionController.tapOpensPost(at: point)
  }
}
#endif
