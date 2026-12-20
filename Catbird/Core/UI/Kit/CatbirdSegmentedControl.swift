//
//  CatbirdSegmentedControl.swift
//  Catbird
//
//  Native `UISegmentedControl` bridged into SwiftUI with Catbird typography.
//

#if os(iOS)
import SwiftUI
import UIKit

// MARK: - UIKit Container

/// Hosts a system `UISegmentedControl` so iOS 26 draws its own Liquid Glass track and the
/// refracting lens thumb that follows a drag, the same one the system tab bar shows.
///
/// Design notes (WWDC25 219 & 284):
/// - The control is not placed inside another glass effect. Glass on glass flattens the lens.
/// - The selected segment is tinted with the translucent `tertiarySystemFill`, so the resting
///   thumb blends with what is behind the bar instead of sitting on it as an opaque white pill.
///   A translucent tint keeps the refracting lens while a finger drags the thumb; an opaque
///   tint, a background image or custom title colors would not, so those stay unset.
/// - Segment titles resolve through `AppUIFont.font(...)` so the user's font family, size
///   scale, Bold Text and Dynamic Type cap apply.
/// - Height is at least `ControlHeight.minHitTarget` and grows with the title font.
@available(iOS 26.0, *)
final class CatbirdSegmentedControlView: UIView {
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

  let segmentedControl: UISegmentedControl

  /// The resting fill of the selected segment: the vibrant tertiary fill the earlier SwiftUI
  /// profile tab bar used, translucent so the system keeps its drag lens.
  static let selectedSegmentFill = UIColor.tertiarySystemFill

  private(set) var currentTitles: [String] = []
  private(set) var isApplyingExternalUpdate = false
  private(set) var titleFont: UIFont?

  private weak var lastFontManager: FontManager?
  private var lastExplicitContentSizeCategory: UIContentSizeCategory?
  private var lastExplicitLegibilityWeight: LegibilityWeight?
  private var lastTypographyKey: TypographyKey?

  override init(frame: CGRect) {
    self.segmentedControl = UISegmentedControl(items: [])

    super.init(frame: frame)

    backgroundColor = .clear
    isOpaque = false

    segmentedControl.selectedSegmentTintColor = Self.selectedSegmentFill
    segmentedControl.translatesAutoresizingMaskIntoConstraints = false
    addSubview(segmentedControl)

    NSLayoutConstraint.activate([
      segmentedControl.topAnchor.constraint(equalTo: topAnchor),
      segmentedControl.bottomAnchor.constraint(equalTo: bottomAnchor),
      segmentedControl.leadingAnchor.constraint(equalTo: leadingAnchor),
      segmentedControl.trailingAnchor.constraint(equalTo: trailingAnchor),
    ])

    registerForTraitChanges(
      [UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]
    ) { (self: Self, _) in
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
    let titleMinHeight = (titleFont?.lineHeight ?? 0) + Space.md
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
    if let selectedIndex, segmentedControl.numberOfSegments > selectedIndex, selectedIndex >= 0 {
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

    // Unselected titles are medium and the selected title semibold, matching the previous
    // profile tab bar. Bold Text steps both up once more.
    let normalWeight: UIFont.Weight = boldText ? .semibold : .medium
    let selectedWeight: UIFont.Weight = boldText ? .bold : .semibold
    var normalFont: UIFont?
    var selectedFont: UIFont?
    resolvedTraits.performAsCurrent {
      normalFont = AppUIFont.font(
        fontManager,
        size: Typography.Size.subheadline,
        weight: normalWeight,
        textStyle: .subheadline
      )
      selectedFont = AppUIFont.font(
        fontManager,
        size: Typography.Size.subheadline,
        weight: selectedWeight,
        textStyle: .subheadline
      )
    }
    guard let normalFont, let selectedFont else { return }

    titleFont = selectedFont
    segmentedControl.setTitleTextAttributes([.font: normalFont], for: .normal)
    segmentedControl.setTitleTextAttributes([.font: selectedFont], for: .selected)
    invalidateIntrinsicContentSize()
  }
}

// MARK: - SwiftUI Wrapper

/// SwiftUI segmented control backed by the system `UISegmentedControl`, so it keeps the iOS 26
/// Liquid Glass lens thumb. Observes `FontManager`, `dynamicTypeSize` and `legibilityWeight` so
/// segment titles follow the app's typography settings.
@available(iOS 26.0, *)
struct CatbirdSegmentedControl<SelectionValue: Hashable>: View {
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
    CatbirdSegmentedControlRepresentable(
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
struct CatbirdSegmentedControlRepresentable<SelectionValue: Hashable>: UIViewRepresentable {
  let segments: [CatbirdSegmentedControl<SelectionValue>.Segment]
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

  func makeUIView(context: Context) -> CatbirdSegmentedControlView {
    let view = CatbirdSegmentedControlView()
    context.coordinator.container = view
    view.segmentedControl.addTarget(
      context.coordinator,
      action: #selector(Coordinator.valueChanged(_:)),
      for: .valueChanged
    )
    apply(to: view)
    return view
  }

  func updateUIView(_ uiView: CatbirdSegmentedControlView, context: Context) {
    context.coordinator.parent = self
    context.coordinator.container = uiView
    apply(to: uiView)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    uiView: CatbirdSegmentedControlView,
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

  private func apply(to view: CatbirdSegmentedControlView) {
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
    var parent: CatbirdSegmentedControlRepresentable
    weak var container: CatbirdSegmentedControlView?

    init(parent: CatbirdSegmentedControlRepresentable) {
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
