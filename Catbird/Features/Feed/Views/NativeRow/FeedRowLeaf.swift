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
    // periphery:ignore - used by synthesized Hashable conformance.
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
    /// The row let go of the view, and with it of what the reader opened in it.
    let onRelease: () -> Void
  }

  // MARK: - Leaf Heights

  /// The heights of SwiftUI views in feed rows, measured before the row is laid out so that the row has
  /// its final height when it scrolls in.
  ///
  /// A view on screen can outgrow the height it started with, for example when the reader opens a muted
  /// quote in it. A row that scrolls back starts such a view over, so that height holds only while the
  /// view is there.
  @MainActor
  final class FeedRowLeafHeights {
    struct Key: Hashable {
      let id: FeedRowLeafID
      let width: CGFloat
      // periphery:ignore - used by synthesized Hashable conformance.
      let signature: FeedPostContentSignature
      /// `ModerationRevealStore.generation`: a gate starts from the choice recorded there.
      // periphery:ignore - used by synthesized Hashable conformance.
      let revealGeneration: Int
      /// The window size embeds size their media against.
      // periphery:ignore - used by synthesized Hashable conformance.
      let viewportWidth: CGFloat
      // periphery:ignore - used by synthesized Hashable conformance.
      let viewportHeight: CGFloat
    }

    /// The height of a view on screen that is not the height it started with.
    private struct Current {
      let width: CGFloat
      let initial: CGFloat
      let height: CGFloat
    }

    private static let capacity = 1024
    private var heights: [Key: CGFloat] = [:]
    private var current: [FeedRowLeafID: Current] = [:]
    private lazy var sizer: UIHostingController<AnyView> = {
      let controller = UIHostingController(rootView: AnyView(EmptyView()))
      controller.safeAreaRegions = []
      return controller
    }()

    func height(of view: AnyView, key: Key, traits: UITraitCollection?) -> CGFloat {
      let initial = initialHeight(of: view, key: key, traits: traits)
      guard let shown = current[key.id], shown.width == key.width, shown.initial == initial else { return initial }
      return shown.height
    }

    private func initialHeight(of view: AnyView, key: Key, traits: UITraitCollection?) -> CGFloat {
      if let known = heights[key] { return known }
      if let traits {
        sizer.traitOverrides.preferredContentSizeCategory = traits.preferredContentSizeCategory
        sizer.traitOverrides.horizontalSizeClass = traits.horizontalSizeClass
        sizer.traitOverrides.legibilityWeight = traits.legibilityWeight
      }
      sizer.rootView = AnyView(view.fixedSize(horizontal: false, vertical: true))
      let size = sizer.sizeThatFits(in: CGSize(width: key.width, height: .greatestFiniteMagnitude))
      sizer.rootView = AnyView(EmptyView())
      let height = Self.wholePixels(size.height, scale: traits?.displayScale ?? 1)
      store(height, for: key)
      return height
    }

    /// Records the height a view on screen has now, and returns it in whole pixels.
    func record(_ height: CGFloat, for key: Key, scale: CGFloat) -> CGFloat {
      let height = Self.wholePixels(height, scale: scale)
      if let initial = heights[key], abs(initial - height) > 0.5 {
        current[key.id] = Current(width: key.width, initial: initial, height: height)
      } else {
        current[key.id] = nil
      }
      return height
    }

    /// The view is gone. If it had outgrown its first height, the next one is measured again: it starts
    /// closed, or with what has loaded since.
    func release(_ key: Key) {
      if current.removeValue(forKey: key.id) != nil { heights[key] = nil }
    }

    /// Forgets the measured heights: text, settings or the window changed.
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
      if let previous = self.content, previous.id != content.id {
        naturalHeight = nil
        previous.onRelease()
      }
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
      let released = content
      content = nil
      naturalHeight = nil
      host?.removeFromSuperview()
      host = nil
      isHidden = true
      released?.onRelease()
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
