import SwiftUI

// MARK: - Flow Layout

/// Places label chips left to right and wraps them onto new rows, so many
/// labels (for example from several novelty labelers) stay compact.
struct LabelChipFlowLayout: Layout {
  var horizontalSpacing: CGFloat = Space.sm
  var verticalSpacing: CGFloat = Space.sm

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(subviews: subviews, maxWidth: proposal.width ?? .infinity)
    let width = rows.map(\.width).max() ?? 0
    let height = rows.reduce(0) { $0 + $1.height } + verticalSpacing * CGFloat(max(rows.count - 1, 0))
    return CGSize(width: proposal.width.map { min(width, $0) } ?? width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for row in arrange(subviews: subviews, maxWidth: bounds.width) {
      var x = bounds.minX
      for item in row.items {
        subviews[item.index].place(
          at: CGPoint(x: x, y: y + (row.height - item.size.height) / 2),
          proposal: ProposedViewSize(item.size)
        )
        x += item.size.width + horizontalSpacing
      }
      y += row.height + verticalSpacing
    }
  }

  private struct Row {
    var items: [(index: Int, size: CGSize)] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  private func arrange(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
    var rows: [Row] = []
    var current = Row()
    for index in subviews.indices {
      // A chip never exceeds the row; long names truncate inside the chip.
      var size = subviews[index].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
      size.width = min(size.width, maxWidth)
      let needed = current.items.isEmpty ? size.width : current.width + horizontalSpacing + size.width
      if needed > maxWidth, !current.items.isEmpty {
        rows.append(current)
        current = Row()
      }
      current.width = current.items.isEmpty ? size.width : current.width + horizontalSpacing + size.width
      current.height = max(current.height, size.height)
      current.items.append((index, size))
    }
    if !current.items.isEmpty { rows.append(current) }
    return rows
  }
}

// MARK: - Chip

/// One label as a compact, high-contrast capsule backed by `CatbirdTheme` and `CatbirdTone`.
/// When `action` is provided, the chip acts as an independent 44pt minimum hit-target button.
struct LabelChip: View {
  let title: String
  var systemImage: String? = nil
  var tone: CatbirdTone = .neutral
  private let customTint: Color?
  var action: (() -> Void)? = nil

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast

  private var increased: Bool { theme.isHighContrast || contrast == .increased }

  init(
    title: String,
    systemImage: String? = nil,
    tone: CatbirdTone = .neutral,
    action: (() -> Void)? = nil
  ) {
    self.title = title
    self.systemImage = systemImage
    self.tone = tone
    self.customTint = nil
    self.action = action
  }

  /// Backward-compatible initializer for callers supplying an explicit `Color` tint.
  init(
    title: String,
    systemImage: String? = nil,
    tint: Color,
    action: (() -> Void)? = nil
  ) {
    self.title = title
    self.systemImage = systemImage
    self.tone = .neutral
    self.customTint = tint
    self.action = action
  }

  private var iconColor: Color {
    customTint ?? tone.color(in: theme)
  }

  private var wordColor: Color {
    if customTint != nil {
      return theme.text(.primary)
    }
    return tone.plateWordColor(in: theme)
  }

  private var fillColor: Color {
    if let customTint {
      return theme.chipPlateFill(for: customTint, increasedContrast: increased)
    }
    return tone.plateFill(in: theme, increasedContrast: increased)
  }

  private var borderColor: Color {
    if let customTint {
      return theme.chipPlateBorder(for: customTint, increasedContrast: increased)
    }
    return tone.plateBorder(in: theme, increasedContrast: increased)
  }

  var body: some View {
    if let action {
      Button(action: action) {
        chipPlate
          .catbirdMinHitTarget()
      }
      .buttonStyle(.plain)
    } else {
      chipPlate
    }
  }

  private var chipPlate: some View {
    HStack(spacing: Space.xs) {
      if let systemImage {
        Image(systemName: systemImage)
          .imageScale(.small)
          .foregroundStyle(iconColor)
          .accessibilityHidden(true)
      }
      Text(title)
        .lineLimit(1)
        .truncationMode(.tail)
        .foregroundStyle(wordColor)
    }
    .appFont(AppTextRole.caption.weight(.medium))
    .padding(.horizontal, Space.sm)
    .padding(.vertical, Space.xs)
    .background(Radius.capsule.fill(fillColor))
    .overlay(Radius.capsule.strokeBorder(borderColor, lineWidth: increased ? 1 : 0.5))
  }
}
