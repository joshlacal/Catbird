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
/// - Leaves `UISegmentedControl`'s default images, background, and blur untouched so iOS 26/27
///   preserves the native interactive sliding capsule thumb, contrast adaptation, Reduce
///   Transparency, and Light/Dark diffusion. (Setting an empty `.normal` background image puts
///   `UISegmentedControl` into legacy image mode and removes the sliding selection pill.)
/// - Pins `UISegmentedControl` edge-to-edge inside `glassView.contentView` so the segmented
///   control's own native thumb inset aligns directly inside the single glass capsule with no
///   double-capsule rim.
@available(iOS 26.0, *)
final class FloatingGlassSegmentedControlView: UIView {
  let glassView: UIVisualEffectView
  let segmentedControl: UISegmentedControl

  private(set) var currentTitles: [String] = []
  private(set) var isApplyingExternalUpdate = false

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

    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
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
    let height = max(ControlHeight.minHitTarget, ceil(baseHeight))
    return CGSize(width: width, height: height)
  }

  func configure(
    titles: [String],
    selectedIndex: Int?,
    accessibilityIdentifier: String?,
    accessibilityLabel: String?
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
  }
}

/// SwiftUI wrapper around `FloatingGlassSegmentedControlView` for iOS 26+ floating Liquid Glass
/// capsule tab switchers.
@available(iOS 26.0, *)
struct FloatingGlassSegmentedControl<SelectionValue: Hashable>: UIViewRepresentable {
  struct Segment: Equatable {
    let value: SelectionValue
    let title: String
  }

  let segments: [Segment]
  @Binding var selection: SelectionValue
  var accessibilityIdentifier: String?
  var accessibilityLabel: String?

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
    let selectedIndex = segments.firstIndex(where: { $0.value == selection })
    view.configure(
      titles: segments.map(\.title),
      selectedIndex: selectedIndex,
      accessibilityIdentifier: accessibilityIdentifier,
      accessibilityLabel: accessibilityLabel
    )
  }

  @MainActor
  final class Coordinator: NSObject {
    var parent: FloatingGlassSegmentedControl
    weak var container: FloatingGlassSegmentedControlView?

    init(parent: FloatingGlassSegmentedControl) {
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
