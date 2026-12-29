//
//  FeedActionBar.swift
//  Catbird
//
//  The reply / repost / like / share row of a feed post, drawn in UIKit.
//
//  Every feed row builds this row when it scrolls in. As SwiftUI it was about
//  forty views, two `Menu`s and their `UIMenu`s; as one UIKit view SwiftUI treats
//  it as a single leaf, and the menus are built only when opened.
//

#if os(iOS)
import SwiftUI
import Synchronization
import UIKit

// MARK: - State

/// Everything the row draws. Equatable so SwiftUI updates the view only when it changes.
struct FeedActionBarState: Equatable {
  var postURI: String
  var replyCount: Int
  var isReplyDisabled: Bool
  var repostCount: Int
  var isReposted: Bool
  var isQuoteDisabled: Bool
  var likeCount: Int
  var isLiked: Bool
  var isShareEnabled: Bool
  var canSendViaChat: Bool
  var canCopyLink: Bool
  var reduceMotion: Bool
  var fonts: FeedActionBarFonts
    var hasMultipleAccounts: Bool

    init(
      postURI: String,
      replyCount: Int,
      isReplyDisabled: Bool,
      repostCount: Int,
      isReposted: Bool,
      isQuoteDisabled: Bool,
      likeCount: Int,
      isLiked: Bool,
      isShareEnabled: Bool,
      canSendViaChat: Bool,
      canCopyLink: Bool,
      reduceMotion: Bool,
      fonts: FeedActionBarFonts,
      hasMultipleAccounts: Bool = false
    ) {
      self.postURI = postURI
      self.replyCount = replyCount
      self.isReplyDisabled = isReplyDisabled
      self.repostCount = repostCount
      self.isReposted = isReposted
      self.isQuoteDisabled = isQuoteDisabled
      self.likeCount = likeCount
      self.isLiked = isLiked
      self.isShareEnabled = isShareEnabled
      self.canSendViaChat = canSendViaChat
      self.canCopyLink = canCopyLink
      self.reduceMotion = reduceMotion
      self.fonts = fonts
      self.hasMultipleAccounts = hasMultipleAccounts
    }
}

/// The row's fonts, resolved from the app's font settings the same way `appFont` does.
/// `@unchecked Sendable`: an immutable value whose `UIFont`s are immutable and thread-safe, so
/// counts can be measured with them off the main actor.
struct FeedActionBarFonts: Equatable, @unchecked Sendable {
  let icon: UIFont
  let count: UIFont
  let countKerning: CGFloat

  /// Fonts for the current settings, cached because every visible row asks on every update.
  /// The design is keyed by its UIKit value: describing the SwiftUI `Font.Design` as a string
  /// goes through runtime reflection.
  @MainActor static func resolved(fontManager: FontManager, boldText: Bool) -> FeedActionBarFonts {
    let key = CacheKey(
      sizeScale: fontManager.sizeScale, design: AppUIFont.systemDesign(fontManager.fontDesign).rawValue,
      dynamicType: fontManager.dynamicTypeEnabled,
      limit: fontManager.dynamicTypeLimit?.uiContentSizeCategory.rawValue,
      contentSize: UIApplication.shared.preferredContentSizeCategory.rawValue,
      kerning: fontManager.letterSpacingValue, boldText: boldText)
    if let cached = cache, cached.key == key { return cached.fonts }
    let fonts = FeedActionBarFonts(fontManager: fontManager, boldText: boldText)
    cache = (key, fonts)
    return fonts
  }

    private struct CacheKey: Equatable {
      // periphery:ignore - used by synthesized Equatable conformance.
      let sizeScale: CGFloat
      // periphery:ignore - used by synthesized Equatable conformance.
      let design: String
      // periphery:ignore - used by synthesized Equatable conformance.
      let dynamicType: Bool
      // periphery:ignore - used by synthesized Equatable conformance.
      let limit: String?
      // periphery:ignore - used by synthesized Equatable conformance.
      let contentSize: String
      // periphery:ignore - used by synthesized Equatable conformance.
      let kerning: CGFloat
      // periphery:ignore - used by synthesized Equatable conformance.
      let boldText: Bool
    }

  @MainActor private static var cache: (key: CacheKey, fonts: FeedActionBarFonts)?

    @MainActor private init(fontManager: FontManager, boldText: Bool) {
      icon = AppUIFont.font(
        fontManager, size: Typography.Size.callout, weight: .semibold, textStyle: .callout, boldText: boldText)
      count = AppUIFont.font(
        fontManager, size: Typography.Size.caption, weight: .bold, textStyle: .caption1, monospacedDigits: true,
        boldText: boldText)
      countKerning = fontManager.letterSpacingValue
    }
}

/// A count as a button of the row draws it: the label's text and its measured size. Measuring
/// once, possibly off the main actor ahead of display, keeps text measurement out of layout.
/// `@unchecked Sendable`: an immutable value; the attributed string and its font are never
/// mutated after `init` builds them.
struct FeedActionBarCountText: @unchecked Sendable {
    private struct MeasurementKey: Hashable {
      // periphery:ignore - used by synthesized Hashable conformance.
      let text: String
      // periphery:ignore - used by synthesized Hashable conformance.
      let fontName: String
      // periphery:ignore - used by synthesized Hashable conformance.
      let fontSize: CGFloat
      // periphery:ignore - used by synthesized Hashable conformance.
      let kerning: CGFloat
    }

  private static let cache = Mutex<[MeasurementKey: (text: NSAttributedString, size: CGSize)]>([:])
  private static let cacheLimit = 512

  let count: Int
  let text: NSAttributedString
  /// `text`'s typographic size, before rounding. A `UILabel` reports its intrinsic size as this
  /// size rounded up to its screen's pixels, which `size(scale:)` does.
  let measuredSize: CGSize
  private let font: UIFont
  private let kerning: CGFloat

  /// The text of a positive `count`; `nil` for zero or less, which the row shows without a count.
  init?(count: Int, fonts: FeedActionBarFonts) {
    guard count > 0 else { return nil }
    let formatted = count.formatted
    let key = MeasurementKey(
      text: formatted, fontName: fonts.count.fontName,
      fontSize: fonts.count.pointSize, kerning: fonts.countKerning)
    if let hit = Self.cache.withLock({ $0[key] }) {
      self.count = count
      self.text = hit.text
      self.measuredSize = hit.size
      self.font = fonts.count
      self.kerning = fonts.countKerning
      return
    }
    let text = NSAttributedString(
      string: formatted, attributes: [.font: fonts.count, .kern: fonts.countKerning])
    let size = text.size()
    Self.cache.withLock { table in
      if table.count >= Self.cacheLimit { table.removeAll(keepingCapacity: true) }
      table[key] = (text, size)
    }
    self.count = count
    self.text = text
    self.measuredSize = size
    self.font = fonts.count
    self.kerning = fonts.countKerning
  }

  /// Whether this is the text the row draws for `count` in `fonts`.
  func matches(count: Int, fonts: FeedActionBarFonts) -> Bool {
    self.count == count && kerning == fonts.countKerning && (font === fonts.count || font == fonts.count)
  }

  /// The size the count's label needs on a screen of `scale` pixels per point: its
  /// `intrinsicContentSize`.
  func size(scale: CGFloat) -> CGSize {
    let scale = max(scale, 1)
    return CGSize(
      width: ceil(measuredSize.width * scale) / scale, height: ceil(measuredSize.height * scale) / scale)
  }
}

/// The reply, repost and like counts of one post as the row draws them, measured ahead of display.
/// `apply(_:counts:)` uses a count only while it is still the post's count in the row's fonts.
struct FeedActionBarCounts: Sendable {
  let reply: FeedActionBarCountText?
  let repost: FeedActionBarCountText?
  let like: FeedActionBarCountText?

  init(replyCount: Int, repostCount: Int, likeCount: Int, fonts: FeedActionBarFonts) {
    reply = FeedActionBarCountText(count: replyCount, fonts: fonts)
    repost = FeedActionBarCountText(count: repostCount, fonts: fonts)
    like = FeedActionBarCountText(count: likeCount, fonts: fonts)
  }
}

/// What the row's buttons and menu items do.
  struct FeedActionBarActions {
    let reply: () -> Void
    let toggleRepost: () -> Void
    let quote: () -> Void
    let toggleLike: () -> Void
    let likeAsAccount: (() -> Void)?
    let repostAsAccount: (() -> Void)?
    /// Opens the share sheet, where chats come first.
    let sendViaChat: () -> Void
    let copyLink: () -> Void
    let canShareImage: () -> Bool
    let shareImage: () -> Void
    let moreSharing: () -> Void

    init(
      reply: @escaping () -> Void,
      toggleRepost: @escaping () -> Void,
      quote: @escaping () -> Void,
      toggleLike: @escaping () -> Void,
      likeAsAccount: (() -> Void)? = nil,
      repostAsAccount: (() -> Void)? = nil,
      sendViaChat: @escaping () -> Void,
      copyLink: @escaping () -> Void,
      canShareImage: @escaping () -> Bool = { false },
      shareImage: @escaping () -> Void = {},
      moreSharing: @escaping () -> Void
    ) {
      self.reply = reply
      self.toggleRepost = toggleRepost
      self.quote = quote
      self.toggleLike = toggleLike
      self.likeAsAccount = likeAsAccount
      self.repostAsAccount = repostAsAccount
      self.sendViaChat = sendViaChat
      self.copyLink = copyLink
      self.canShareImage = canShareImage
      self.shareImage = shareImage
      self.moreSharing = moreSharing
    }
  }

// MARK: - SwiftUI bridge

struct FeedActionBar: UIViewRepresentable {
  let state: FeedActionBarState
  let actions: FeedActionBarActions

  static let height: CGFloat = 45

  func makeUIView(context: Context) -> FeedActionBarView {
    FeedActionBarView.dequeueReusable()
  }

  static func dismantleUIView(_ uiView: FeedActionBarView, coordinator: ()) {
    FeedActionBarView.enqueueForReuse(uiView)
  }

  func updateUIView(_ view: FeedActionBarView, context: Context) {
    view.actions = actions
    view.apply(state)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: FeedActionBarView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? uiView.bounds.width, height: Self.height)
  }
}

// MARK: - View

final class FeedActionBarView: UIView {
  var actions: FeedActionBarActions?

  private let replyButton = FeedActionBarButton(iconName: "bubble.left")
  private let repostButton = FeedActionBarButton(iconName: "arrow.2.squarepath")
  private let likeButton = FeedActionBarButton(iconName: "heart")
  private let shareButton = FeedActionBarButton(iconName: "square.and.arrow.up")
  private var state: FeedActionBarState?
  private var lastLaidOutBounds: CGSize = .zero

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(replyButton)
      addSubview(repostButton)
      addSubview(likeButton)
      addSubview(shareButton)

      replyButton.accessibilityIdentifier = "replyButton"
      replyButton.addAction(UIAction { [weak self] _ in self?.actions?.reply() }, for: .primaryActionTriggered)

      repostButton.accessibilityIdentifier = "repostButton"
      repostButton.showsMenuAsPrimaryAction = true
      repostButton.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] completion in
          completion(self?.repostMenuItems() ?? [])
        }
      ])

      likeButton.accessibilityIdentifier = "likeButton"
      likeButton.addAction(UIAction { [weak self] _ in self?.actions?.toggleLike() }, for: .primaryActionTriggered)
      let likeLongPress = UILongPressGestureRecognizer(
        target: self,
        action: #selector(handleLikeLongPress(_:))
      )
      likeLongPress.minimumPressDuration = 0.4
      likeButton.addGestureRecognizer(likeLongPress)

      shareButton.accessibilityIdentifier = "shareButton"
      shareButton.accessibilityLabel = String(
        localized: "Share post", comment: "Accessibility label for the Share post button")
      shareButton.contentAlignment = .trailing
      // A tap opens the share sheet. Touch and hold offers the quick actions, Copy Link first.
      shareButton.showsMenuAsPrimaryAction = false
      shareButton.addAction(UIAction { [weak self] _ in self?.openShareSheet() }, for: .primaryActionTriggered)
      shareButton.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] completion in
          completion(self?.shareMenuItems() ?? [])
        }
      ])
    }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: Reuse

  /// Feed rows get a new SwiftUI identity per post, so every row that scrolls in would
  /// otherwise build (and every row that leaves would free) a bar of buttons, labels and
  /// menus. Bars from dismantled rows are kept here and handed to the next row instead.
  private static var reusePool: [FeedActionBarView] = []
  private static let reusePoolLimit = 24

  static func dequeueReusable() -> FeedActionBarView {
    reusePool.popLast() ?? FeedActionBarView()
  }

  static func enqueueForReuse(_ view: FeedActionBarView) {
    view.removeFromSuperview()
    // Forget the previous post so the next `apply` is a full, unanimated fill.
    view.actions = nil
    view.state = nil
    guard reusePool.count < reusePoolLimit else { return }
    reusePool.append(view)
  }

  /// Shows `new`. `counts` are the post's counts measured ahead of display; a count they do not
  /// hold in `new.fonts` (a live count that changed since, for example) is measured here.
  func apply(_ new: FeedActionBarState, counts: FeedActionBarCounts? = nil) {
    let old = state
    guard new != old else { return }
    state = new
    // Animate only changes to the post already shown, never the first fill or a
    // reused view switching posts.
    let animates = old?.postURI == new.postURI && !new.reduceMotion
    func text(_ count: Int, _ prepared: FeedActionBarCountText?) -> FeedActionBarCountText? {
      if let prepared, prepared.matches(count: count, fonts: new.fonts) { return prepared }
      return FeedActionBarCountText(count: count, fonts: new.fonts)
    }

    var layoutInvalidated = old == nil || bounds.size != lastLaidOutBounds

    if replyButton.configure(
      iconName: "bubble.left", count: text(new.replyCount, counts?.reply), color: .secondaryLabel,
      fonts: new.fonts, animated: false) {
      layoutInvalidated = true
    }
    let replyEnabled = !new.isReplyDisabled
    if replyButton.isEnabled != replyEnabled {
      replyButton.isEnabled = replyEnabled
    }
    replyButton.accessibilitySpec = .reply(count: new.replyCount)

    if repostButton.configure(
      iconName: "arrow.2.squarepath", count: text(new.repostCount, counts?.repost),
      color: new.isReposted ? .systemGreen : .secondaryLabel, fonts: new.fonts, animated: false) {
      layoutInvalidated = true
    }
    repostButton.accessibilitySpec = .repost(isReposted: new.isReposted, count: new.repostCount)

    if likeButton.configure(
      iconName: new.isLiked ? "heart.fill" : "heart", count: text(new.likeCount, counts?.like),
      color: new.isLiked ? .systemRed : .secondaryLabel, fonts: new.fonts, animated: animates) {
      layoutInvalidated = true
    }
    likeButton.accessibilitySpec = .like(isLiked: new.isLiked, count: new.likeCount)
      updateCrossAccountAccessibilityActions(hasMultipleAccounts: new.hasMultipleAccounts)
    if animates, old?.isLiked == false, new.isLiked {
      likeButton.bounceIcon()
    }
    likeButton.setActive(new.isLiked, animated: old?.postURI == new.postURI, reduceMotion: new.reduceMotion)

    if shareButton.configure(
      iconName: "square.and.arrow.up", count: nil, color: .secondaryLabel,
      fonts: new.fonts, animated: false) {
      layoutInvalidated = true
    }
    if shareButton.isEnabled != new.isShareEnabled {
      shareButton.isEnabled = new.isShareEnabled
    }

    if layoutInvalidated {
      setNeedsLayout()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    lastLaidOutBounds = bounds.size
      let layout = FeedActionBarLayout(
        bounds: bounds,
        isRTL: effectiveUserInterfaceLayoutDirection == .rightToLeft
      )
      func place(_ button: FeedActionBarButton, in frame: CGRect) {
        if button.frame != frame { button.frame = frame }
      }
      place(
        replyButton,
        in: layout.actionFrame(at: 0, fittingWidth: replyButton.fittingWidth)
      )
      place(
        repostButton,
        in: layout.actionFrame(at: 1, fittingWidth: repostButton.fittingWidth)
      )
      place(
        likeButton,
        in: layout.actionFrame(at: 2, fittingWidth: likeButton.fittingWidth)
      )
      place(shareButton, in: layout.shareFrame)
  }

    private func repostMenuItems() -> [UIMenuElement] {
      guard let state else { return [] }
      var items: [UIMenuElement] = [
        UIAction(
          title: state.isReposted
            ? String(localized: "Remove Repost", comment: "Menu action to undo reposting a post")
            : String(localized: "Repost", comment: "Menu action verb to repost a post"),
          systemImage: "arrow.2.squarepath"
        ) { [weak self] in
          self?.actions?.toggleRepost()
        },
        UIAction(
          title: String(localized: "Quote Post", comment: "Menu action to quote a post"),
          systemImage: "quote.bubble",
          isEnabled: !state.isQuoteDisabled
        ) {
          [weak self] in
          self?.actions?.quote()
        }
      ]
      if state.hasMultipleAccounts, let repostAsAccount = actions?.repostAsAccount {
        items.append(
          UIAction(
            title: String(
              localized: "Repost as…",
              comment: "Menu action to repost a post from another signed-in account"
            ),
            systemImage: "person.2"
          ) {
            repostAsAccount()
          }
        )
      }
      return items
    }

    private func openShareSheet() {
      guard let state, let actions else { return }
      // Signed out there are no chats to offer, so the system sheet is the whole answer.
      if state.canSendViaChat { actions.sendViaChat() } else { actions.moreSharing() }
    }

    private func shareMenuItems() -> [UIMenuElement] {
      guard let state, let actions else { return [] }  // Kept by the menu: the row can move to another post.
      var items: [UIMenuElement] = [
        UIAction(
          title: String(localized: "Copy Link", comment: "Share menu action to copy a post URL"),
          systemImage: "link",
          isEnabled: state.canCopyLink,
          identifier: "copyPostLink"
        ) {
          actions.copyLink()
        }
      ]
      if actions.canShareImage() {
        items.append(
          UIAction(
            title: String(localized: "Share as Image"),
            systemImage: "photo",
            identifier: "sharePostImage"
          ) {
            actions.shareImage()
          })
      }
      items.append(
        UIAction(
          title: String(localized: "More…", comment: "Share menu action opening the system share sheet"),
          systemImage: "square.and.arrow.up",
          identifier: "morePostSharing"
        ) {
          actions.moreSharing()
        })
      return items
    }

  fileprivate static func replyAccessibilityLabel(count: Int) -> String {
    String(
      localized: "Reply, \(count) replies",
      comment: "Accessibility label for the Reply button — variable is the number of replies"
    )
  }

  fileprivate static func repostAccessibilityLabel(isReposted: Bool, count: Int) -> String {
    if isReposted {
      return String(
        localized: "Remove Repost, \(count) reposts",
        comment: "Accessibility label for the Repost button when already reposted — variable is the number of reposts"
      )
    }
    return String(
      localized: "Repost or Quote Post, \(count) reposts",
      comment: "Accessibility label for the Repost menu button — variable is the number of reposts"
    )
  }

  fileprivate static func likeAccessibilityLabel(isLiked: Bool, count: Int) -> String {
    if isLiked {
      return String(
        localized: "Unlike, \(count) likes",
        comment: "Accessibility label for the Like button when already liked — variable is the number of likes"
      )
    }
    return String(
      localized: "Like, \(count) likes",
      comment: "Accessibility label for the Like button — variable is the number of likes"
    )
  }
}

  extension FeedActionBarView {
    fileprivate func updateCrossAccountAccessibilityActions(hasMultipleAccounts: Bool) {
      guard hasMultipleAccounts else {
        likeButton.accessibilityCustomActions = nil
        repostButton.accessibilityCustomActions = nil
        return
      }
      likeButton.accessibilityCustomActions = [
        UIAccessibilityCustomAction(
          name: String(localized: "Like as…", comment: "VoiceOver custom action to like a post as another account")
        ) { [weak self] _ in
          self?.actions?.likeAsAccount?()
          return true
        }
      ]
      repostButton.accessibilityCustomActions = [
        UIAccessibilityCustomAction(
          name: String(localized: "Repost as…", comment: "VoiceOver custom action to repost a post as another account")
        ) { [weak self] _ in
          self?.actions?.repostAsAccount?()
          return true
        }
      ]
    }

    @objc fileprivate func handleLikeLongPress(_ recognizer: UILongPressGestureRecognizer) {
      guard recognizer.state == .began,
        state?.hasMultipleAccounts == true,
        let likeAsAccount = actions?.likeAsAccount
      else { return }
      PlatformHaptics.selection()
      likeAsAccount()
    }
  }

// MARK: - Button

/// An icon with an optional count, laid out by hand to keep the row cheap.
final class FeedActionBarButton: UIButton {
  enum ContentAlignment { case leading, trailing }

  /// Deferred VoiceOver label descriptor so cell configuration never formats localized strings
  /// unless VoiceOver or a UI test actually reads `accessibilityLabel`.
  enum AccessibilitySpec: Equatable {
    case reply(count: Int)
    case repost(isReposted: Bool, count: Int)
    case like(isLiked: Bool, count: Int)
  }

  var contentAlignment: ContentAlignment = .leading
  var accessibilitySpec: AccessibilitySpec? {
    didSet {
      if accessibilitySpec != oldValue {
        cachedAccessibilityLabel = nil
      }
    }
  }
  private var cachedAccessibilityLabel: String?
  private var explicitAccessibilityLabel: String?
  private let icon = UIImageView()
    private(set) var countLabel: UILabel?
  private var appliedCountAttributedText: NSAttributedString?
  private var iconName: String
  private var iconFont: UIFont?
  private var color: UIColor = .secondaryLabel
  /// The count shown, measured when it was built; layout sizes the label from it instead of
  /// measuring the label's text.
  private var countText: FeedActionBarCountText?
  private var hasCount: Bool { countText != nil }

  override var accessibilityLabel: String? {
    get {
      if let spec = accessibilitySpec {
        if let cachedAccessibilityLabel { return cachedAccessibilityLabel }
        let resolved: String
        switch spec {
        case .reply(let count):
          resolved = FeedActionBarView.replyAccessibilityLabel(count: count)
        case .repost(let isReposted, let count):
          resolved = FeedActionBarView.repostAccessibilityLabel(isReposted: isReposted, count: count)
        case .like(let isLiked, let count):
          resolved = FeedActionBarView.likeAccessibilityLabel(isLiked: isLiked, count: count)
        }
        cachedAccessibilityLabel = resolved
        return resolved
      }
      return explicitAccessibilityLabel ?? super.accessibilityLabel
    }
    set {
      accessibilitySpec = nil
      cachedAccessibilityLabel = nil
      explicitAccessibilityLabel = newValue
      super.accessibilityLabel = newValue
    }
  }

  // Matches the SwiftUI labels: 36pt wide without a count, 46pt with one, 32pt tall.
    var minimumWidth: CGFloat { hasCount ? 46 : ControlHeight.minHitTarget }
  private static let iconSpacing: CGFloat = 4

  init(iconName: String) {
    self.iconName = iconName
    super.init(frame: .zero)
    icon.contentMode = .center
    icon.tintColor = color
    icon.isUserInteractionEnabled = false
    addSubview(icon)
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  private func ensureCountLabel() -> UILabel {
    if let countLabel { return countLabel }
    let label = UILabel()
    label.isUserInteractionEnabled = false
    label.numberOfLines = 1
    label.isHidden = true
    label.textColor = isEnabled ? color : .tertiaryLabel
    addSubview(label)
    countLabel = label
    return label
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isHighlighted: Bool {
    didSet { alpha = isHighlighted ? 0.5 : 1 }
  }

  override var isEnabled: Bool {
    didSet { applyColor() }
  }

  /// The width the icon and count need, at least `minimumWidth`.
  var fittingWidth: CGFloat {
    let iconWidth = icon.image?.size.width ?? icon.intrinsicContentSize.width
    let countWidth = hasCount ? Self.iconSpacing + countSize.width : 0
    return max(minimumWidth, iconWidth + countWidth)
  }

  /// The count label's size: the measured count rounded up to this screen's pixels, which is the
  /// label's own intrinsic size for the same text.
  private var countSize: CGSize {
    countText?.size(scale: traitCollection.displayScale) ?? .zero
  }

  /// Applies button icon, optional count, color, and fonts; returns `true` when button geometry
  /// (`fittingWidth` or subview layout) changed so the parent action bar can skip redundant layout.
  @discardableResult
  func configure(
    iconName: String, count: FeedActionBarCountText?, color: UIColor, fonts: FeedActionBarFonts, animated: Bool
  ) -> Bool {
    var layoutChanged = false
    if iconName != self.iconName || fonts.icon != iconFont || icon.image == nil,
       let image = Self.symbolImage(iconName, font: fonts.icon) {
      let oldSize = icon.image?.size
      if animated, iconName != self.iconName {
        icon.setSymbolImage(image, contentTransition: .replace)
      } else {
        icon.image = image
      }
      if oldSize != image.size {
        layoutChanged = true
      }
    }
    self.iconName = iconName
    iconFont = fonts.icon

    let oldMeasuredSize = countText?.measuredSize
    let hadCount = countText != nil
    if let count {
      let label = ensureCountLabel()
      if label.isHidden {
        label.isHidden = false
        layoutChanged = true
      }
      if appliedCountAttributedText !== count.text {
        appliedCountAttributedText = count.text
        label.attributedText = count.text
      }
      if !hadCount || oldMeasuredSize != count.measuredSize {
        layoutChanged = true
      }
    } else if hadCount {
      if let label = countLabel {
        if !label.isHidden { label.isHidden = true }
        if appliedCountAttributedText != nil {
          appliedCountAttributedText = nil
          label.attributedText = nil
        }
      }
      layoutChanged = true
    }
    countText = count
    if self.color !== color {
      self.color = color
      applyColor()
    } else if countLabel != nil {
      applyColor()
    }
    if layoutChanged {
      setNeedsLayout()
    }
    return layoutChanged
  }

    private struct SymbolKey: Hashable {
      // periphery:ignore - used by synthesized Hashable conformance.
      let name: String
      // periphery:ignore - used by synthesized Hashable conformance.
      let font: UIFont
    }

  /// Every row shows the same handful of symbols at one font, so resolve each once.
  @MainActor private static var symbolImages: [SymbolKey: UIImage] = [:]

  private static func symbolImage(_ name: String, font: UIFont) -> UIImage? {
    let key = SymbolKey(name: name, font: font)
    if let cached = symbolImages[key] { return cached }
    let configuration = UIImage.SymbolConfiguration(font: font, scale: .medium)
    guard let image = UIImage(systemName: name, withConfiguration: configuration) else { return nil }
    if symbolImages.count > 64 { symbolImages.removeAll() }
    symbolImages[key] = image
    return image
  }

  func bounceIcon() {
    icon.addSymbolEffect(.bounce, options: .speed(1.5))
  }

  /// Scales the button up slightly while active, or dims it under Reduce Motion,
  /// as `accessibleScaleEffect` does for the SwiftUI buttons.
  func setActive(_ isActive: Bool, animated: Bool, reduceMotion: Bool) {
    let targetTransform: CGAffineTransform = (!reduceMotion && isActive)
      ? CGAffineTransform(scaleX: 1.05, y: 1.05)
      : .identity
    let targetAlpha: CGFloat = (reduceMotion && isActive) ? 0.8 : 1
    guard transform != targetTransform || icon.alpha != targetAlpha else { return }
    let changes = {
      self.transform = targetTransform
      self.icon.alpha = targetAlpha
    }
    if animated && !reduceMotion {
      UIView.animate(springDuration: 0.2, bounce: 0.15, animations: changes)
    } else {
      changes()
    }
  }

  private func applyColor() {
    let resolved = isEnabled ? color : .tertiaryLabel
    if icon.tintColor !== resolved {
      icon.tintColor = resolved
    }
    if let countLabel, countLabel.textColor !== resolved {
      countLabel.textColor = resolved
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let iconSize = icon.image?.size ?? icon.intrinsicContentSize
    let countSize = self.countSize
    let contentWidth = iconSize.width + (hasCount ? Self.iconSpacing + countSize.width : 0)
    let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
    let alignsLeft = (contentAlignment == .leading) != isRTL
    let startX = alignsLeft ? 0 : bounds.width - contentWidth
    if isRTL {
      let iconX = startX + contentWidth - iconSize.width
      let iconFrame = CGRect(
        x: iconX, y: (bounds.height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
      if icon.frame != iconFrame { icon.frame = iconFrame }
      if let countLabel, hasCount {
        let labelFrame = CGRect(
          x: startX, y: (bounds.height - countSize.height) / 2, width: countSize.width, height: countSize.height)
        if countLabel.frame != labelFrame { countLabel.frame = labelFrame }
      }
    } else {
      let iconFrame = CGRect(
        x: startX, y: (bounds.height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
      if icon.frame != iconFrame { icon.frame = iconFrame }
      if let countLabel, hasCount {
        let labelFrame = CGRect(
          x: startX + iconSize.width + Self.iconSpacing,
          y: (bounds.height - countSize.height) / 2, width: countSize.width, height: countSize.height)
        if countLabel.frame != labelFrame { countLabel.frame = labelFrame }
      }
    }
  }
}

// MARK: - Menu items

extension UIAction {
  /// A menu action that is disabled when `isEnabled` is false.
  convenience init(
    title: String, systemImage: String, isEnabled: Bool = true,
    identifier: String? = nil, handler: @escaping () -> Void
  ) {
    self.init(
      title: title, image: UIImage(systemName: systemImage),
      attributes: isEnabled ? [] : .disabled
    ) { _ in handler() }
    if let identifier { accessibilityIdentifier = identifier }
  }
}
#endif
