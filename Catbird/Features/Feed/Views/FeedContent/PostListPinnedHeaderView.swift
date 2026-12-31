//
//  PostListPinnedHeaderView.swift
//  Catbird
//
//  The view holding a post list's pinned header (the profile tab picker), and what goes
//  behind it while it is pinned, when rows scroll underneath it.
//

#if os(iOS)
import UIKit

/// Holds a post list's pinned header. While the header is pinned, rows scroll behind it:
/// - On iOS 26 and later the scroll view's soft top edge effect goes behind it, carried down by
///   a `UIScrollEdgeElementContainerInteraction`. The interaction is attached only while pinned:
///   it carries the effect down to the header wherever the header is, so at rest it would blur
  ///   everything above it. Profile tabs let this effect fade across the picker. Filter chips
  ///   keep a canvas behind the gaps between controls.
/// - Earlier systems have no edge effect, and the profile hides its navigation bar background,
///   so the header draws a bar material from the top of the screen to its own bottom, with a
///   hairline: a navigation bar with the header as its extension.
final class PostListPinnedHeaderView: UICollectionViewListCell {
    enum PinnedBackground {
      case canvas
      case scrollEdge
    }

    var pinnedBackground: PinnedBackground = .canvas

  private var isPinned = false
  private var barHeight: CGFloat = 0
  private var backdrop: UIVisualEffectView?
  private var hairline: UIView?
    private weak var themeManager: ThemeManager?
    private weak var observedScrollView: UIScrollView?
    private var backdropObserver: CatbirdUIKitBackdropObserver?

  /// - Parameters:
  ///   - barHeight: how far below the top of the scroll view the header pins.
    func update(
      isPinned: Bool,
      barHeight: CGFloat,
      scrollView: UIScrollView,
      themeManager: ThemeManager? = nil
    ) {
      self.themeManager = themeManager
      self.observedScrollView = scrollView
      ensureBackdropObserver()

      let useOpaque = CatbirdUIKitBackdrop.shouldUseOpaqueSurface(
        themeManager: themeManager,
        traitCollection: traitCollection
      )

      if #available(iOS 26.0, *), !useOpaque {
        // Installing the background can deliver a pending trait change. A refresh must see
        // the new pin state, even when the same header is reused across appearances.
        self.isPinned = isPinned
        self.barHeight = barHeight
        updateEdgeElementContainer(isPinned: isPinned, scrollView: scrollView)
        backdrop?.alpha = 0

        var background = UIBackgroundConfiguration.clear()
        if isPinned, pinnedBackground == .canvas {
          background.backgroundColor = CatbirdUIKitBackdrop.opaqueFillColor(
            themeManager: themeManager, traitCollection: traitCollection, surface: .canvas
          )
        }
        backgroundConfiguration = background
        return
      }
      if #available(iOS 26.0, *) {
        backgroundConfiguration = .clear()
        updateEdgeElementContainer(isPinned: false, scrollView: scrollView)
      }
    updateBackdrop(isPinned: isPinned, barHeight: barHeight)
  }

    private func ensureBackdropObserver() {
      guard backdropObserver == nil else { return }
      registerForTraitChanges([
        UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self
      ]) { (header: PostListPinnedHeaderView, _: UITraitCollection) in
        header.refreshBackdropAppearance()
      }
      backdropObserver = CatbirdUIKitBackdropObserver { [weak self] in
        self?.refreshBackdropAppearance()
      }
    }

    private func refreshBackdropAppearance() {
      if let scrollView = observedScrollView {
        update(
          isPinned: isPinned,
          barHeight: barHeight,
          scrollView: scrollView,
          themeManager: themeManager
        )
      }
      guard let backdrop else { return }
      CatbirdUIKitBackdrop.applyBackdrop(
        to: backdrop,
        style: .systemChromeMaterial,
        themeManager: themeManager,
        surface: .elevated
      )
      hairline?.backgroundColor = resolvedHairlineColor()
    }

    private func resolvedHairlineColor() -> UIColor {
      if CatbirdUIKitBackdrop.shouldUseOpaqueSurface(
        themeManager: themeManager,
        traitCollection: traitCollection
      ) {
        return CatbirdUIKitBackdrop.borderColor(
          themeManager: themeManager,
          traitCollection: traitCollection,
          role: .prominent
        )
      }
      return .separator
    }

  @available(iOS 26.0, *)
  private func updateEdgeElementContainer(isPinned: Bool, scrollView: UIScrollView) {
    let existing = interactions.filter { $0 is UIScrollEdgeElementContainerInteraction }
    if isPinned, existing.isEmpty {
      let interaction = UIScrollEdgeElementContainerInteraction()
      interaction.scrollView = scrollView
      interaction.edge = .top
      addInteraction(interaction)
    } else if !isPinned {
      existing.forEach(removeInteraction)
    }
  }

  private func updateBackdrop(isPinned: Bool, barHeight: CGFloat) {
    if barHeight != self.barHeight {
      self.barHeight = barHeight
      setNeedsLayout()
    }
      let needsCreation = backdrop == nil
      let pinStateChanged = isPinned != self.isPinned
    self.isPinned = isPinned
    let backdrop = self.backdrop ?? makeBackdrop()
      CatbirdUIKitBackdrop.applyBackdrop(
        to: backdrop,
        style: .systemChromeMaterial,
        themeManager: themeManager,
        surface: .elevated
      )
      hairline?.backgroundColor = resolvedHairlineColor()
      let targetAlpha: CGFloat = isPinned ? 1 : 0
      guard pinStateChanged || needsCreation || backdrop.alpha != targetAlpha else { return }
      if UIAccessibility.isReduceMotionEnabled {
        backdrop.alpha = targetAlpha
      } else {
        UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
          backdrop.alpha = targetAlpha
        }
    }
  }

  private func makeBackdrop() -> UIVisualEffectView {
      let backdrop = CatbirdUIKitBackdrop.makeView(
        style: .systemChromeMaterial,
        themeManager: themeManager,
        surface: .elevated
      )
    backdrop.isUserInteractionEnabled = false
    backdrop.alpha = 0
    let hairline = UIView()
      hairline.backgroundColor = resolvedHairlineColor()
    backdrop.contentView.addSubview(hairline)
    insertSubview(backdrop, at: 0)
    self.backdrop = backdrop
    self.hairline = hairline
    setNeedsLayout()
    return backdrop
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let backdrop, let hairline else { return }
    // Up to the top of the screen, over the bars, which draw no background of their own here.
    backdrop.frame = CGRect(x: 0, y: -barHeight, width: bounds.width, height: bounds.height + barHeight)
    let thickness = 1 / max(1, traitCollection.displayScale)
    hairline.frame = CGRect(x: 0, y: backdrop.bounds.height - thickness, width: bounds.width, height: thickness)
    sendSubviewToBack(backdrop)
  }
}
#endif
