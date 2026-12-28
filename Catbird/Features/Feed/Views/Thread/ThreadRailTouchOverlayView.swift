//
//  ThreadRailTouchOverlayView.swift
//  Catbird
//
//  UIKit overlay on `ThreadRowCell` giving every vertical thread connector rail a 44pt
//  touch strip via `point(inside:with:)` while strictly yielding to the avatar and body links.
//

#if os(iOS)
  import UIKit

  @MainActor
  final class ThreadRailTouchOverlayView: UIView {
    private var metrics: ThreadRowMetrics?
    private var fontManager: FontManager?
    private var onToggleBranchCollapse: ((String) -> Void)?
    private var onHighlightBranch: ((String?) -> Void)?
    private var isHighlighting = false

    private lazy var tapGesture: UITapGestureRecognizer = {
      let recognizer = UITapGestureRecognizer(target: self, action: #selector(self.handleTap(_:)))
      recognizer.cancelsTouchesInView = true
      return recognizer
    }()

    private lazy var longPressGesture: UILongPressGestureRecognizer = {
      let recognizer = UILongPressGestureRecognizer(
        target: self,
        action: #selector(self.handleLongPress(_:))
      )
      recognizer.minimumPressDuration = 0.3
      recognizer.cancelsTouchesInView = true
      return recognizer
    }()

    override init(frame: CGRect) {
      super.init(frame: frame)
      self.backgroundColor = .clear
      self.isAccessibilityElement = false
      self.tapGesture.require(toFail: self.longPressGesture)
      self.addGestureRecognizer(self.tapGesture)
      self.addGestureRecognizer(self.longPressGesture)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    func configure(
      metrics: ThreadRowMetrics?,
      fontManager: FontManager? = nil,
      onToggleBranchCollapse: ((String) -> Void)?,
      onHighlightBranch: ((String?) -> Void)?
    ) {
      self.metrics = metrics
      self.fontManager = fontManager
      self.onToggleBranchCollapse = onToggleBranchCollapse
      self.onHighlightBranch = onHighlightBranch
      self.isUserInteractionEnabled =
        metrics != nil && (onToggleBranchCollapse != nil || onHighlightBranch != nil)
    }

    func reset() {
      if self.isHighlighting {
        self.isHighlighting = false
        self.onHighlightBranch?(nil)
      }
      self.metrics = nil
      self.fontManager = nil
      self.onToggleBranchCollapse = nil
      self.onHighlightBranch = nil
      self.isUserInteractionEnabled = false
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      guard self.isUserInteractionEnabled, let zone = self.resolvedZone(at: point) else {
        return false
      }
      let canHandleTap = zone.canCollapse && self.onToggleBranchCollapse != nil
      let canHandleHighlight = zone.canHighlight && self.onHighlightBranch != nil
      return canHandleTap || canHandleHighlight
    }

    /// Exposed for unit tests to verify rail hit-testing against avatar & body exclusions.
    func hitZone(at point: CGPoint) -> ThreadRailHitZone? {
      self.resolvedZone(at: point)
    }

    private func resolvedZone(at point: CGPoint) -> ThreadRailHitZone? {
      guard let metrics = self.metrics else { return nil }
      let columnWidth: CGFloat
      let columnOriginX: CGFloat
      if self.traitCollection.horizontalSizeClass == .regular, let fontManager = self.fontManager {
        let measured = Measure.width(
          for: .feed,
          fontManager: fontManager,
          contentSize: self.traitCollection.preferredContentSizeCategory
        )
        columnWidth = min(self.bounds.width, measured)
        columnOriginX = max(0, (self.bounds.width - columnWidth) / 2)
      } else {
        columnWidth = self.bounds.width
        columnOriginX = 0
      }
      let localX = point.x - columnOriginX
      guard localX >= 0, localX <= columnWidth else { return nil }
      let localPoint = CGPoint(x: localX, y: point.y)
      let isRTL = self.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let zones = ThreadRailHitGeometry.zones(
        for: metrics,
        rowHeight: self.bounds.height,
        rowWidth: columnWidth,
        isRTL: isRTL
      )
      return ThreadRailHitGeometry.hitZone(at: localPoint, in: zones)
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
      guard recognizer.state == .ended else { return }
      let location = recognizer.location(in: self)
      guard let zone = self.resolvedZone(at: location),
        zone.canCollapse,
        let onToggleBranchCollapse = self.onToggleBranchCollapse
      else {
        return
      }
      onToggleBranchCollapse(zone.ownerID)
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
      guard let onHighlightBranch = self.onHighlightBranch else { return }
      switch recognizer.state {
      case .began:
        let location = recognizer.location(in: self)
        guard let zone = self.resolvedZone(at: location), zone.canHighlight else { return }
        self.isHighlighting = true
        PlatformHaptics.light()
        onHighlightBranch(zone.ownerID)
      case .ended, .cancelled, .failed:
        if self.isHighlighting {
          self.isHighlighting = false
          onHighlightBranch(nil)
        }
      default:
        break
      }
    }
  }
#endif
