//
//  FloatingGlassSegmentedControl.swift
//  Catbird
//
//  Floating iOS 26+ UIKit Liquid Glass capsule wrapping a native UISegmentedControl.
//

#if os(iOS) && compiler(>=6.2)
import SwiftUI
import UIKit

/// UIKit container that renders an interactive Liquid Glass capsule (`UIGlassEffect`)
/// around a native `UISegmentedControl`.
///
/// Design notes:
/// - Uses `UICornerConfiguration.capsule()` without `clipsToBounds` so `UIVisualEffectView`
///   keeps its native Liquid Glass edge refraction and outer floating drop shadow.
/// - Leaves `UISegmentedControl`'s default images, background, blur, and foreground color
///   untouched so iOS 26/27 preserves the native interactive sliding capsule thumb, contrast
///   adaptation, Reduce Transparency, and Light/Dark diffusion. (Setting an empty `.normal`
///   background image puts `UISegmentedControl` into legacy image mode and removes the sliding
///   selection pill.)
/// - Resolves segment title fonts through `AppUIFont.font(...)` so `FontManager` preferences
///   (font family, size scale, Bold Text, and Dynamic Type cap) apply consistently.
/// - Pins `UISegmentedControl` edge-to-edge inside `glassView.contentView` so the segmented
///   control's own native thumb inset aligns directly inside the single glass capsule with no
///   double-capsule rim.
@available(iOS 26.0, *)
final class FloatingGlassSegmentedControlView: UIView {
  private struct TypographyKey: Equatable {
    let managerID: ObjectIdentifier
    let generation: Int
    let sizeScale: CGFloat
    let designOrdinal: UInt8
    let dynamicTypeEnabled: Bool
    let dynamicTypeLimitOrdinal: UInt8
    let contentSizeCategory: UIContentSizeCategory
    let boldText: Bool
  }

  let glassView: UIVisualEffectView
  let segmentedControl: UISegmentedControl

  private(set) var currentTitles: [String] = []
  private(set) var isApplyingExternalUpdate = false

  private weak var lastFontManager: FontManager?
  private var lastExplicitContentSizeCategory: UIContentSizeCategory?
  private var lastExplicitLegibilityWeight: LegibilityWeight?
  private var lastTypographyKey: TypographyKey?
  private var currentSelectedTitleFont: UIFont?

  override init(frame: CGRect) {
    let glassEffect = UIGlassEffect(style: .regular)
    glassEffect.isInteractive = true
    self.glassView = UIVisualEffectView(effect: glassEffect)
    self.segmentedControl = UISegmentedControl(items: [])

    super.init(frame: frame)

    backgroundColor = .clear
    isOpaque = false

    glassView.translatesAutoresizingMaskIntoConstraints = false
    glassView.cornerConfiguration = .capsule()
    addSubview(glassView)

    segmentedControl.translatesAutoresizingMaskIntoConstraints = false
    glassView.contentView.addSubview(segmentedControl)

    NSLayoutConstraint.activate([
      glassView.topAnchor.constraint(equalTo: topAnchor),
      glassView.bottomAnchor.constraint(equalTo: bottomAnchor),
      glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
      glassView.trailingAnchor.constraint(equalTo: trailingAnchor),

      segmentedControl.topAnchor.constraint(equalTo: glassView.contentView.topAnchor),
      segmentedControl.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor),
      segmentedControl.leadingAnchor.constraint(equalTo: glassView.contentView.leadingAnchor),
      segmentedControl.trailingAnchor.constraint(equalTo: glassView.contentView.trailingAnchor),
    ])

    registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (self: Self, _) in
      if let fontManager = self.lastFontManager {
        self.applyTypography(
          fontManager: fontManager,
          preferredContentSizeCategory: self.lastExplicitContentSizeCategory,
          legibilityWeight: self.lastExplicitLegibilityWeight
        )
      }
      self.invalidateIntrinsicContentSize()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var intrinsicContentSize: CGSize {
    let controlSize = segmentedControl.intrinsicContentSize
    let width = controlSize.width == UIView.noIntrinsicMetric
      ? UIView.noIntrinsicMetric
      : ceil(controlSize.width)
    let baseHeight = controlSize.height == UIView.noIntrinsicMetric ? 0 : controlSize.height
    let titleMinHeight = (currentSelectedTitleFont?.lineHeight ?? 0) + Space.md
    let height = max(ControlHeight.minHitTarget, ceil(max(baseHeight, titleMinHeight)))
    return CGSize(width: width, height: height)
  }

  func configure(
    titles: [String],
    selectedIndex: Int?,
    accessibilityIdentifier: String?,
    accessibilityLabel: String?,
    fontManager: FontManager? = nil,
    preferredContentSizeCategory: UIContentSizeCategory? = nil,
    legibilityWeight: LegibilityWeight? = nil
  ) {
    isApplyingExternalUpdate = true
    defer { isApplyingExternalUpdate = false }

    if titles != currentTitles {
      currentTitles = titles
      segmentedControl.removeAllSegments()
      for (index, title) in titles.enumerated() {
        segmentedControl.insertSegment(withTitle: title, at: index, animated: false)
      }
      invalidateIntrinsicContentSize()
    }

    let targetIndex: Int
    if let selectedIndex, selectedIndex >= 0, selectedIndex < segmentedControl.numberOfSegments {
      targetIndex = selectedIndex
    } else {
      targetIndex = UISegmentedControl.noSegment
    }

    if segmentedControl.selectedSegmentIndex != targetIndex {
      segmentedControl.selectedSegmentIndex = targetIndex
    }

    if segmentedControl.accessibilityIdentifier != accessibilityIdentifier {
      segmentedControl.accessibilityIdentifier = accessibilityIdentifier
    }
    if segmentedControl.accessibilityLabel != accessibilityLabel {
      segmentedControl.accessibilityLabel = accessibilityLabel
    }

    if let fontManager {
      applyTypography(
        fontManager: fontManager,
        preferredContentSizeCategory: preferredContentSizeCategory,
        legibilityWeight: legibilityWeight
      )
    }
  }

  func applyTypography(
    fontManager: FontManager,
    preferredContentSizeCategory: UIContentSizeCategory? = nil,
    legibilityWeight: LegibilityWeight? = nil
  ) {
    lastFontManager = fontManager
    lastExplicitContentSizeCategory = preferredContentSizeCategory
    lastExplicitLegibilityWeight = legibilityWeight

    let snapshot = fontManager.activeTypographySnapshot
    let category = preferredContentSizeCategory ?? traitCollection.preferredContentSizeCategory
    let boldText =
      snapshot.effectiveBoldText
      || legibilityWeight == .bold
      || traitCollection.legibilityWeight == .bold
      || UIAccessibility.isBoldTextEnabled

    let key = TypographyKey(
      managerID: ObjectIdentifier(fontManager),
      generation: fontManager.generation,
      sizeScale: snapshot.sizeScale,
      designOrdinal: snapshot.designOrdinal,
      dynamicTypeEnabled: snapshot.dynamicTypeEnabled,
      dynamicTypeLimitOrdinal: snapshot.dynamicTypeLimitOrdinal,
      contentSizeCategory: category,
      boldText: boldText
    )
    guard key != lastTypographyKey else { return }
    lastTypographyKey = key

    let resolvedTraits = traitCollection.modifyingTraits { mutableTraits in
      if category != .unspecified {
        mutableTraits.preferredContentSizeCategory = category
      }
      if boldText {
        mutableTraits.legibilityWeight = .bold
      }
    }

    let normalWeight = Self.bolder(.semibold, boldText)
    let selectedWeight = Self.bolder(.bold, boldText)

    var resolvedNormalFont: UIFont?
    var resolvedSelectedFont: UIFont?
    resolvedTraits.performAsCurrent {
      resolvedNormalFont = AppUIFont.font(
        fontManager,
        size: Typography.Size.subheadline,
        weight: normalWeight,
        textStyle: .subheadline
      )
      resolvedSelectedFont = AppUIFont.font(
        fontManager,
        size: Typography.Size.subheadline,
        weight: selectedWeight,
        textStyle: .subheadline
      )
    }
    guard let normalFont = resolvedNormalFont, let selectedFont = resolvedSelectedFont else { return }

    // Set only `.font` so UIKit preserves native Liquid Glass foreground contrast adaptation.
    segmentedControl.setTitleTextAttributes([.font: normalFont], for: .normal)
    segmentedControl.setTitleTextAttributes([.font: selectedFont], for: .selected)
    currentSelectedTitleFont = selectedFont
    invalidateIntrinsicContentSize()
  }

  /// Mirrors `AppFontModifier.adjustFontWeight`: bold text moves every weight one step heavier.
  private static func bolder(_ weight: UIFont.Weight, _ boldText: Bool) -> UIFont.Weight {
    guard boldText else { return weight }
    switch weight {
    case .ultraLight: return .light
    case .thin: return .regular
    case .light: return .medium
    case .regular, .medium: return .semibold
    case .semibold: return .bold
    case .bold: return .heavy
    case .heavy: return .black
    default: return .semibold
    }
  }
}

/// SwiftUI wrapper around `FloatingGlassSegmentedControlView` for iOS 26+ floating Liquid Glass
/// capsule tab switchers. Observes `FontManager`, `dynamicTypeSize`, and `legibilityWeight` so
/// UIKit segment titles stay synchronized with app typography settings.
@available(iOS 26.0, *)
struct FloatingGlassSegmentedControl<SelectionValue: Hashable>: View {
  struct Segment: Equatable {
    let value: SelectionValue
    let title: String
  }

  let segments: [Segment]
  @Binding var selection: SelectionValue
  var accessibilityIdentifier: String?
  var accessibilityLabel: String?

  @Environment(\.fontManager) private var fontManager
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.legibilityWeight) private var legibilityWeight

  var body: some View {
    FloatingGlassSegmentedControlRepresentable(
      segments: segments,
      selection: $selection,
      accessibilityIdentifier: accessibilityIdentifier,
      accessibilityLabel: accessibilityLabel,
      fontManager: fontManager,
      typographyGeneration: fontManager.generation,
      dynamicTypeSize: dynamicTypeSize,
      legibilityWeight: legibilityWeight
    )
  }
}

@available(iOS 26.0, *)
struct FloatingGlassSegmentedControlRepresentable<SelectionValue: Hashable>: UIViewRepresentable {
  let segments: [FloatingGlassSegmentedControl<SelectionValue>.Segment]
  @Binding var selection: SelectionValue
  var accessibilityIdentifier: String?
  var accessibilityLabel: String?
  let fontManager: FontManager
  let typographyGeneration: Int
  let dynamicTypeSize: DynamicTypeSize
  let legibilityWeight: LegibilityWeight?

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeUIView(context: Context) -> FloatingGlassSegmentedControlView {
    let view = FloatingGlassSegmentedControlView()
    context.coordinator.container = view
    view.segmentedControl.addTarget(
      context.coordinator,
      action: #selector(Coordinator.valueChanged(_:)),
      for: .valueChanged
    )
    apply(to: view)
    return view
  }

  func updateUIView(_ uiView: FloatingGlassSegmentedControlView, context: Context) {
    context.coordinator.parent = self
    context.coordinator.container = uiView
    apply(to: uiView)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    uiView: FloatingGlassSegmentedControlView,
    context: Context
  ) -> CGSize? {
    let intrinsic = uiView.intrinsicContentSize
    let height = max(ControlHeight.minHitTarget, intrinsic.height)
    let width: CGFloat
    if let proposedWidth = proposal.width, proposedWidth.isFinite {
      width = proposedWidth
    } else if intrinsic.width != UIView.noIntrinsicMetric {
      width = intrinsic.width
    } else {
      width = uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width
    }
    return CGSize(width: width, height: height)
  }

  private func apply(to view: FloatingGlassSegmentedControlView) {
    _ = typographyGeneration
    let selectedIndex = segments.firstIndex(where: { $0.value == selection })
    view.configure(
      titles: segments.map(\.title),
      selectedIndex: selectedIndex,
      accessibilityIdentifier: accessibilityIdentifier,
      accessibilityLabel: accessibilityLabel,
      fontManager: fontManager,
      preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize),
      legibilityWeight: legibilityWeight
    )
  }

  @MainActor
  final class Coordinator: NSObject {
    var parent: FloatingGlassSegmentedControlRepresentable
    weak var container: FloatingGlassSegmentedControlView?

    init(parent: FloatingGlassSegmentedControlRepresentable) {
      self.parent = parent
    }

    @objc func valueChanged(_ sender: UISegmentedControl) {
      guard container?.isApplyingExternalUpdate != true else { return }
      let index = sender.selectedSegmentIndex
      guard parent.segments.indices.contains(index) else { return }
      let newValue = parent.segments[index].value
      if parent.selection != newValue {
        parent.selection = newValue
      }
    }
  }
}
#endif
