import OSLog
import Petrel
import SwiftUI
struct HashtagView: View {
    let tag: String
  @Binding var path: CatbirdNavigationPath
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale
    @State private var posts: [AppBskyFeedDefs.PostView] = []
    @State private var relatedTags: [String] = []
    @State private var isLoading = false
    @State private var cursor: String?
    @State private var sortByRecent = true // true for "latest", false for "top"
    @State private var languageFilter: String?
    @State private var showFilterSheet = false
    @State private var showSaveSearchSheet = false
    @State private var loadFailed = false
    @State private var loadGeneration = 0
    private let searchHistoryManager = SearchHistoryManager()
    
    private static let contentFilterService = ContentFilterService()
    private static let hashtagRegex = try? NSRegularExpression(pattern: "#([a-zA-Z0-9_]+)")
    private var hashtagTitle: String {
        "#\(tag)"
    }

    var body: some View {
        postsList
            .navigationTitle(hashtagTitle)
            .modifier(HashtagNavigationTitleModifier())
            .safeAreaPadding([.top, .bottom])
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        sceneContext.presentPostComposer(initialText: "#\(tag) ")
                    } label: {
                        Label("Post with #\(tag)", systemImage: "square.and.pencil")
                    }
                    .accessibilityLabel("Post with #\(tag)")
                    .accessibilityIdentifier("hashtag.compose")
                }

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showFilterSheet = true
                    } label: {
                        Label("Language", systemImage: languageFilter == nil
                              ? "line.3.horizontal.decrease.circle"
                              : "line.3.horizontal.decrease.circle.fill")
                    }
                    .accessibilityLabel(
                        Text(
                            "Filter by language, \(languageFilterName)",
                            comment: "Toolbar button accessibility label for hashtag language filter — variable is the selected language name"
                        )
                    )
                    .accessibilityIdentifier("hashtag.languageFilter")
                }

                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Copy Tag", systemImage: "doc.on.doc") {
                            PlatformApplication.copyToClipboard(hashtagTitle)
                            appState.toastManager.show(ToastItem(message: String(localized: "Tag copied"), icon: "number"))
                        }
                        .accessibilityIdentifier("hashtag.copy")
                        Button {
                            showSaveSearchSheet = true
                        } label: {
                            Label("Save Search", systemImage: "bookmark")
                        }

                        Button {
                            openInFullSearch()
                        } label: {
                            Label("Open in Search & Filters", systemImage: "magnifyingglass")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More hashtag options")
                }
            }
            .sheet(isPresented: $showFilterSheet) {
                HashtagFilterView(languageFilter: $languageFilter, onApply: reloadPosts)
            }
            .sheet(isPresented: $showSaveSearchSheet) {
                SaveSearchSheet(
                    query: hashtagTitle,
                    filters: currentHashtagFilterState,
                    contentType: sortByRecent ? .latest : .top,
                    onSave: { name in
                        let saved = SavedSearch(
                            name: name,
                            query: hashtagTitle,
                            filters: currentHashtagFilterState,
                            contentType: sortByRecent ? .latest : .top
                        )
                        searchHistoryManager.saveSearch(saved, userDID: appState.userDID)
                    }
                )
            }
            .onChange(of: sortByRecent) { _, _ in
                reloadPosts()
            }
            .task {
                if posts.isEmpty {
                    await loadPosts()
                }
            }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            sortPicker
                .frame(maxWidth: 320)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("hashtag.sort")

            if languageFilter != nil {
                Button {
                    showFilterSheet = true
                } label: {
                    Label("Language: \(languageFilterName)", systemImage: "line.3.horizontal.decrease")
                        .appFont(AppTextRole.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            if !relatedTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(relatedTags, id: \.self) { relatedTag in
                            CatbirdChip(title: Text(verbatim: "#\(relatedTag)")) {
                                path.append(NavigationDestination.hashtag(relatedTag))
                            }
                        }
                    }
                }
                .accessibilityLabel("Related hashtags")
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var sortPicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            sortOptions.pickerStyle(.menu)
        } else {
            #if compiler(>=6.4)
            if #available(anyAppleOS 27.0, *), !reduceTransparency {
                sortOptions
                    .buttonBorderShape(.capsule)
                    .pickerStyle(.tabs)
            } else {
                sortOptions.pickerStyle(.segmented)
            }
            #else
            sortOptions.pickerStyle(.segmented)
            #endif
        }
    }

    private var sortOptions: some View {
        Picker("Sort posts", selection: $sortByRecent) {
            Text("Latest", comment: "Sort option for most recent posts in a hashtag feed").tag(true)
            Text("Top", comment: "Sort option for top posts in a hashtag feed").tag(false)
        }
    }

    private var languageFilterName: String {
        guard let languageFilter else {
            var resource = LocalizedStringResource(
                "Any language",
                comment: "Filter label when all post languages are shown"
            )
            resource.locale = locale
            return String(localized: resource)
        }
        return locale.localizedString(forLanguageCode: languageFilter) ?? languageFilter
    }

    private var currentHashtagFilterState: SearchFilterState {
        SearchFilterState(
            sort: sortByRecent ? .latest : .top,
            language: languageFilter
        )
    }

    private func openInFullSearch() {
        sceneContext.navigationManager.clearPath(for: 1)
        if let selectTab = sceneContext.navigationManager.tabSelection {
            selectTab(1)
        } else {
            sceneContext.navigationManager.updateCurrentTab(1)
        }
        sceneContext.pendingSearchRequest = AppState.SearchRequest(
            query: hashtagTitle,
            focus: .posts
        )
    }

    private func reloadPosts() {
        posts = []
        cursor = nil
        Task { await loadPosts() }
    }

    private var loadFailedState: some View {
        ContentUnavailableView {
            Label("Couldn’t Load Posts", systemImage: "wifi.exclamationmark")
        } description: {
            Text("Check your connection and try again.")
        } actions: {
            Button("Try Again") {
                Task { await loadPosts() }
            }
            .buttonStyle(.catbird(.primary, size: .md))
        }
        .padding(.vertical, 24)
    }
    
    private var emptyState: some View {
        ContentUnavailableView {
            Label("No matching posts", systemImage: "number")
        } description: {
            if cursor != nil {
                Text("There are no visible matches on this page. Load more to keep looking.")
            } else if languageFilter != nil {
                Text("No visible posts matching #\(tag) in \(languageFilterName) are available.")
            } else {
                Text("No visible posts matching #\(tag) are available.")
            }
        } actions: {
            if languageFilter != nil {
                Button("Change Language") {
                    showFilterSheet = true
                }
            }
            Button {
                sceneContext.presentPostComposer(initialText: "#\(tag) ")
            } label: {
                Label("Create Post", systemImage: "square.and.pencil")
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 24)
    }

    private var postsList: some View {
        Group {
            if isLoading && posts.isEmpty {
                VStack {
                    header
                    Spacer()
                    ProgressView("Loading posts")
                        .frame(maxWidth: .infinity, minHeight: 160)
                    Spacer()
                }
            } else if loadFailed && posts.isEmpty {
                VStack {
                    header
                    loadFailedState
                }
            } else if posts.isEmpty {
                VStack {
                    header
                    emptyState
                    if cursor != nil {
                        Button("Load More") {
                            Task { await loadMorePosts() }
                        }
                    }
                }
            } else {
                PostListCollectionView(
                    posts: posts,
                    headerView: AnyView(header),
                    hasMore: cursor != nil,
                    isLoadingMore: isLoading,
                    footerState: loadFailed ? .failed : (cursor != nil ? (isLoading ? .loading : .hidden) : .hidden),
                    onLoadMore: { await loadMorePosts() },
                    onRefresh: { await loadPosts() },
                    appState: appState,
                    accessibilityIdentifier: "hashtag.posts"
                ) { post in
                    VStack(spacing: 0) {
                        EnhancedFeedPost(
                            feedViewPost: AppBskyFeedDefs.FeedViewPost(post: post),
                            path: $path
                        )

                        Rectangle()
                            .fill(Color.separator)
                            .frame(height: 0.5)
                    }
                }
            }
        }
        .accessibilityIdentifier("hashtag.posts")
    }
    
    private var sortOrder: String {
        sortByRecent ? "latest" : "top"
    }
    
    private var languageCode: LanguageCodeContainer? {
        languageFilter.map { LanguageCodeContainer(languageCode: $0) }
    }
    
    /// Removes posts from muted or blocked accounts, muted words and hidden labels.
    private func applyModeration(to posts: [AppBskyFeedDefs.PostView]) async -> [AppBskyFeedDefs.PostView] {
        let settings = await appState.buildFilterSettings()
        return await Self.contentFilterService.filterSearchPostViews(posts, settings: settings)
    }
    
    private func loadPosts() async {
        loadGeneration += 1
        let generation = loadGeneration
        let isInitial = posts.isEmpty
        isLoading = true
        loadFailed = false
        
        do {
            let signpost = isInitial ? PerformanceSignposts.beginInterval("HashtagOpen") : nil
            defer {
                if let signpost {
                    PerformanceSignposts.endInterval("HashtagOpen", signpost)
                }
            }
            guard generation == loadGeneration else { return }
            guard let client = appState.atProtoClient else {
                loadFailed = true
                isLoading = false
                return
            }
            do {
                let (status, data) = try await client.app.bsky.feed.searchPosts(
                    input: .init(
                        q: "#\(tag)",
                        sort: sortOrder,
                        lang: languageCode,
                        limit: 30
                    )
                )
                guard generation == loadGeneration else { return }
                guard (200..<300).contains(status), let data else {
                    logger.debug("Hashtag posts request failed with status \(status)")
                    loadFailed = true
                    isLoading = false
                    return
                }
                
                let visiblePosts = await applyModeration(to: data.posts)
                guard generation == loadGeneration else { return }
                posts = visiblePosts
                cursor = data.cursor
                isLoading = false
                
                let related = Self.relatedTags(from: data.posts, excluding: tag)
                relatedTags = related
                if related.isEmpty {
                    findPopularTagsInDomain()
                }
            } catch {
                guard generation == loadGeneration else { return }
                logger.debug("Error loading hashtag posts: \(error)")
                loadFailed = true
                isLoading = false
            }
        }
    }
    
    private func loadMorePosts() async {
        guard let currentCursor = cursor, !isLoading else { return }
        let generation = loadGeneration
        isLoading = true
        loadFailed = false
        
        do {
            guard let client = appState.atProtoClient else {
                isLoading = false
                return
            }
            do {
                let (status, data) = try await client.app.bsky.feed.searchPosts(
                    input: .init(
                        q: "#\(tag)",
                        sort: sortOrder,
                        lang: languageCode,
                        limit: 30,
                        cursor: currentCursor
                    )
                )
                guard generation == loadGeneration else { return }
                guard (200..<300).contains(status), let data else {
                    logger.debug("Loading more hashtag posts failed with status \(status)")
                    loadFailed = true
                    isLoading = false
                    return
                }
                
                let visiblePosts = await applyModeration(to: data.posts)
                guard generation == loadGeneration else { return }
                let existing = Set(posts.map { $0.uri.uriString() })
                posts.append(contentsOf: visiblePosts.filter { !existing.contains($0.uri.uriString()) })
                cursor = data.cursor
                isLoading = false
            } catch {
                guard generation == loadGeneration else { return }
                logger.debug("Error loading more hashtag posts: \(error)")
                loadFailed = true
                isLoading = false
            }
        }
    }
    
    nonisolated static func relatedTags(from posts: [AppBskyFeedDefs.PostView], excluding currentTag: String) -> [String] {
        var hashtagCounts: [String: Int] = [:]
        let excluded = currentTag.lowercased()
        
        for post in posts {
            guard let feedPost = post.record.decoded(AppBskyFeedPost.self) else { continue }
            var postTags = Set<String>()
            if let facets = feedPost.facets {
                for facet in facets {
                    for feature in facet.features {
                        if case .appBskyRichtextFacetTag(let tagFeature) = feature {
                            let candidate = tagFeature.tag.lowercased()
                            if candidate != excluded {
                                postTags.insert(candidate)
                            }
                        }
                    }
                }
            }
            if postTags.isEmpty, let regex = hashtagRegex {
                let text = feedPost.text
                let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
                for match in matches {
                    if let range = Range(match.range(at: 1), in: text) {
                        let candidate = String(text[range]).lowercased()
                        if candidate != excluded {
                            postTags.insert(candidate)
                        }
                    }
                }
            }
            for tag in postTags {
                hashtagCounts[tag, default: 0] += 1
            }
        }
        
        return Array(hashtagCounts.sorted { $0.value > $1.value }.prefix(5).map { $0.key })
    }

    // Fallback method to find popular tags in the same domain when initial search yields no tags
    private func findPopularTagsInDomain() {
        Task {
            do {
                guard let client = appState.atProtoClient else { return }
                let searchTerm = getTopicFromTag(tag)
                let (_, data) = try await client.app.bsky.feed.searchPosts(
                    input: .init(
                        q: searchTerm,
                        sort: "top",
                        limit: 20
                    )
                )
                if let posts = data?.posts {
                    let tags = Self.relatedTags(from: posts, excluding: tag)
                    if !tags.isEmpty {
                        await MainActor.run {
                            if relatedTags.isEmpty {
                                relatedTags = tags
                            }
                        }
                    }
                }
            } catch {
                logger.debug("Error finding popular domain tags: \(error)")
            }
        }
    }

    // Helper to get broader topic from specific tag
    private func getTopicFromTag(_ tag: String) -> String {
        // Map common subtopics to broader topics
        let topicMappings = [
            "javascript": "programming",
            "typescript": "programming",
            "swiftui": "ios",
            "uikit": "ios"
        ]
        
        return topicMappings[tag.lowercased()] ?? tag
    }
}

private struct HashtagNavigationTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

// Simple filter view
struct HashtagFilterView: View {
    @Binding var languageFilter: String?
    var onApply: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    /// Edited locally so Cancel leaves the applied language untouched.
    @State private var draftLanguage: String?
    
    init(languageFilter: Binding<String?>, onApply: @escaping () -> Void) {
        self._languageFilter = languageFilter
        self.onApply = onApply
        self._draftLanguage = State(initialValue: languageFilter.wrappedValue)
    }
    
    private var sortedLanguages: [LanguageOption] {
        LanguageOption.supportedLanguages.sorted {
            if $0.isPreferred != $1.isPreferred { return $0.isPreferred }
            return $0.localizedName(in: locale).localizedStandardCompare($1.localizedName(in: locale)) == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Language") {
                    Picker("Language", selection: $draftLanguage) {
                        Text("Any", comment: "Language filter option to include posts in any language").tag(String?.none)
                        ForEach(sortedLanguages) { language in
                            Text(language.localizedName(in: locale))
                                .tag(String?.some(language.code))
                        }
                    }
                }
            }
            .navigationTitle("Post Language")
            .modifier(HashtagNavigationTitleModifier())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        if languageFilter != draftLanguage {
                            languageFilter = draftLanguage
                            onApply()
                        }
                        dismiss()
                    }
                }
            }
        }
    }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    NavigationStack {
        HashtagView(tag: "bluesky", path: .constant(CatbirdNavigationPath()))
        }
  }
}
#endif

