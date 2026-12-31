import SwiftUI

// MARK: - Inline Inbox Filter Strip

/// Compact single-row filter strip for the unified chat inbox on iOS and macOS.
/// Shows `All`, `Unread`, `Encrypted`, and `Bluesky` when MLS is enabled, or
/// only `All` and `Unread` when MLS is disabled for the active account.
struct ChatInboxFilterStrip: View {
  let filters: [ChatInboxFilter]
  @Binding var selectedFilter: ChatInboxFilter
  var chipSize: CatbirdChipSize = .md
  var horizontalPadding: CGFloat = Space.lg

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(filters) { filter in
          CatbirdChip(
            title: filter.title,
            isSelected: selectedFilter == filter,
            size: chipSize
          ) {
            guard selectedFilter != filter else { return }
            Motion.withAnimation(MotionIntent.instant, reduceMotion: reduceMotion) {
              selectedFilter = filter
            }
          }
          .accessibilityIdentifier("chat.inbox.filter.\(filter.rawValue)")
        }
      }
      .padding(.horizontal, horizontalPadding)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(
      Text("Inbox Filters", comment: "Accessibility label for the chat inbox filter strip")
    )
  }
}

// MARK: - Pinned Section Header

/// Quiet uppercase section label anchored above pinned conversations.
struct ChatInboxPinnedSectionHeader: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Text("Pinned", comment: "Uppercase section header above pinned conversations in the chat inbox")
      .textCase(.uppercase)
      .appFont(AppTextRole.caption.weight(.semibold))
      .foregroundStyle(theme.text(.tertiary))
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("chat.inbox.pinnedHeader")
  }
}
