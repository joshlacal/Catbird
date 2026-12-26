import Petrel
import SwiftUI

/// App Store-style Storefront for discovering ATProto feeds:
/// 3-row horizontal paging carousels, dynamic zero-maintenance shelves
/// (Popular on Bluesky, Liked by People You Follow, By Catbird, By Category),
/// first-class search returning compact instant-add rows, and a bridge to Scene Explorer.
struct FeedDiscoveryStorefrontView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.catbirdTheme) private var theme
  @Bindable var storefront: FeedStorefrontViewModel
  @Bindable var searchModel: FeedDiscoveryViewModel
  let preview: FeedDiscoveryPreviewModel

  let onSelectFeed: (AppBskyFeedDefs.GeneratorView) -> Void
  let onSeeAllShelf: (FeedShelfDestination) -> Void
  let onOpenFeed: (AppBskyFeedDefs.GeneratorView) -> Void
  let onOpenProfile: (String) -> Void
  let onOpenPost: (ATProtocolURI) -> Void
  let onOpenSceneExplorer: () -> Void

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: reduceMotion)
  }

  private var featuredFeed: AppBskyFeedDefs.GeneratorView? {
    storefront.feeds(for: .science).first ?? storefront.popularFeeds.first
  }

  private func selectCategory(_ category: FeedDiscoveryCategory) {
    Motion.withAnimation(.instant, reduceMotion: effectiveReduceMotion) { storefront.selectedCategory = category }
    storefront.loadCategoryIfNeeded(category)
  }

  private var isSearching: Bool {
    !searchModel.normalizedQuery.isEmpty
  }

  var body: some View {
    Group {
      if isSearching {
        searchResultsBody
      } else {
        storefrontBody
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("feed.discovery.storefront")
    .searchable(text: $searchModel.query, prompt: "Search feeds")
    .onSubmit(of: .search) { searchModel.submit() }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button("Refresh", systemImage: "arrow.clockwise") {
          if isSearching { searchModel.refresh() } else { storefront.refresh() }
        }
        .disabled(isSearching
          ? (searchModel.isInitialLoading || searchModel.isRefreshing)
          : (storefront.isInitialLoading || storefront.isRefreshing))
      }
    }
  }

  private var storefrontBody: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Space.xxl) {
        if let error = appState.feedLibraryActions.refreshError {
          ErrorStateView(
            message: error,
            style: .compact,
            retryAction: {
              Task { await appState.feedLibraryActions.refresh() }
            }
          )
          .padding(.horizontal, Space.screenMargin)
        }

        categoryFilterStrip

        if let selectedCategory = storefront.selectedCategory {
          selectedCategorySection(selectedCategory)
        } else {
          allShelvesContent
        }
      }
      .padding(.top, Space.sm)
      .padding(.bottom, Space.x6l + Space.xl)
    }
    .scrollDismissesKeyboard(.interactively)
    .refreshable { storefront.refresh() }
  }

  private var categoryFilterStrip: some View {
    ScrollView(.horizontal) {
      HStack(spacing: Space.sm) {
        categoryPill(
          title: String(localized: "All", comment: "Category filter chip showing all feed categories"),
          symbol: "sparkles",
          isSelected: storefront.selectedCategory == nil
        ) {
          Motion.withAnimation(.instant, reduceMotion: effectiveReduceMotion) { storefront.selectedCategory = nil }
        }
        .accessibilityIdentifier("feed.storefront.category.all")

        ForEach(FeedDiscoveryCategory.allCases) { category in
          let selected = storefront.selectedCategory == category
          categoryPill(
            title: category.shortTitle, symbol: category.symbolName, hue: category.hue, isSelected: selected
          ) {
            if selected {
              Motion.withAnimation(.instant, reduceMotion: effectiveReduceMotion) { storefront.selectedCategory = nil }
            } else {
              selectCategory(category)
            }
          }
          .accessibilityIdentifier("feed.storefront.category.\(category.id)")
        }
      }
      .padding(.horizontal, Space.screenMargin)
    }
    .scrollIndicators(.hidden)
  }

  private func categoryPill(
    title: String,
    symbol: String,
    hue: CatbirdHue? = nil,
    isSelected: Bool,
    action: @escaping () -> Void
  ) -> some View {
    CatbirdChip(
      title: Text(verbatim: title), systemImage: symbol, hue: hue, isSelected: isSelected, action: action)
  }

  @ViewBuilder
  private var allShelvesContent: some View {
    if storefront.isInitialLoading && storefront.popularFeeds.isEmpty {
      ProgressView("Loading feeds…")
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.x6l)
    } else if let error = storefront.initialError, storefront.popularFeeds.isEmpty {
      ErrorStateView(message: error, style: .compact, retryAction: { storefront.refresh() })
        .padding(.horizontal, Space.screenMargin)
    } else {
      if let error = storefront.refreshError {
        ErrorStateView(message: error, style: .compact, retryAction: { storefront.refresh() })
          .padding(.horizontal, Space.screenMargin)
      }

      if let featuredFeed {
        FeedDiscoveryFeaturedCard(
          feed: featuredFeed, preview: preview,
          onSelectFeed: { onSelectFeed(featuredFeed) }, onOpenFeed: { onOpenFeed(featuredFeed) },
          onOpenProfile: onOpenProfile, onOpenPost: onOpenPost, onSelectCategory: selectCategory
        )
        .id(featuredFeed.id)
        .padding(.horizontal, Space.screenMargin)
      }

      popularShelf
      followLikedShelf
      catbirdShelf
      categoryShelves
      sceneExplorerCalloutCard
        .padding(.horizontal, Space.screenMargin)
    }
  }

  @ViewBuilder
  private var popularShelf: some View {
    if !storefront.popularFeeds.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        FeedShelfHeader(
          title: String(localized: "Popular on Bluesky", comment: "Feed discovery shelf title for popular community feeds"),
          subtitle: String(localized: "Top community feeds right now", comment: "Feed discovery shelf subtitle for popular community feeds"),
          onSeeAll: { onSeeAllShelf(.popular) }
        )
        FeedStorefrontCarousel(
          items: Array(storefront.popularFeeds.prefix(18)),
          rowsPerColumn: 3,
          feedForItem: { $0 },
          onSelect: onSelectFeed,
          onOpen: onOpenFeed
        )
      }
      .accessibilityIdentifier("feed.storefront.shelf.popular")
    }
  }

  @ViewBuilder
  private var followLikedShelf: some View {
    if !storefront.followLikedFeeds.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        FeedShelfHeader(
          title: storefront.followLikedShelfTitle,
          subtitle: storefront.followLikedShelfSubtitle,
          onSeeAll: storefront.followLikedFeeds.count > 6 ? { onSeeAllShelf(.followLiked) } : nil
        )
        FeedStorefrontCarousel(
          items: Array(storefront.followLikedFeeds.prefix(15)),
          rowsPerColumn: 3,
          feedForItem: \.feed,
          subtitleForItem: \.socialProofSubtitle,
          onSelect: onSelectFeed,
          onOpen: onOpenFeed
        )
      }
      .accessibilityIdentifier("feed.storefront.shelf.followLiked")
    } else if storefront.isLoadingFollowLiked {
      VStack(alignment: .leading, spacing: Space.sm) {
        FeedShelfHeader(
          title: String(localized: "Liked by People You Follow", comment: "Feed discovery shelf title showing feeds liked by followed accounts"),
          subtitle: String(localized: "Checking feeds across your network…", comment: "Loading subtitle while checking feeds liked by followed accounts")
        )
        ProgressView()
          .controlSize(.small)
          .padding(.horizontal, Space.screenMargin)
      }
    }
  }

  @ViewBuilder
  private var catbirdShelf: some View {
    if !storefront.catbirdFeeds.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        FeedShelfHeader(
          title: String(localized: "Made by Catbird", comment: "Feed discovery shelf title for official Catbird feeds"),
          subtitle: String(localized: "First-party feeds tuned for discovery", comment: "Feed discovery shelf subtitle for official Catbird feeds")
        )
        FeedStorefrontCarousel(
          items: storefront.catbirdFeeds,
          rowsPerColumn: 3,
          feedForItem: { $0 },
          onSelect: onSelectFeed,
          onOpen: onOpenFeed
        )
      }
      .accessibilityIdentifier("feed.storefront.shelf.catbird")
    }
  }
}

extension FeedDiscoveryStorefrontView {
  private var categoryShelves: some View {
    ForEach(storefront.populatedCategories) { category in
      let categoryFeeds = storefront.feeds(for: category)
      if !categoryFeeds.isEmpty {
        VStack(alignment: .leading, spacing: Space.sm) {
          FeedShelfHeader(
            title: category.title,
            onSeeAll: {
              storefront.loadCategoryIfNeeded(category)
              onSeeAllShelf(.category(category))
            }
          )
          FeedStorefrontCarousel(
            items: Array(categoryFeeds.prefix(12)),
            rowsPerColumn: 3,
            feedForItem: { $0 },
            onSelect: onSelectFeed,
            onOpen: onOpenFeed
          )
        }
        .accessibilityIdentifier("feed.storefront.shelf.category.\(category.id)")
      }
    }
  }

  private func selectedCategorySection(_ category: FeedDiscoveryCategory) -> some View {
    let feeds = storefront.feeds(for: category)
    return VStack(alignment: .leading, spacing: Space.md) {
      FeedShelfHeader(
        title: category.title,
        subtitle: String(localized: "Tap any feed for live posts and posting pace", comment: "Category feed shelf subtitle")
      )
      if feeds.isEmpty && storefront.isLoading(category: category) {
        ProgressView("Loading \(category.title)…")
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.x5l)
      } else if feeds.isEmpty {
        CatbirdEmptyState(
          "No \(category.title) feeds yet", message: "Try searching directly or pick another category."
        )
        .padding(.vertical, Space.xxl)
      } else {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(feeds.enumerated()), id: \.element.id) { index, feed in
            FeedStorefrontRow(feed: feed, onSelect: { onSelectFeed(feed) }, onOpen: { onOpenFeed(feed) })
              .padding(.horizontal, Space.screenMargin)
            if index < feeds.count - 1 { rowSeparator }
          }
        }
        if storefront.isLoading(category: category) {
          ProgressView().frame(maxWidth: .infinity).padding(.vertical, Space.md)
        } else if storefront.categoryCursors[category] != nil {
          Button("Load More \(category.shortTitle) Feeds") {
            storefront.loadCategoryIfNeeded(category, loadMore: true)
          }
          .buttonStyle(.catbird(.tonal, fullWidth: true))
          .padding(.horizontal, Space.screenMargin)
        }
      }
    }
  }

  private var sceneExplorerCalloutCard: some View {
    Button(action: onOpenSceneExplorer) {
      HStack(spacing: Space.md) {
        CatbirdSymbolTile(glyph: .symbol("sparkles"))
          .frame(width: AvatarSize.lg, height: AvatarSize.lg)
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text("Explore Scenes with Catbird Intelligence")
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
          Text("Map 1,000+ live communities, duel your taste, and build a balanced lineup.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(Space.md)
      .catbirdCard(.embed)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("feed.storefront.openSceneExplorer")
  }
}

extension FeedDiscoveryStorefrontView {
  private var rowSeparator: some View {
    CatbirdHairline(extent: .leadingInset(Space.screenMargin + FeedStorefrontRow.textLeading))
  }

  fileprivate var searchResultsBody: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        if searchModel.isInitialLoading {
          ProgressView("Searching feeds…")
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.x6l)
        } else if let error = searchModel.initialError, searchModel.items.isEmpty {
          ErrorStateView(message: error, style: .compact, retryAction: { searchModel.retry() })
            .padding(Space.lg)
        } else if searchModel.items.isEmpty {
          ContentUnavailableView {
            Label("No matching feeds", systemImage: "magnifyingglass")
          } description: {
            Text("No feeds found for “\(searchModel.resultQuery.isEmpty ? searchModel.normalizedQuery : searchModel.resultQuery)”.")
          } actions: {
            Button("Back to Storefront") { searchModel.query = "" }
              .buttonStyle(.catbird(.tonal))
          }
          .padding(.vertical, Space.x5l)
        } else {
          if searchModel.isRefreshing {
            ProgressView("Updating results…")
              .controlSize(.small)
              .frame(maxWidth: .infinity)
              .padding(.vertical, Space.sm)
          }
          if let error = searchModel.refreshError {
            ErrorStateView(message: error, style: .compact, retryAction: { searchModel.retry() })
              .padding(Space.lg)
          }
          ForEach(Array(searchModel.items.enumerated()), id: \.element.id) { index, feed in
            FeedStorefrontRow(feed: feed, onSelect: { onSelectFeed(feed) }, onOpen: { onOpenFeed(feed) })
              .padding(.horizontal, Space.screenMargin)
            if index < searchModel.items.count - 1 { rowSeparator }
          }
          searchPagingFooter.padding(Space.lg)
        }
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .accessibilityIdentifier("feed.discovery.searchResults")
  }

  @ViewBuilder
  private var searchPagingFooter: some View {
    if let error = searchModel.pagingError {
      ErrorStateView(message: error, style: .compact, retryAction: { searchModel.loadMore() })
    } else if searchModel.isLoadingMore {
      ProgressView("Loading more feeds…").frame(maxWidth: .infinity)
    } else if searchModel.cursor != nil {
      Button("Load More Feeds") { searchModel.loadMore() }
        .buttonStyle(.catbird(.tonal, fullWidth: true))
        .disabled(searchModel.isRefreshing || searchModel.normalizedQuery != searchModel.resultQuery)
    }
  }
}
