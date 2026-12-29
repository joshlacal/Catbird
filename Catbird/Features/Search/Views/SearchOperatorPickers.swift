//
//  SearchOperatorPickers.swift
//  Catbird
//
//  Inline pickers and handle suggestion row displayed beneath SearchOperatorChipBar
//  for from:/mentions: handle typeahead, since:/until: dates, and lang: codes.
//

import Petrel
import SwiftUI

// MARK: - Inline Handle Suggestions

private struct SearchOperatorHandleSuggestionItem: Identifiable {
  let id: String
  let handle: String
  let displayName: String?
  let avatarURL: URL?
  let labels: [ComAtprotoLabelDefs.Label]?
}

struct SearchOperatorHandleSuggestionsRow: View {
  let context: SearchOperatorHandleContext
  let searchText: String
  let isSignedIn: Bool
  let isLoading: Bool
  let suggestions: [AppBskyActorDefs.ProfileViewBasic]
  let recentProfiles: [RecentProfileSearch]
  let onUpdateQuery: (String) -> Void

  @Environment(\.catbirdTheme) private var theme

  private var displayItems: [SearchOperatorHandleSuggestionItem] {
    if !suggestions.isEmpty {
      return suggestions.map { profile in
        SearchOperatorHandleSuggestionItem(
          id: profile.did.didString(),
          handle: profile.handle.description,
          displayName: profile.displayName,
          avatarURL: profile.finalAvatarURL(),
          labels: profile.labels
        )
      }
    }
    guard context.partialHandle.isEmpty else { return [] }
    return recentProfiles.prefix(6).map { recent in
      SearchOperatorHandleSuggestionItem(
        id: recent.did.didString(),
        handle: recent.handle.description,
        displayName: recent.displayName,
        avatarURL: recent.avatarURL.flatMap(URL.init(string:)),
        labels: recent.labels
      )
    }
  }

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        if context.operatorToken == .from && isSignedIn {
          CatbirdChip(
            title: Text(verbatim: "from:me"),
            systemImage: "person.fill",
            hue: .pond,
            size: .md
          ) {
            onUpdateQuery(SearchOperatorQueryEditor.insertFromMe(into: searchText))
          }
          .accessibilityIdentifier("search.operator.fromMe")
          .accessibilityLabel(
            Text("My posts, from:me", comment: "Accessibility label for from:me search operator shortcut")
          )
        }

        if isLoading && suggestions.isEmpty {
          ProgressView()
            .controlSize(.small)
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        } else {
          ForEach(displayItems) { item in
            Button {
              onUpdateQuery(
                SearchOperatorQueryEditor.applyHandle(
                  item.handle,
                  for: context.operatorToken,
                  into: searchText
                )
              )
            } label: {
              HStack(spacing: Space.xs) {
                CatbirdAvatar(
                  url: item.avatarURL,
                  displayName: item.displayName,
                  handle: item.handle,
                  size: AvatarSize.xs,
                  did: item.id,
                  labels: item.labels
                )
                Text(verbatim: "@\(item.handle)")
                  .appFont(AppTextRole.footnote.weight(.semibold))
                  .foregroundStyle(theme.text(.primary))
                  .lineLimit(1)
              }
            }
            .buttonStyle(.catbird(.outline, size: .sm))
            .frame(minHeight: ControlHeight.minHitTarget)
            .accessibilityLabel(
              Text(
                "Insert \(context.operatorToken.rawValue)\(item.handle)",
                comment: "Accessibility label for handle suggestion chip in search operator bar"
              )
            )
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
    }
    .accessibilityIdentifier("search.operator.handleSuggestions")
  }
}

// MARK: - Inline Date Picker

struct SearchOperatorDatePickerCard: View {
  let token: SearchOperatorToken
  @Binding var selectedDate: Date
  let onApply: () -> Void
  let onDismiss: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let formattedDate = SearchOperatorQueryEditor.formatDate(selectedDate)
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Text(
          token == .since
            ? LocalizedStringKey("Posts since")
            : LocalizedStringKey("Posts until")
        )
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(theme.text(.primary))

        CatbirdBadge(Text(verbatim: "\(token.rawValue)\(formattedDate)"), tone: .info)

        Spacer(minLength: Space.xs)

        CatbirdIconButton(
          systemImage: "xmark",
          label: Text("Close date picker", comment: "Closes inline search operator date picker"),
          size: .sm,
          style: .quiet,
          action: onDismiss
        )
      }

      HStack(spacing: Space.md) {
        DatePicker(
          token == .since ? "Since date" : "Until date",
          selection: $selectedDate,
          in: ...Date(),
          displayedComponents: [.date]
        )
        .datePickerStyle(.compact)
        .labelsHidden()
        .tint(theme.accentChrome)

        Spacer(minLength: Space.xs)

        Button(action: onApply) {
          Text("Apply", comment: "Applies the chosen date to the search operator query")
        }
        .buttonStyle(.catbird(.primary, size: .sm))
        .accessibilityIdentifier("search.operator.dateApply")
      }
    }
    .padding(Space.md)
    .catbirdCard(.panel, radius: .md)
    .padding(.horizontal, Space.screenMargin)
    .accessibilityIdentifier("search.operator.datePicker")
  }
}

// MARK: - Inline Language Picker

struct SearchOperatorLanguagePickerRow: View {
  let options: [SearchOperatorLanguageOption]
  let onSelect: (String) -> Void
  let onDismiss: () -> Void

  var body: some View {
    HStack(spacing: Space.xs) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(options) { option in
            CatbirdChip(
              title: Text(verbatim: "\(option.displayName) · \(option.code)"),
              hue: .thistle,
              size: .md
            ) {
              onSelect(option.code)
            }
            .accessibilityIdentifier("search.operator.lang.\(option.code)")
          }
        }
        .padding(.leading, Space.screenMargin)
      }

      CatbirdIconButton(
        systemImage: "xmark",
        label: Text("Close language picker", comment: "Closes inline search language operator picker"),
        size: .sm,
        style: .quiet,
        action: onDismiss
      )
      .padding(.trailing, Space.sm)
    }
    .accessibilityIdentifier("search.operator.languagePicker")
  }
}
