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
  var isBookmarked: Bool = false
  var showsBookmark: Bool = false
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
    let sizeScale: CGFloat
    let design: String
    let dynamicType: Bool
    let limit: String?
    let contentSize: String
    let kerning: CGFloat
    let boldText: Bool
  }

  @MainActor private static var cache: (key: CacheKey, fonts: FeedActionBarFonts)?

  @MainActor private init(fontManager: FontManager, boldText: Bool) {
    icon = Self.font(
      fontManager, size: Typography.Size.callout, weight: boldText ? .bold : .semibold,
      textStyle: .callout, monospacedDigits: false)
    count = Self.font(
      fontManager, size: Typography.Size.caption, weight: boldText ? .heavy : .bold,
      textStyle: .caption1, monospacedDigits: true)
    countKerning = fontManager.letterSpacingValue
  }

  @MainActor private static func font(
    _ fontManager: FontManager, size: CGFloat, weight: UIFont.Weight,
    textStyle: UIFont.TextStyle, monospacedDigits: Bool
  ) -> UIFont {
    AppUIFont.font(fontManager, size: size, weight: weight, textStyle: textStyle, monospacedDigits: monospacedDigits)
  }
}

/// A count as a button of the row draws it: the label's text and its measured size. Measuring
/// once, possibly off the main actor ahead of display, keeps text measurement out of layout.
/// `@unchecked Sendable`: an immutable value; the attributed string and its font are never
/// mutated after `init` builds them.
struct FeedActionBarCountText: @unchecked Sendable {
  private struct MeasurementKey: Hashable {
    let text: String
    let fontName: String
    let fontSize: CGFloat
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
  let sendViaChat: () -> Void
  let copyLink: () -> Void
  let moreSharing: () -> Void
  let toggleBookmark: (() -> Void)?

  init(
    reply: @escaping () -> Void,
    toggleRepost: @escaping () -> Void,
    quote: @escaping () -> Void,
    toggleLike: @escaping () -> Void,
    sendViaChat: @escaping () -> Void,
    copyLink: @escaping () -> Void,
    moreSharing: @escaping () -> Void,
    toggleBookmark: (() -> Void)? = nil
  ) {
    self.reply = reply
    self.toggleRepost = toggleRepost
    self.quote = quote
    self.toggleLike = toggleLike
    self.sendViaChat = sendViaChat
    self.copyLink = copyLink
    self.moreSharing = moreSharing
    self.toggleBookmark = toggleBookmark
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
  private let bookmarkButton = FeedActionBarButton(iconName: "bookmark")
  private let shareButton = FeedActionBarButton(iconName: "square.and.arrow.up")
  private var state: FeedActionBarState?

  // Matches the SwiftUI row: 3pt leading and 12pt trailing padding, 8pt spacing.
  private static let leadingInset: CGFloat = 3
  private static let trailingInset: CGFloat = 12
  private static let spacing: CGFloat = 8

  override init(frame: CGRect) {
    super.init(frame: frame)
    for button in [replyButton, repostButton, likeButton, bookmarkButton, shareButton] {
      addSubview(button)
    }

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

    bookmarkButton.accessibilityIdentifier = "bookmarkButton"
    bookmarkButton.contentAlignment = .trailing
    bookmarkButton.isHidden = true
    bookmarkButton.addAction(UIAction { [weak self] _ in self?.actions?.toggleBookmark?() }, for: .primaryActionTriggered)

    shareButton.accessibilityIdentifier = "shareButton"
    shareButton.accessibilityLabel = String(localized: "Share post", comment: "Accessibility label for the Share post button")
    shareButton.contentAlignment = .trailing
    shareButton.showsMenuAsPrimaryAction = true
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

    replyButton.configure(
      iconName: "bubble.left", count: text(new.replyCount, counts?.reply), color: .secondaryLabel,
      fonts: new.fonts, animated: false)
    replyButton.isEnabled = !new.isReplyDisabled
    replyButton.accessibilitySpec = .reply(count: new.replyCount)

    repostButton.configure(
      iconName: "arrow.2.squarepath", count: text(new.repostCount, counts?.repost),
      color: new.isReposted ? .systemGreen : .secondaryLabel, fonts: new.fonts, animated: false)
    repostButton.accessibilitySpec = .repost(isReposted: new.isReposted, count: new.repostCount)

    likeButton.configure(
      iconName: new.isLiked ? "heart.fill" : "heart", count: text(new.likeCount, counts?.like),
      color: new.isLiked ? .systemRed : .secondaryLabel, fonts: new.fonts, animated: animates)
    likeButton.accessibilitySpec = .like(isLiked: new.isLiked, count: new.likeCount)
    if animates, old?.isLiked == false, new.isLiked {
      likeButton.bounceIcon()
    }
    likeButton.setActive(new.isLiked, animated: old?.postURI == new.postURI, reduceMotion: new.reduceMotion)

    bookmarkButton.isHidden = !new.showsBookmark
    if new.showsBookmark {
      bookmarkButton.configure(
        iconName: new.isBookmarked ? "bookmark.fill" : "bookmark",
        count: nil,
        color: new.isBookmarked ? (tintColor ?? .label) : .secondaryLabel,
        fonts: new.fonts,
        animated: animates
      )
      bookmarkButton.accessibilitySpec = .bookmark(isBookmarked: new.isBookmarked)
    }

    shareButton.configure(
      iconName: "square.and.arrow.up", count: nil, color: .secondaryLabel,
      fonts: new.fonts, animated: false)
    shareButton.isEnabled = new.isShareEnabled

    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let height = bounds.height
    let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
    let shareWidth = shareButton.minimumWidth
    let shareX = isRTL ? Self.trailingInset : bounds.width - Self.trailingInset - shareWidth
    shareButton.frame = CGRect(
      x: shareX, y: (height - shareButton.minimumHeight) / 2,
      width: shareWidth, height: shareButton.minimumHeight)

    let trailingReservedWidth: CGFloat
    if !bookmarkButton.isHidden {
      let bookmarkWidth = bookmarkButton.minimumWidth
      let bookmarkX = isRTL
        ? shareX + shareWidth + Self.spacing
        : shareX - Self.spacing - bookmarkWidth
      bookmarkButton.frame = CGRect(
        x: bookmarkX, y: (height - bookmarkButton.minimumHeight) / 2,
        width: bookmarkWidth, height: bookmarkButton.minimumHeight)
      trailingReservedWidth = shareWidth + Self.spacing + bookmarkWidth
    } else {
      bookmarkButton.frame = .zero
      trailingReservedWidth = shareWidth
    }

    // Reply, repost and like each take an equal leading-aligned slot of what is left.
    let slots = [replyButton, repostButton, likeButton]
    let available = bounds.width - Self.trailingInset - trailingReservedWidth - Self.spacing - Self.leadingInset
      - Self.spacing * CGFloat(slots.count - 1)
    let slotWidth = max(0, available / CGFloat(slots.count))
    for (index, button) in slots.enumerated() {
      let width = min(slotWidth, button.fittingWidth)
      let x: CGFloat
      if isRTL {
        x = bounds.width - Self.leadingInset - CGFloat(index) * (slotWidth + Self.spacing) - width
      } else {
        x = Self.leadingInset + CGFloat(index) * (slotWidth + Self.spacing)
      }
      button.frame = CGRect(
        x: x, y: (height - button.minimumHeight) / 2, width: width, height: button.minimumHeight)
    }
  }

  private func repostMenuItems() -> [UIMenuElement] {
    guard let state else { return [] }
    return [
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
      },
    ]
  }

  private func shareMenuItems() -> [UIMenuElement] {
    guard let state else { return [] }
    return [
      UIAction(
        title: String(localized: "Send via Chat", comment: "Share menu action to send a post in Bluesky Chat"),
        systemImage: "bubble.left.and.bubble.right",
        isEnabled: state.canSendViaChat,
        identifier: "shareToBlueskyChat"
      ) { [weak self] in
        self?.actions?.sendViaChat()
      },
      UIAction(
        title: String(localized: "Copy Link", comment: "Share menu action to copy a post URL"),
        systemImage: "link",
        isEnabled: state.canCopyLink,
        identifier: "copyPostLink"
      ) { [weak self] in
        self?.actions?.copyLink()
      },
      UIAction(
        title: String(localized: "More…", comment: "Share menu action opening the system share sheet"),
        systemImage: "square.and.arrow.up",
        identifier: "morePostSharing"
      ) {
        [weak self] in
        self?.actions?.moreSharing()
      },
    ]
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

  fileprivate static func bookmarkAccessibilityLabel(isBookmarked: Bool) -> String {
    isBookmarked
      ? String(localized: "Remove Bookmark", comment: "Accessibility label for the Bookmark button when already bookmarked")
      : String(localized: "Bookmark", comment: "Accessibility label for the Bookmark button")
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
    case bookmark(isBookmarked: Bool)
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
  private let countLabel = UILabel()
  private var iconName: String
  private var iconFont: UIFont?
  private var color: UIColor = .secondaryLabel
  /// The count shown, measured when it was built; layout sizes the label from it instead of
  /// measuring the label's text.
  private var countText: FeedActionBarCountText?
  private var hasCount: Bool { countText != nil }
  var countLabelForTesting: UILabel { countLabel }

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
        case .bookmark(let isBookmarked):
          resolved = FeedActionBarView.bookmarkAccessibilityLabel(isBookmarked: isBookmarked)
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
  var minimumWidth: CGFloat { hasCount ? 46 : 36 }
  let minimumHeight: CGFloat = 32
  private static let iconSpacing: CGFloat = 4

  init(iconName: String) {
    self.iconName = iconName
    super.init(frame: .zero)
    icon.contentMode = .center
    icon.isUserInteractionEnabled = false
    countLabel.isUserInteractionEnabled = false
    countLabel.numberOfLines = 1
    addSubview(icon)
    addSubview(countLabel)
    isAccessibilityElement = true
    accessibilityTraits = .button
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

  func configure(
    iconName: String, count: FeedActionBarCountText?, color: UIColor, fonts: FeedActionBarFonts, animated: Bool
  ) {
    if iconName != self.iconName || fonts.icon != iconFont || icon.image == nil,
       let image = Self.symbolImage(iconName, font: fonts.icon) {
      if animated, iconName != self.iconName {
        icon.setSymbolImage(image, contentTransition: .replace)
      } else {
        icon.image = image
      }
    }
    self.iconName = iconName
    iconFont = fonts.icon

    if let count {
      if countLabel.isHidden { countLabel.isHidden = false }
      if countLabel.attributedText !== count.text {
        countLabel.attributedText = count.text
      }
    } else {
      if !countLabel.isHidden { countLabel.isHidden = true }
      if countLabel.attributedText != nil { countLabel.attributedText = nil }
    }
    countText = count
    self.color = color
    applyColor()
    setNeedsLayout()
  }

  private struct SymbolKey: Hashable {
    let name: String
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
    if countLabel.textColor !== resolved {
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
      icon.frame = CGRect(
        x: iconX, y: (bounds.height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
      countLabel.frame = CGRect(
        x: startX, y: (bounds.height - countSize.height) / 2, width: countSize.width, height: countSize.height)
    } else {
      icon.frame = CGRect(
        x: startX, y: (bounds.height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
      countLabel.frame = CGRect(
        x: startX + iconSize.width + Self.iconSpacing,
        y: (bounds.height - countSize.height) / 2, width: countSize.width, height: countSize.height)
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
