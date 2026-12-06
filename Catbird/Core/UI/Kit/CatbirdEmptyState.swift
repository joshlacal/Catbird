//
//  CatbirdEmptyState.swift
//  Catbird
//
//  The friendly empty screen: the bird, a short title and one line of help,
//  for places where nothing is wrong and there is simply nothing yet (an
//  empty inbox, no bookmarks, a conversation with no messages).
//
//  Not for failures. Something that could not load, is unavailable, or was
//  hidden by a setting keeps `ErrorStateView` or a plain
//  `ContentUnavailableView`: the bird does not show up to bad news.
//
//  Only the bird and the actions take touches, so the view can sit over a
//  scrolling surface without swallowing its gestures.
//

import SwiftUI

struct CatbirdEmptyState<Actions: View>: View {
  private let title: LocalizedStringResource
  private let message: LocalizedStringResource
  private let mood: BirdMood
  private let actions: Actions

  @Environment(\.catbirdTheme) private var theme

  init(
    _ title: LocalizedStringResource,
    message: LocalizedStringResource,
    mood: BirdMood = .neutral,
    @ViewBuilder actions: () -> Actions
  ) {
    self.title = title
    self.message = message
    self.mood = mood
    self.actions = actions()
  }

  var body: some View {
    VStack(spacing: Space.lg) {
      BirdSpinner(size: AvatarSize.xxl, role: .companion, mood: mood)

      VStack(spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.title3.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .accessibilityAddTraits(.isHeader)
        Text(message)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
      }
      .multilineTextAlignment(.center)
      .allowsHitTesting(false)

      actions
    }
    .padding(Space.x3l)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

extension CatbirdEmptyState where Actions == EmptyView {
  init(
    _ title: LocalizedStringResource,
    message: LocalizedStringResource,
    mood: BirdMood = .neutral
  ) {
    self.init(title, message: message, mood: mood) { EmptyView() }
  }
}

#Preview("Empty state") {
  CatbirdEmptyState(
    "Nothing Saved Yet",
    message: "Tap the bookmark on any post and it will be kept here for later."
  )
}

#Preview("Empty state with action") {
  CatbirdEmptyState(
    "It’s Quiet in Here",
    message: "Start a chat and it will show up here."
  ) {
    Button("New Message") {}
      .buttonStyle(.catbird(.primary, size: .md))
  }
}
