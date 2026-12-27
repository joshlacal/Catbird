import SwiftUI
import Petrel

/// A view that displays a "[...] View full thread" separator in collapsed thread mode
struct ThreadSeparatorView: View {
  @Environment(\.catbirdTheme) private var theme

  // MARK: - Properties
  
  let hiddenPostCount: Int
  let onTap: () -> Void
  
  // MARK: - Layout Constants

  private static let avatarContainerWidth: CGFloat = AvatarSize.lg + Space.xs

  // MARK: - Body

  var body: some View {
    Button(action: onTap) {
      HStack(alignment: .center, spacing: 0) {
        threadContinuationLine
          .frame(width: Self.avatarContainerWidth)
          .padding(.horizontal, Space.hairline)

        threadContinuationContent

        Spacer()
      }
      .frame(minHeight: ControlHeight.minHitTarget)
    }
    .buttonStyle(.plain)
    .contentShape(Rectangle())
    .padding(.bottom, Space.xs)
  }

  // MARK: - Components

  /// The visual line connecting the thread parts
  private var threadContinuationLine: some View {
    VStack(alignment: .center, spacing: Space.sm) {
      Rectangle()
        .fill(theme.border(.prominent))
        .frame(width: Space.hairline)
        .frame(maxHeight: .infinity)

      // Center dots indicator
      threeDots

      Rectangle()
        .fill(theme.border(.prominent))
        .frame(width: Space.hairline)
        .frame(maxHeight: .infinity)
    }
  }

  /// Three dots indicating continuation
  private var threeDots: some View {
    VStack(spacing: Space.xs) {
      ForEach(0..<3, id: \.self) { _ in
        Circle()
          .fill(theme.text(.tertiary))
          .frame(width: Space.xs, height: Space.xs)
      }
    }
  }

  /// The call-to-action content for viewing the full thread
  private var threadContinuationContent: some View {
    HStack(spacing: Space.xs) {
      Text("View full thread", comment: "Button in a collapsed thread row to expand the full conversation.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.accentText)
      Image(systemName: "chevron.forward")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.accentText)
    }
    .padding(.vertical, Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }
}

// MARK: - Preview

#if DEBUG
#Preview {
    AsyncPreviewContent { _ in
      VStack(spacing: Space.xl) {
        ThreadSeparatorView(hiddenPostCount: 5) {
          logger.debug("Tapped thread continuation")
        }

        ThreadSeparatorView(hiddenPostCount: 1) {
          logger.debug("Tapped thread continuation")
        }

        ThreadSeparatorView(hiddenPostCount: 0) {
          logger.debug("Tapped thread continuation")
        }
      }
      .padding(Space.lg)
  }
}
#endif
