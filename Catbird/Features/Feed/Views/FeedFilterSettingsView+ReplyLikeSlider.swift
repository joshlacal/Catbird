import SwiftUI

// MARK: - Detented Reply-Like Slider

enum ReplyLikeDetents {
  static let values: [Int] = [0, 2, 5, 10, 25, 50, 100]

  static func nearestIndex(for threshold: Int?) -> Int {
    guard let threshold, threshold > 0 else { return 0 }
    var bestIndex = 0
    var bestDistance = Int.max
    for (index, detent) in values.enumerated() {
      let distance = abs(detent - threshold)
      if distance < bestDistance {
        bestDistance = distance
        bestIndex = index
      }
    }
    return bestIndex
  }

  static func value(at index: Int) -> Int {
    let clamped = min(max(index, 0), values.count - 1)
    return values[clamped]
  }
}

struct ReplyLikeThresholdSliderRow: View {
  let savedThreshold: Int?
  let isDisabled: Bool
  let onCommit: (Int?) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var sliderIndex: Double
  @State private var isDragging = false

  init(savedThreshold: Int?, isDisabled: Bool, onCommit: @escaping (Int?) -> Void) {
    self.savedThreshold = savedThreshold
    self.isDisabled = isDisabled
    self.onCommit = onCommit
    _sliderIndex = State(initialValue: Double(ReplyLikeDetents.nearestIndex(for: savedThreshold)))
  }

  private var selectedIndex: Int {
    Int(sliderIndex.rounded())
  }

  private var displayedLikes: Int {
    if isDragging {
      return ReplyLikeDetents.value(at: selectedIndex)
    }
    if let savedThreshold, savedThreshold > 0 {
      return savedThreshold
    }
    return 0
  }

  private var likesReadout: String {
    if displayedLikes == 1 {
      return String(localized: "1 like", comment: "Minimum likes threshold readout for one like")
    }
    return String(
      localized: "\(displayedLikes) likes",
      comment: "Minimum likes threshold readout — variable is the like count"
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text("Minimum Likes for Replies")
          .appFont(AppTextRole.body)
        Spacer(minLength: Space.sm)
        Text(likesReadout)
          .appFont(AppTextRole.headline)
          .monospacedDigit()
      }
      .accessibilityElement(children: .combine)

      Slider(
        value: $sliderIndex,
        in: 0...Double(ReplyLikeDetents.values.count - 1),
        step: 1
      ) {
        Text("Minimum Likes for Replies")
      } onEditingChanged: { editing in
        isDragging = editing
        if !editing {
          commit(detentValue: ReplyLikeDetents.value(at: selectedIndex))
        }
      }
      .disabled(isDisabled)
      .sensoryFeedback(.selection, trigger: selectedIndex)
      .accessibilityLabel("Minimum Likes for Replies")
      .accessibilityValue(likesReadout)
      .accessibilityIdentifier("feed.replyLikeThreshold.slider")

      HStack(spacing: 0) {
        ForEach(Array(ReplyLikeDetents.values.enumerated()), id: \.offset) { index, value in
          let isSelected = index == selectedIndex
          Button {
            sliderIndex = Double(index)
            commit(detentValue: value)
          } label: {
            Text("\(value)")
              .appFont(isSelected ? AppTextRole.caption.weight(.semibold) : AppTextRole.caption)
              .monospacedDigit()
              .foregroundStyle(isSelected ? theme.accentText : .secondary)
              .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(isDisabled)
          .accessibilityLabel(
            Text(
              "\(value) likes",
              comment: "Accessibility label for reply minimum likes detent button"
            )
          )
          .accessibilityAddTraits(isSelected ? .isSelected : [])
          .accessibilityIdentifier("feed.replyLikeThreshold.tick.\(value)")
        }
      }

      if let savedThreshold, !(0...100).contains(savedThreshold) {
        Text("Saved minimum: \(savedThreshold). Choose a value from 0 to 100 above to replace it.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, Space.xs)
    .onChange(of: savedThreshold) { _, newValue in
      if !isDragging {
        sliderIndex = Double(ReplyLikeDetents.nearestIndex(for: newValue))
      }
    }
  }

  private func commit(detentValue: Int) {
    let target: Int? = detentValue == 0 ? nil : detentValue
    if target != savedThreshold {
      onCommit(target)
    }
  }
}
