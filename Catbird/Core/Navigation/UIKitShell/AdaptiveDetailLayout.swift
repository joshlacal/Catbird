#if os(iOS)
  import CoreGraphics

  /// A raw display division reported by the system (`ReservedRegion` of kind `.division`).
  struct AdaptiveDetailDivision: Equatable, Sendable {
    var frame: CGRect
    var isActive: Bool
  }

  /// The space a tab's navigation container has, and where a fold divides it.
  struct AdaptiveDetailLayout: Equatable {
    /// Two panes need room for two phone-width columns.
    static let minimumSplitWidth: CGFloat = 800

    /// The band around the container's centre a fold has to cross to count as
    /// dividing the two panes. A division elsewhere belongs to some other layout.
    private static let centredFoldBand: ClosedRange<CGFloat> = 0.35...0.65

    var width: CGFloat = 0
    /// A division that runs top to bottom through the container, in the
    /// container's coordinate space. It has no width while the device is flat.
    var fold: CGRect?

    init() {}

    init(width: CGFloat, fold: CGRect? = nil) {
      self.width = width.isFinite ? max(0, width.rounded()) : 0
      self.fold = fold.map { Self.normalizedFold(AdaptiveDetailDivision(frame: $0, isActive: $0.width > 0)) }
    }

    // periphery:ignore - AdaptiveDetailNavigationTests supplies active, inactive and horizontal divisions.
    init(width: CGFloat, division: AdaptiveDetailDivision?) {
      let containerWidth = width.isFinite ? max(0, width.rounded()) : 0
      self.width = containerWidth
      self.fold = division.flatMap { Self.selectVerticalFold(from: [$0], containerWidth: containerWidth) }
    }

    /// Resolves a division region into the integral pane-split band.
    ///
    /// - An inactive division (a flat unfolded display queried via
    ///   `.includeInactive`) still includes interactive-content `margins` in its
    ///   `frame` (e.g. 41pt on iPhone Duo). While the display is flat, the panes
    ///   meet at a hairline along its zero-width centreline (`midX`) with no gap.
    /// - An active division (a partly folded display) reserves its full outward-
    ///   rounded width so neither pane sits inside the curved hinge.
    static func normalizedFold(_ division: AdaptiveDetailDivision) -> CGRect {
      let rect = division.frame
      guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else {
        return .zero
      }
      let minY = rect.minY.rounded(.down)
      let height = max(0, rect.height.rounded())
      guard division.isActive, rect.width > 0 else {
        let centreX = (rect.width > 0 ? rect.midX : rect.minX).rounded(.down)
        return CGRect(x: centreX, y: minY, width: 0, height: height)
      }
      let minX = rect.minX.rounded(.down)
      let maxX = rect.maxX.rounded(.up)
      return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: height)
    }

    /// Picks the vertical division (if any) from a list of divisions,
    /// preferring one that sits inside the centred split band.
    static func selectVerticalFold(from divisions: [AdaptiveDetailDivision], containerWidth: CGFloat) -> CGRect? {
      let vertical =
        divisions
        .filter { $0.frame.height > $0.frame.width && $0.frame.height > 0 }
        .map(Self.normalizedFold)
      if containerWidth > 0, let centred = vertical.first(where: { isCentredFold($0, in: containerWidth) }) {
        return centred
      }
      return vertical.first
    }

    private static func isCentredFold(_ fold: CGRect, in width: CGFloat) -> Bool {
      guard width > 0,
        fold.height > fold.width,
        fold.minX > 0,
        fold.maxX < width
      else { return false }
      return Self.centredFoldBand.contains(fold.midX / width)
    }

    // periphery:ignore - AdaptiveDetailNavigationTests checks the default split threshold at 799 and 800 points.
    var fitsTwoPanes: Bool { width >= Self.minimumSplitWidth }

    private var centredFold: CGRect? {
      guard let fold, Self.isCentredFold(fold, in: width) else { return nil }
      return fold
    }

    /// The leading pane ends at the fold when there is one, so each pane sits on
    /// its own half of the display; otherwise the panes share the width equally.
    var listWidth: CGFloat {
      centredFold?.minX ?? (width / 2).rounded(.down)
    }

    /// The strip a partly folded display curves through. Nothing is placed in it.
    var foldWidth: CGFloat {
      centredFold?.width ?? 0
    }
  }
#endif
