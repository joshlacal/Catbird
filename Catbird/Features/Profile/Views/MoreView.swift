//
//  MoreView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 4/3/25.
//

import SwiftUI

// MARK: - More View

/// The parts of a profile that have no tab of their own.
struct MoreView: View {
  /// The view model of the profile whose sections these rows open; the sections reuse it.
  let viewModel: ProfileViewModel
  @Binding var path: CatbirdNavigationPath
  @State private var isNavigating = false

  // Tabs to show in the More menu (hiding known-empty sections on other users' profiles)
  private let allMoreTabs = [
    ProfileTab.likes, ProfileTab.lists, ProfileTab.starterPacks, ProfileTab.feeds, ProfileTab.videos
  ]

  private var visibleTabs: [ProfileTab] {
    if viewModel.isCurrentUser {
      return allMoreTabs
    }
    return allMoreTabs.filter { tab in
      if let count = itemCount(for: tab), count == 0 {
        return false
      }
      return true
    }
  }

  private func itemCount(for tab: ProfileTab) -> Int? {
    switch tab {
    case .lists:
      return viewModel.visibleListCount
    case .starterPacks:
      if let associated = viewModel.profile?.associated?.starterPacks {
        return associated
      }
      return viewModel.starterPacks.isEmpty ? nil : viewModel.starterPacks.count
    case .feeds:
      if let associated = viewModel.profile?.associated?.feedgens {
        return associated
      }
      return viewModel.feeds.isEmpty ? nil : viewModel.feeds.count
    case .likes:
      let loaded = viewModel.isCurrentUser ? viewModel.likes.count : viewModel.otherUserLikes.count
      return loaded > 0 ? loaded : nil
    default:
      return nil
    }
  }

  var body: some View {
    let tabs = visibleTabs
    LazyVStack(spacing: 0) {
      ForEach(tabs, id: \.self) { tab in
        Button {
          guard !isNavigating else { return }
          isNavigating = true
          path.append(ProfileNavigationDestination.section(tab, of: viewModel))
        } label: {
          MoreRow(tab: tab, count: itemCount(for: tab))
        }
        .buttonStyle(.plain)

        if tab != tabs.last {
          CatbirdHairline(extent: .leadingInset(MoreRow.textLeading))
        }
      }
    }
    .padding(.top, Space.sm)
    .onAppear { isNavigating = false }

    Spacer(minLength: 100)
  }
}

/// One section: its mark, its name and how many things are in it.
private struct MoreRow: View {
  /// Where the name starts, the same as the text of a post in the other tabs.
  static let textLeading = Space.screenMargin + AvatarSize.md + Space.lg

  let tab: ProfileTab
  let count: Int?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.lg) {
      CatbirdKindMark(systemImage: tab.systemImage, hue: tab.hue)

      Text(tab.localizedTitle)
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.primary))
        .frame(maxWidth: .infinity, alignment: .leading)

      if let count {
        Text(verbatim: CountFormatter.format(count))
          .appFont(AppTextRole.subheadline.weight(.regular))
          .foregroundStyle(theme.text(.secondary))
      }

      Image(systemName: "chevron.forward")
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityHidden(true)
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .contentShape(Rectangle())
  }
}

#if DEBUG
  #Preview("MoreView") {
    @Previewable @State var path = CatbirdNavigationPath()
    NavigationStack(path: $path) {
      MoreView(
        viewModel: ProfileViewModel(client: nil, userDID: "did:plc:preview", currentUserDID: nil),
        path: $path
      )
    }
    .previewWithAuthenticatedState()
  }
#endif
