//
//  ExploreInterestsCard.swift
//  Catbird
//
//  Explore interests NUX card (G07).
//

import Petrel
import SwiftUI

/// NUX card on the Explore/Search landing view that prompts the user to configure their interests.
public struct ExploreInterestsCard: View {
  public let userInterests: [String]
  public let onEditInterests: () -> Void
  public let onDismiss: () -> Void

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.fontManager) private var fontManager
  @Environment(\.catbirdTheme) private var theme
  @Environment(AppState.self) private var appState

  public init(
    userInterests: [String],
    onEditInterests: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.userInterests = userInterests
    self.onEditInterests = onEditInterests
    self.onDismiss = onDismiss
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.sm) {
            Image(systemName: "sparkles")
              .foregroundStyle(theme.accentText)
              .appFont(AppTextRole.subheadline)
            Text("Your Interests")
              .appFont(fontManager.scaledCustomFont(size: 17, weight: .bold, width: 120, relativeTo: .headline))
              .foregroundStyle(theme.text(.primary))
          }

          Text("Choose the topics you love to shape your recommendations.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer()

        CatbirdIconButton(
          systemImage: "xmark",
          label: "Hide this card",
          kind: .quiet,
          size: .sm,
          action: onDismiss
        )
        // The button is taller than its symbol, so without this the X hangs below the title.
        .padding([.top, .trailing], -Space.md)
      }

      if !userInterests.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.sm) {
            ForEach(userInterests, id: \.self) { interest in
              CatbirdChip(title: Text(BlueskyInterest.displayName(for: interest)), size: .sm)
            }
          }
          .padding(.vertical, Space.hairline)
        }
      }

      Button(action: onEditInterests) {
        HStack(spacing: Space.xs) {
          Image(systemName: "slider.horizontal.3")
          Text(
            userInterests.isEmpty
              ? LocalizedStringResource("Add Interests", comment: "Button to choose interests when none are selected")
              : LocalizedStringResource("Edit Interests", comment: "Button to edit selected user interests")
          )
        }
      }
      .buttonStyle(.catbird(.primary, size: .sm))
      .padding(.top, Space.xs)
    }
    .padding(Space.md)
    .background(
      Radius.sm.shape
        .fill(Color.dynamicSecondaryBackground(appState.themeManager, currentScheme: colorScheme))
    )
    .overlay(
      Radius.sm.shape
        .stroke(Color.dynamicBorder(appState.themeManager, currentScheme: colorScheme), lineWidth: 0.5)
    )
    .padding(.horizontal)
  }
}
