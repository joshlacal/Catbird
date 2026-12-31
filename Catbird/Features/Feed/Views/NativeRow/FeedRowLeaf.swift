#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Row Sections

  /// Which post of a feed row: its own, the parent above it, or one further up the thread.
  struct FeedRowSection: Hashable, Sendable {
    let index: Int

    static let main = Self(index: 0)
    static let parent = Self(index: 1)

    /// The post or notice at `position` above the parent, counted from the top of the row.
    static func earlier(_ position: Int) -> Self { Self(index: position + 2) }
  }

  // MARK: - Row Leaves

  /// Where a small SwiftUI view stands in a feed row.
  ///
  /// The row, its posts and their common embeds are UIKit. What few posts show, and what must look and
  /// behave as it does on every other screen (moderation notices, label chips, blocked and unavailable
  /// posts, unusual embeds, web players), is the same SwiftUI view those screens use, in a frame the
  /// row's layout gives it.
  enum FeedRowLeafSlot: Hashable, Sendable, CaseIterable {
    /// In place of the whole post: a hidden or collapsed one.
    case post
    /// Above a hidden post the reader chose to show.
    case banner
    /// In place of everything beside the avatar: a blocked or unreadable post.
    case card
    case topic
    /// The bar that conceals a post's words and embed.
    case gate
    case labels
    case embed
  }

  struct FeedRowLeafID: Hashable, Sendable {
    let postID: String
    let section: FeedRowSection
    let slot: FeedRowLeafSlot
    /// What the slot shows, when it can show more than one thing for a post.
    var variant = ""
  }

  extension FeedPostTranslator.Key {
    /// The leaf that stands in `slot` of this post.
    func leaf(_ slot: FeedRowLeafSlot, variant: String = "") -> FeedRowLeafID {
      FeedRowLeafID(postID: postID, section: section, slot: slot, variant: variant)
    }
  }

  /// One SwiftUI view of a feed row, with everything it reads from the environment applied.
  struct FeedRowLeafContent {
    let id: FeedRowLeafID
    let view: AnyView
    /// The view is drawn at another height than the row's layout gives it.
    let onHeightChange: (CGFloat) -> Void
  }

  // MARK: - Leaf Heights

  /// The heights of SwiftUI views in feed rows, measured before the row is laid out so that the row has
  /// its final height when it scrolls in.
  @MainActor
  final class FeedRowLeafHeights {
    struct Key: Hashable {
      let id: FeedRowLeafID
      let width: CGFloat
      let signature: FeedPostContentSignature
      /// `ModerationRevealStore.generation`: a gate starts from the choice recorded there.
      let revealGeneration: Int
    }

    private static let capacity = 1024
    private var heights: [Key: CGFloat] = [:]
    private lazy var sizer: UIHostingController<AnyView> = {
      let controller = UIHostingController(rootView: AnyView(EmptyView()))
      controller.safeAreaRegions = []
      return controller
    }()

    func height(of content: FeedRowLeafContent, key: Key, traits: UITraitCollection?) -> CGFloat {
      if let known = heights[key] { return known }
      if let traits {
        sizer.traitOverrides.preferredContentSizeCategory = traits.preferredContentSizeCategory
        sizer.traitOverrides.horizontalSizeClass = traits.horizontalSizeClass
        sizer.traitOverrides.legibilityWeight = traits.legibilityWeight
      }
      sizer.rootView = AnyView(content.view.fixedSize(horizontal: false, vertical: true))
      let size = sizer.sizeThatFits(in: CGSize(width: key.width, height: .greatestFiniteMagnitude))
      sizer.rootView = AnyView(EmptyView())
      let height = Self.wholePixels(size.height, scale: traits?.displayScale ?? 1)
      store(height, for: key)
      return height
    }

    /// Records the height a view on screen has now. Returns whether the row needs a new layout for it.
    func record(_ height: CGFloat, for key: Key, scale: CGFloat) -> Bool {
      let height = Self.wholePixels(height, scale: scale)
      guard abs((heights[key] ?? -1) - height) > 0.5 else { return false }
      store(height, for: key)
      return true
    }

    func removeAll() { heights.removeAll(keepingCapacity: true) }

    private func store(_ height: CGFloat, for key: Key) {
      if heights[key] == nil, heights.count >= Self.capacity { heights.removeAll(keepingCapacity: true) }
      heights[key] = height
    }

    private static func wholePixels(_ height: CGFloat, scale: CGFloat) -> CGFloat {
      guard height.isFinite, height > 0 else { return 0 }
      let scale = max(scale, 1)
      return ceil(height * scale - 0.01) / scale
    }
  }

  // MARK: - Leaf View

  /// Draws one SwiftUI view of a feed row at the frame the row's layout gives it.
  final class FeedRowLeafView: UIView {
    private var host: (UIView & UIContentView)?
    private var content: FeedRowLeafContent?
    /// The height SwiftUI last gave the view, which the row's layout must follow.
    private var naturalHeight: CGFloat?

    var leafID: FeedRowLeafID? { content?.id }

    func show(_ content: FeedRowLeafContent) {
      if self.content?.id != content.id { naturalHeight = nil }
      self.content = content
      let configuration = UIHostingConfiguration {
        FeedRowLeafRoot(id: content.id, content: content.view) { [weak self] height in
          self?.naturalHeightDidChange(height, id: content.id)
        }
      }
      .margins(.all, 0)
      if let host {
        host.configuration = configuration
      } else {
        let host = configuration.makeContentView()
        host.frame = bounds
        addSubview(host)
        self.host = host
      }
      isHidden = false
    }

    /// Lets go of the view, which stops anything it plays.
    func clear() {
      content = nil
      naturalHeight = nil
      host?.removeFromSuperview()
      host = nil
      isHidden = true
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if let host, host.frame != bounds { host.frame = bounds }
      // A row configured again starts from the height measured for it, which this view may have outgrown.
      if let naturalHeight, abs(naturalHeight - bounds.height) > 1 { content?.onHeightChange(naturalHeight) }
    }

    private func naturalHeightDidChange(_ height: CGFloat, id: FeedRowLeafID) {
      guard let content, content.id == id, height > 0 else { return }
      naturalHeight = height
      content.onHeightChange(height)
    }
  }

  private struct FeedRowLeafRoot: View {
    let id: FeedRowLeafID
    let content: AnyView
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
      content
        .id(id)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          onHeightChange($0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }
  }
#endif
