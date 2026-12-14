//
//  MoreView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 4/3/25.
//

import SwiftUI

// MARK: - More View
struct MoreView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    /// The view model of the profile whose sections these rows open; the sections reuse it.
    let viewModel: ProfileViewModel
  @Binding var path: CatbirdNavigationPath
    @State private var isNavigating = false

    // Tabs to show in the More menu (hiding known-empty sections on other users' profiles)
    private let allMoreTabs = [ProfileTab.likes, ProfileTab.lists, ProfileTab.starterPacks, ProfileTab.feeds, ProfileTab.videos]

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
            if let associated = viewModel.profile?.associated?.lists {
                return associated
            }
            return viewModel.lists.isEmpty ? nil : viewModel.lists.count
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
                    HStack(spacing: Space.lg) {
                        // Tab icon
                        Image(systemName: tab.systemImage)
                            .appFont(AppTextRole.title3)
                            .foregroundStyle(theme.text(.secondary))
                            .frame(width: Space.xxl, height: Space.xxl)
                        
                        // Tab info
                        VStack(alignment: .leading, spacing: Space.hairline) {
                            Text(tab.title)
                                .appFont(AppTextRole.headline)
                                .foregroundStyle(theme.text(.primary))
                            
                            Text(tab.subtitle)
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(theme.text(.secondary))
                        }
                        
                        Spacer()

                        if let count = itemCount(for: tab) {
                            CatbirdBadge(
                                Text(verbatim: CountFormatter.format(count)),
                                tone: .neutral
                            )
                        }
                        
                        // Chevron
                        Image(systemName: "chevron.forward")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(theme.text(.tertiary))
                    }
                    .padding(.horizontal, Space.xl)
                    .padding(.vertical, Space.lg)
                    .frame(minHeight: ControlHeight.minHitTarget)
                    .background(theme.surface(.card))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                
                if tab != tabs.last {
                    CatbirdHairline()
                        .padding(.leading, Space.x5l + Space.md)
                }
            }
        }
        .catbirdCard(.panel, radius: .md)
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.lg)
        .onAppear { isNavigating = false }

        Spacer(minLength: 100)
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
