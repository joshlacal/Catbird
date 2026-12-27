import SwiftUI

// MARK: - Inline Popover Menus

struct SearchFilterDatePopover: View {
  let selectedRange: SearchDateRange
  let onSelect: (SearchDateRange) -> Void

  @Environment(\.catbirdTheme) private var theme

  private var presetRanges: [SearchDateRange] {
    [.anytime, .today, .week, .month, .year]
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(presetRanges) { range in
        SearchFilterPopoverRow(
          title: Text(range.localizedDisplayName),
          isSelected: selectedRange == range
        ) {
          onSelect(range)
        }
      }

      CatbirdHairline(extent: .fullWidth)
        .padding(.vertical, Space.xs)

      SearchFilterPopoverRow(
        title: Text(SearchDateRange.custom.localizedDisplayName),
        isSelected: selectedRange == .custom,
        showsDisclosure: true
      ) {
        onSelect(.custom)
      }
    }
    .padding(.vertical, Space.xs)
    .frame(minWidth: 200)
    .background(theme.surface(.elevated))
  }
}

struct SearchFilterRepliesPopover: View {
  let selectedMode: SearchReplyMode
  let onSelect: (SearchReplyMode) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(SearchReplyMode.allCases) { mode in
        SearchFilterPopoverRow(
          title: Text(mode.localizedDisplayName),
          isSelected: selectedMode == mode
        ) {
          onSelect(mode)
        }
      }
    }
    .padding(.vertical, Space.xs)
    .frame(minWidth: 200)
    .background(theme.surface(.elevated))
  }
}

struct SearchFilterLanguagePopover: View {
  let selectedLanguage: String?
  let languages: [LanguageOption]
  let locale: Locale
  let onSelect: (String?) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        SearchFilterPopoverRow(
          title: Text("Any language", comment: "Search filter option to include posts in any language"),
          isSelected: selectedLanguage == nil || selectedLanguage?.isEmpty == true
        ) {
          onSelect(nil)
        }

        CatbirdHairline(extent: .fullWidth)
          .padding(.vertical, Space.xs)

        ForEach(languages) { language in
          SearchFilterPopoverRow(
            title: Text(verbatim: language.localizedName(in: locale)),
            isSelected: selectedLanguage == language.code
          ) {
            onSelect(language.code)
          }
        }
      }
      .padding(.vertical, Space.xs)
    }
    .frame(minWidth: 220, maxHeight: 320)
    .background(theme.surface(.elevated))
  }
}

private struct SearchFilterPopoverRow: View {
  let title: Text
  let isSelected: Bool
  var showsDisclosure = false
  let action: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.sm) {
        title
          .appFont(isSelected ? AppTextRole.subheadline.weight(.semibold) : AppTextRole.subheadline)
          .foregroundStyle(isSelected ? theme.accentText : theme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: Space.md)
        if isSelected && !showsDisclosure {
          Image(systemName: "checkmark")
            .appFont(AppTextRole.footnote.weight(.semibold))
            .foregroundStyle(theme.accentText)
            .accessibilityHidden(true)
        } else if showsDisclosure {
          Image(systemName: "chevron.right")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.tertiary))
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, Space.lg)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}
