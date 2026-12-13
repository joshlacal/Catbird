import NukeUI
import Petrel
import SwiftUI

struct ProfileSectionView: View {
    let viewModel: ProfileViewModel
    let tab: ProfileTab
    @Binding var path: CatbirdNavigationPath
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var catbirdTheme
    @State private var isInitialLoading = true
    @State private var hasLoaded = false
    @State private var loadError: Error?
    @State private var showingCreateList = false
    @State private var showingCreateStarterPack = false
    
    var body: some View {
        Group {
            if tab == .videos {
                // The section reuses the profile screen's view model, whose `userDID` is the
                // identifier the screen was opened with and can be a handle. Streamplace resolves
                // the repo's PDS from a DID document, so it needs the loaded profile's DID.
                StreamplaceVideoListView(userDID: viewModel.profile?.did.didString() ?? viewModel.userDID)
            } else if isInitialLoading {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = loadError {
                ContentUnavailableView {
                    Label {
                        Text(sectionLoadFailureTitle(for: tab))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                } description: {
                    Text(
                        UserFacingError.message(for: error, action: sectionLoadAction(for: tab))
                            ?? String(
                                localized: "Check your connection and try again.",
                                comment: "Fallback recovery suggestion when loading a profile section fails."
                            )
                    )
                } actions: {
                    Button("Try Again") {
                        Task { await loadContent() }
                    }
                    .buttonStyle(.catbird(.primary, size: .md))
                }
            } else {
                // Main content view once loading is complete
                contentForTab
            }
        }
        .navigationTitle(tab.title)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .task {
            // Load once; returning from a pushed list or post shouldn't reload and flash a spinner.
            guard !hasLoaded else { return }
            await loadContent()
        }
        .sheet(isPresented: $showingCreateList) {
            CreateListView(isPresentedAsSheet: true) { created in
                path.append(NavigationDestination.listFeed(created.uri))
                Task {
                    try? await viewModel.refreshLists()
                }
            }
        }
        .sheet(isPresented: $showingCreateStarterPack) {
            StarterPackWizardView(mode: .create) { uri in
                path.append(NavigationDestination.starterPack(uri))
                Task {
                    try? await viewModel.refreshStarterPacks()
                }
            }
        }
    }
    
    // Loads (or reloads) the first page for this section and records any failure.
    private func loadContent() async {
        if !hasLoaded {
            isInitialLoading = true
        }
        loadError = nil

        do {
            try await refreshContent()
        } catch {
            // A load cancelled because the view went away stays unloaded, so the
            // next appearance loads again instead of showing an empty section.
            guard !Task.isCancelled else { return }
            loadError = error
        }
        guard !Task.isCancelled else { return }

        hasLoaded = true
        isInitialLoading = false
    }

    private func refreshContent() async throws {
        switch tab {
        case .likes:
            try await viewModel.refreshLikes()
        case .lists:
            try await viewModel.refreshLists()
        case .starterPacks:
            try await viewModel.refreshStarterPacks()
        case .feeds:
            try await viewModel.refreshFeeds()
        default:
            break
        }
    }
    
    // MARK: - Section Layout

    /// Liked posts scroll in the same post list as the profile's Posts tab and the home feed,
    /// so their rows get the feed's spacing and full-width hairlines. The other sections, and
    /// Likes while it loads or is empty, use a plain list.
    @ViewBuilder
    private var contentForTab: some View {
        if tab == .likes, !likedPostEntries.isEmpty {
            likedPostsList
        } else {
            sectionList
        }
    }

    private var sectionList: some View {
        List {
            Group {
                switch tab {
                case .likes:
                    likesStateRow
                case .lists:
                    listsList
                case .starterPacks:
                    starterPacksList
                case .feeds:
                    feedsList
                default:
                    Text("Content not available")
                        .padding()
                }
            }
            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .modifier(SectionTitleDisplayModifier())
        .refreshable {
            await loadContent()
        }
    }

  // MARK: - Likes

  /// Liked posts as list rows. The signed-in account's own likes come back as feed items;
  /// another account's come from its like records as plain posts.
  private var likedPostEntries: [PostListEntry] {
    if viewModel.isCurrentUser {
      return viewModel.likes.map { .feedPost(EquatableBox($0)) }
    }
    return viewModel.otherUserLikes.map { .post(EquatableBox($0)) }
  }

  private var likedPostsList: some View {
    PostListCollectionView(
      entries: likedPostEntries,
      rowView: { entry in AnyView(likedPostRow(entry)) },
      hasMore: viewModel.hasMoreLikes,
      isLoadingMore: viewModel.isLoadingLikes,
      footerState: likesFooterState,
      onLoadMore: { await viewModel.loadMoreLikes() },
      onRefresh: { await loadContent() },
      appState: appState,
      accessibilityIdentifier: "profile.likes.posts"
    )
    .modifier(SectionTitleDisplayModifier())
  }

  private var likesFooterState: PostListFooterState {
    if viewModel.likesNextPageFailed { return .failed }
    return viewModel.hasMoreLikes && viewModel.isLoadingLikes ? .loading : .hidden
  }

  /// Matches the home feed: the same post component, spacing, and full-width hairline divider.
  @ViewBuilder
  private func likedPostRow(_ entry: PostListEntry) -> some View {
    VStack(spacing: 0) {
      switch entry {
      case .feedPost(let box):
        EnhancedFeedPost(boxedPost: box, path: $path)
      case .post(let box):
        EnhancedFeedPost(feedViewPost: AppBskyFeedDefs.FeedViewPost(post: box.value), path: $path)
      case .bookmark:
        EmptyView()
      }

      CatbirdHairline(extent: .fullWidth)
    }
  }

  /// What Likes shows before it has any posts: the first load or the empty state.
  @ViewBuilder
  private var likesStateRow: some View {
    if viewModel.isLoadingLikes {
      ProgressView("Loading…")
        .frame(maxWidth: .infinity, minHeight: 100)
        .padding()
        .listRowSeparator(.hidden)
    } else if viewModel.isCurrentUser {
      emptyContentView("No Likes", "You haven’t liked any posts yet.")
    } else {
      emptyContentView("No Likes", "This user hasn’t liked any posts yet.")
    }
  }

  @ViewBuilder
  private var listsList: some View {
    if viewModel.isLoadingLists && viewModel.lists.isEmpty {
      ProgressView("Loading…")
        .frame(maxWidth: .infinity, minHeight: 100)
        .padding()
    } else if viewModel.lists.isEmpty {
      VStack(spacing: Space.lg) {
        emptyContentView(
          "No Lists",
          viewModel.isCurrentUser
            ? LocalizedStringResource("You haven’t created any lists yet.", comment: "Empty state message on the user's own Lists profile section.")
            : LocalizedStringResource("This user hasn’t created any lists yet.", comment: "Empty state message on another user's Lists profile section.")
        )

        if viewModel.isCurrentUser {
          Button {
            showingCreateList = true
          } label: {
            Label("Create List", systemImage: "plus")
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
      }
    } else {
      if viewModel.isCurrentUser {
        Button {
          showingCreateList = true
        } label: {
          HStack(spacing: Space.sm) {
            Image(systemName: "plus.circle.fill")
              .foregroundStyle(catbirdTheme.accentChrome)
            Text("Create List")
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(catbirdTheme.accentText)
            Spacer()
          }
          .padding(.horizontal, Space.screenMargin)
          .padding(.vertical, Space.sm)
          .frame(minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        CatbirdHairline(extent: .fullWidth)
      }

      ForEach(viewModel.lists, id: \.uri) { list in
        Button {
          path.append(NavigationDestination.listFeed(list.uri))
        } label: {
          ListRow(list: list)
        }
        .buttonStyle(.plain)
        .padding(.vertical, Space.xs)
        .modifier(SectionRowLayout(isFirst: !viewModel.isCurrentUser && list.uri == viewModel.lists.first?.uri))
      }

      // Pagination trigger & loading indicator
      if viewModel.hasMoreLists {
        if viewModel.isLoadingLists {
          ProgressView()
            .padding()
            .frame(maxWidth: .infinity)
        } else {
          Color.clear.frame(height: 20)
            .onAppear {
              Task { await viewModel.loadMoreLists() }
            }
        }
      }
    }
  }

  @ViewBuilder
  private var starterPacksList: some View {
    if viewModel.isLoadingStarterPacks && viewModel.starterPacks.isEmpty {
      ProgressView("Loading…")
        .frame(maxWidth: .infinity, minHeight: 100)
        .padding()
    } else if viewModel.starterPacks.isEmpty {
      VStack(spacing: 16) {
        emptyContentView(
          "No Starter Packs",
          viewModel.isCurrentUser
            ? LocalizedStringResource("You haven’t created any starter packs yet.", comment: "Empty state message on the user's own Starter Packs profile section.")
            : LocalizedStringResource("This user hasn’t created any starter packs yet.", comment: "Empty state message on another user's Starter Packs profile section.")
        )
        
        if viewModel.isCurrentUser {
          Button {
            showingCreateStarterPack = true
          } label: {
            HStack(spacing: 8) {
              Image(systemName: "plus")
              Text("Create Starter Pack")
            }
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
      }
    } else {
      if viewModel.isCurrentUser {
        Button {
          showingCreateStarterPack = true
        } label: {
          HStack {
            Image(systemName: "plus.circle.fill")
              .foregroundColor(.accentColor)
            Text("Create Starter Pack")
              .appFont(AppTextRole.subheadline)
              .fontWeight(.semibold)
              .foregroundColor(.accentColor)
            Spacer()
          }
          .padding(.horizontal)
          .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        
        Divider()
      }
      
      ForEach(viewModel.starterPacks, id: \.uri) { pack in
        Button {
          path.append(NavigationDestination.starterPack(pack.uri))
        } label: {
          StarterPackRowView(pack: pack)
        }
        // The row pads its own sides, so it takes no list inset of its own.
        .modifier(SectionRowLayout(
          isFirst: !viewModel.isCurrentUser && pack.uri == viewModel.starterPacks.first?.uri,
          horizontalInset: 0
        ))
      }

      // Pagination trigger & loading indicator
      if viewModel.hasMoreStarterPacks {
        if viewModel.isLoadingStarterPacks {
          ProgressView()
            .padding()
            .frame(maxWidth: .infinity)
        } else {
          Color.clear.frame(height: 20)
            .onAppear {
              Task { await viewModel.loadStarterPacks() }
            }
        }
      }
    }
  }
  @ViewBuilder
  private var feedsList: some View {
    if viewModel.isLoadingFeeds && viewModel.feeds.isEmpty {
      ProgressView("Loading…")
        .frame(maxWidth: .infinity, minHeight: 100)
        .padding()
    } else if viewModel.feeds.isEmpty {
      emptyContentView(
        "No Feeds",
        viewModel.isCurrentUser
          ? LocalizedStringResource("You haven’t created any feeds yet.", comment: "Empty state message on the user's own Feeds profile section.")
          : LocalizedStringResource("This user hasn’t created any feeds yet.", comment: "Empty state message on another user's Feeds profile section.")
      )
    } else {
      ForEach(viewModel.feeds, id: \.uri) { feed in
        Button {
          appState.feedGeneratorInfoCache.store(feed)
          path.append(NavigationDestination.feed(feed.uri))
        } label: {
          FeedRowView(feed: feed)
        }
        .buttonStyle(.plain)
        .modifier(SectionRowLayout(isFirst: feed.uri == viewModel.feeds.first?.uri))
      }

      // Pagination trigger & loading indicator
      if viewModel.hasMoreFeeds {
        if viewModel.isLoadingFeeds {
          ProgressView()
            .padding()
            .frame(maxWidth: .infinity)
        } else {
          Color.clear.frame(height: 20)
            .onAppear {
              Task { await viewModel.loadMoreFeeds() }
            }
        }
      }
    }
  }

  @ViewBuilder
  private func emptyContentView(_ title: LocalizedStringResource, _ message: LocalizedStringResource) -> some View {
    VStack(spacing: 16) {
      Spacer()

      Image(systemName: tab.systemImage)
        .appFont(size: 48)
        .foregroundColor(.secondary)

      Text(title)
        .appFont(AppTextRole.title3)
        .fontWeight(.semibold)

      Text(message)
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal)

      Spacer()
    }
    .frame(maxWidth: .infinity, minHeight: 300)
    .listRowSeparator(.hidden)
  }
}

private func sectionLoadFailureTitle(for tab: ProfileTab) -> LocalizedStringResource {
    switch tab {
    case .likes:
        return LocalizedStringResource("Couldn’t Load Likes", comment: "Error title when loading a profile's Likes section fails.")
    case .lists:
        return LocalizedStringResource("Couldn’t Load Lists", comment: "Error title when loading a profile's Lists section fails.")
    case .starterPacks:
        return LocalizedStringResource("Couldn’t Load Starter Packs", comment: "Error title when loading a profile's Starter Packs section fails.")
    case .feeds:
        return LocalizedStringResource("Couldn’t Load Feeds", comment: "Error title when loading a profile's Feeds section fails.")
    case .videos:
        return LocalizedStringResource("Couldn’t Load Videos", comment: "Error title when loading a profile's Videos section fails.")
    default:
        return LocalizedStringResource("Couldn’t Load Section", comment: "Error title when loading a profile section fails.")
    }
}

private func sectionLoadAction(for tab: ProfileTab) -> String {
    switch tab {
    case .likes: return "load likes"
    case .lists: return "load lists"
    case .starterPacks: return "load starter packs"
    case .feeds: return "load feeds"
    case .videos: return "load videos"
    default: return "load this section"
    }
}

// MARK: - Row Layout

/// Lays a Lists, Starter Packs or Feeds row out like a feed row: screen-margin sides, no extra
/// list padding above or below, and a separator that runs the full width like the feed's
/// hairlines instead of starting under the row's text.
private struct SectionRowLayout: ViewModifier {
  let isFirst: Bool
  var horizontalInset: CGFloat = Space.screenMargin

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, horizontalInset)
      .listRowInsets(EdgeInsets())
      .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
      .alignmentGuide(.listRowSeparatorTrailing) { dimension in dimension.width }
      .listRowSeparator(isFirst ? .hidden : .automatic, edges: .top)
  }
}

/// Keeps the section's title inline on iOS, where the large title would push the first row down.
private struct SectionTitleDisplayModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

/// Shows a profile's More section for any account, independent of which profile screen
/// registered the navigation destination.
struct ProfileSectionHostView: View {
    let tab: ProfileTab
    @Binding var path: CatbirdNavigationPath
    @State private var viewModel: ProfileViewModel

    /// - Parameter profileViewModel: The view model of the profile screen that opened this
    ///   section, reused when it is for `did` and this account; otherwise this view loads the
    ///   profile itself.
    init(
        did: String, tab: ProfileTab, appState: AppState, path: Binding<CatbirdNavigationPath>,
        profileViewModel: ProfileViewModel? = nil
    ) {
        self.tab = tab
        self._path = path
        self._viewModel = State(
            initialValue: Self.reusableViewModel(profileViewModel, for: did, viewer: appState.userDID)
                ?? ProfileViewModel(
                    client: appState.atProtoClient,
                    userDID: did,
                    currentUserDID: appState.userDID
                ))
    }

    /// `candidate` when it is the view model of the profile `did` names, by DID or by the
    /// identifier it was opened with, as seen by `viewer`, the signed-in account. One that has
    /// not loaded yet loads in `.task`. The viewer check keeps a view model built for another
    /// signed-in account, with that account's view of the profile, out of this one's section.
    static func reusableViewModel(
        _ candidate: ProfileViewModel?, for did: String, viewer: String?
    ) -> ProfileViewModel? {
        guard let candidate,
              candidate.currentUserDID == viewer,
              candidate.userDID == did || candidate.profile?.did.didString() == did
        else { return nil }
        return candidate
    }

    var body: some View {
        Group {
            if viewModel.profile != nil {
                ProfileSectionView(viewModel: viewModel, tab: tab, path: $path)
            } else if let error = viewModel.error {
                ContentUnavailableView {
                    Label {
                        Text(sectionLoadFailureTitle(for: tab))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                } description: {
                    Text((error as? ProfileError)?.errorDescription
                        ?? UserFacingError.message(for: error, action: "load this profile")
                        ?? String(localized: "Try again.", comment: "Generic retry prompt when loading a profile section fails."))
                } actions: {
                    Button("Try Again") {
                        Task { await viewModel.loadProfile() }
                    }
                    .buttonStyle(.catbird(.primary, size: .md))
                }
                .navigationTitle(tab.title)
            } else {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle(tab.title)
            }
        }
        .task {
            if viewModel.profile == nil {
                await viewModel.loadProfile()
            }
        }
    }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    NavigationStack {
        ProfileSectionView(
          viewModel: ProfileViewModel(
            client: nil,
            userDID: "did:example:user",
            currentUserDID: "did:example:current"
          ),
          tab: .likes,
          path: .constant(CatbirdNavigationPath())
        )
      }
  }
}
#endif

