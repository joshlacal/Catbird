#if os(iOS)
import Petrel
import UIKit

// MARK: - Feed Post Parent Section View

/// Pure UIKit parent post section stacked above the main post in a native 2-post reply context row
/// (`EnhancedFeedPost.FeedStandardThread` -> `FeedParentPostRow`).
///
/// Framed to `FeedRowPostSectionLayout.postContainerFrame` so its accessibility container carries
/// `post.<parent.uri>` at the exact bounds of the hosted SwiftUI `PostView`, and its subviews sit
/// at precomputed frames offset into this view's local coordinates without measuring.
final class FeedPostParentSectionView: UIView {
  private let postSection = NativePostSectionController(isParent: true)

  var post: AppBskyFeedDefs.PostView? { postSection.post }
  var postURI: String? { postSection.postURI }
  var postBoxForShadowUpdate: NativeFeedRowPostBox? { postSection.postBox }
  var hasAppliedShadow: Bool { postSection.hasAppliedShadow }

  var avatarViewForTesting: FeedPostAvatarView { postSection.avatarView }
  var headerViewForTesting: FeedPostHeaderLineView { postSection.headerView }
  var textViewForTesting: FeedPostTextView { postSection.textView }
  var actionBarForTesting: FeedActionBarView { postSection.actionBar }
  var optionsButtonForTesting: PostOptionsMenuButtonView { postSection.optionsButton }
  var replyIndicatorViewForTesting: FeedPostReplyIndicatorView? { postSection.replyIndicatorView }
  var imageGridViewForTesting: FeedPostImageGridView? { postSection.imageGridView }
  var externalEmbedViewForTesting: FeedPostExternalEmbedView? { postSection.externalEmbedView }
  var quoteCardViewForTesting: FeedPostQuoteCardView? { postSection.quoteCardView }
  var videoEmbedViewForTesting: FeedPostVideoEmbedView? { postSection.videoEmbedView }
  var galleryCarouselViewForTesting: FeedPostGalleryCarouselView? { postSection.galleryCarouselView }

  override init(frame: CGRect) {
    super.init(frame: frame)
    postSection.mount(in: self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func applyShadowUpdate(merged: AppBskyFeedDefs.PostView, hasShadow: Bool = false) {
    postSection.applyShadowUpdate(merged: merged, hasShadow: hasShadow)
  }

  func didEnterViewport(appSettings: AppSettings) {
    postSection.didEnterViewport(appSettings: appSettings)
  }

  func didLeaveViewport() {
    postSection.didLeaveViewport()
  }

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
    postSection.configure(
      NativePostSectionContent(
        content,
        postID: postID,
        metadataColor: metadataColor,
        cardColors: cardColors,
        largerAltTextBadges: largerAltTextBadges,
        autoplayVideos: autoplayVideos),
      layout: layout,
      origin: layout.postContainerFrame.origin,
      typography: typography,
      actions: actions,
      shadowUpdates: shadowUpdates)
    setNeedsLayout()
  }

  func prepareForReuse() {
    postSection.prepareForReuse()
  }

  func clearContent() {
    postSection.clearContent()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    postSection.layoutSubviews()
  }

  /// Whether a tap at `point` (in this view's local coordinates) opens the parent post.
  func tapOpensPost(at point: CGPoint) -> Bool {
    postSection.tapOpensPost(at: point)
  }
}
#endif
