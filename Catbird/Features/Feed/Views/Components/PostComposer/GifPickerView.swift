import SwiftUI
import NukeUI
import Petrel
import AVFoundation
import AVKit

// MARK: - GIF API Models
// JSON shape is the Tenor v2 schema; Klipy mirrors it as a drop-in replacement.
// The catbird.blue Caddy proxy routes /klipy/v2/* to api.klipy.com with the API key injected server-side.

struct TenorSearchResponse: Codable {
    let results: [TenorGif]
    let next: String?
}

struct TenorCategoriesResponse: Codable {
    let tags: [TenorCategory]
}

struct TenorCategory: Codable, Identifiable {
    let searchterm: String
    let path: String
    let image: String
    let name: String
    
    var id: String { searchterm }
}

// MARK: - GIF Picker View

struct GifPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.catbirdTheme) private var theme
    @State private var searchText = ""
    @State private var gifs: [TenorGif] = []
    @State private var categories: [TenorCategory] = []
    @State private var suggestions: [String] = []
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasSearched = false
    @State private var nextCursor: String?
    @State private var currentQuery: String?
    @State private var selectedCategory: TenorCategory?
    @State private var showingSearch = false
    @State private var showingSuggestions = false
    @State private var searchTask: Task<Void, Never>?
    @State private var suppressAutocompleteForText: String?
    @State private var isLoadingCategories = false
    @State private var categoriesFailed = false
    @State private var searchFailed = false

    let onGifSelected: (TenorGif) -> Void
    
    private var gridColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: Space.md),
            GridItem(.flexible(), spacing: Space.md)
        ]
    }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Search bar
                searchSection

                // Show suggestions, search results, or categories
                if showingSuggestions && !suggestions.isEmpty {
                    suggestionsSection
                } else if showingSearch || isLoading || hasSearched {
                    searchResultsSection
                } else {
                    categoriesSection
                }
            }
            .navigationTitle("Add GIF")
            .modifier(GifPickerInlineTitleModifier())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            .task {
                await loadCategories()
            }
            .onDisappear {
                searchTask?.cancel()
            }
        }
    }
    
    // MARK: - Search Section
    
    private var searchSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.sm) {
                if showingSearch {
                    Button(action: returnToCategories) {
                        Image(systemName: "chevron.backward")
                            .catbirdSymbol(.compact, weight: .semibold)
                            .foregroundStyle(theme.accentText)
                            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to GIF categories")
                }

                HStack(spacing: Space.sm) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(theme.text(.secondary))
                    
                    TextField("Search GIFs…", text: $searchText)
                        .textFieldStyle(PlainTextFieldStyle())
                        .onSubmit {
                            showingSuggestions = false
                            searchTask?.cancel()
                            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !query.isEmpty else { return }
                            Task {
                                await searchGifs(query: query)
                            }
                        }
                        .onChange(of: searchText) { _, newValue in
                            searchTask?.cancel()
                            if suppressAutocompleteForText == newValue {
                                suppressAutocompleteForText = nil
                                return
                            }
                            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.isEmpty {
                                returnToCategories()
                            } else if trimmed.count >= 2 {
                                // Start autocomplete after 2 characters with debounce; never flash empty search error before a search runs.
                                searchTask = Task {
                                    try? await Task.sleep(for: .milliseconds(350))
                                    if !Task.isCancelled && !trimmed.isEmpty {
                                        await loadSuggestions(query: trimmed)
                                    }
                                }
                            } else {
                                showingSuggestions = false
                                suggestions = []
                            }
                        }
                    
                    if !searchText.isEmpty || showingSearch {
                        Button("Clear") {
                            returnToCategories()
                        }
                        .appFont(AppTextRole.caption.weight(.medium))
                        .foregroundStyle(theme.accentText)
                        .frame(minHeight: ControlHeight.minHitTarget)
                        .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, Space.lg)
                .padding(.vertical, Space.xs)
                .background(theme.surface(.elevated), in: Radius.md.shape)
            }
            .padding(.horizontal, Space.lg)
            .padding(.top, Space.sm)

            klipyAttributionRow
                .padding(.horizontal, Space.lg)
                .padding(.top, Space.sm)

            CatbirdHairline()
                .padding(.top, Space.md)
        }
    }

    private func returnToCategories() {
        searchTask?.cancel()
        searchTask = nil
        suppressAutocompleteForText = nil
        searchText = ""
        showingSearch = false
        showingSuggestions = false
        hasSearched = false
        isLoading = false
        isLoadingMore = false
        searchFailed = false
        selectedCategory = nil
        gifs = []
        suggestions = []
        nextCursor = nil
        currentQuery = nil
    }

    // MARK: - Klipy Attribution
    // Required by Klipy partner terms — accompanies the search bar.

    private var klipyAttributionRow: some View {
        HStack(spacing: 4) {
            Spacer()
            Text("GIFs by", comment: "Attribution prefix before KLIPY brand link")
                .appFont(AppTextRole.caption2)
                .foregroundColor(.secondary)
            Link(destination: URL(string: "https://klipy.com")!) {
                Text(verbatim: "KLIPY")
                    .appFont(AppTextRole.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
            }
            .accessibilityLabel("GIFs powered by Klipy. Opens klipy.com")
        }
    }

    // MARK: - Categories Section
    
    @ViewBuilder
    private var categoriesSection: some View {
        if categories.isEmpty && categoriesFailed {
            loadErrorView {
                await loadCategories()
            }
        } else if categories.isEmpty && isLoadingCategories {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            categoriesGrid
        }
    }

    private var categoriesGrid: some View {
        ScrollView {
            LazyVGrid(
                columns: gridColumns,
                spacing: 16
            ) {
                ForEach(categories, id: \.id) { (category: TenorCategory) in
                    CategoryCardView(category: category) {
                        selectedCategory = category
                        suppressAutocompleteForText = category.searchterm
                        searchText = category.searchterm
                        showingSuggestions = false
                        showingSearch = true
                        Task {
                            await searchGifs(query: category.searchterm)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
    
  private func loadErrorView(retry: @escaping @MainActor () async -> Void) -> some View {
    ErrorStateView(
      message: String(
        localized: "Check your connection and try again.", comment: "Error state message when GIFs fail to load."),
      title: String(localized: "Couldn’t Load GIFs", comment: "Error state title when GIFs fail to load."),
      systemImage: "wifi.exclamationmark",
      style: .overlay,
      retryAction: { Task { await retry() } }
    )
    }

    // MARK: - Suggestions Section
    
    private var suggestionsSection: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(suggestions, id: \.self) { (suggestion: String) in
                    Button(action: {
                        suppressAutocompleteForText = suggestion
                        searchText = suggestion
                        showingSuggestions = false
                        Task {
                            await searchGifs(query: suggestion)
                        }
                    }) {
                        HStack {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.secondary)
                                .font(.system(size: 14))
                            
                            Text(suggestion)
                                .appFont(AppTextRole.body)
                                .foregroundColor(.primary)
                            
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(Color.clear)
                    }
                    .buttonStyle(PlainButtonStyle())
                    
                    if suggestion != suggestions.last {
                        Divider()
                            .padding(.leading, 40)
                    }
                }
            }
        }
        .background(Color(platformColor: .platformSystemBackground))
    }
    
    // MARK: - Search Results Section
    
    private var searchResultsSection: some View {
        Group {
            if isLoading {
                VStack {
                    ProgressView()
                    Text("Searching GIFs…")
                        .appFont(AppTextRole.caption)
                        .foregroundColor(.secondary)
                        .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searchFailed {
                loadErrorView {
                    if let query = currentQuery {
                        await searchGifs(query: query)
                    }
                }
            } else if hasSearched && !isLoading && gifs.isEmpty {
                VStack(spacing: Space.sm) {
                    Image(systemName: "magnifyingglass")
                        .catbirdSymbol(.hero)
                        .foregroundStyle(theme.text(.secondary))
                    Text("No GIFs Found")
                        .appFont(AppTextRole.headline)
                    Text("Try a different search.")
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(theme.text(.secondary))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                gifGridSection
            }
        }
    }
    
    @ViewBuilder
    private var gifGridSection: some View {
        #if os(iOS)
        GifWaterfallCollectionView(
            gifs: gifs,
            isLoadingMore: isLoadingMore,
            onGifSelected: { gif in
                onGifSelected(gif)
                dismiss()
            },
            onLoadMore: {
                if nextCursor != nil && !isLoadingMore {
                    Task {
                        await loadMoreGifs()
                    }
                }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(gifs) { gif in
                    GifVideoView(gif: gif, onTap: {
                        onGifSelected(gif)
                        dismiss()
                    })
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
    }
    
    // MARK: - API Calls
    
    /// Builds a GIF proxy URL with properly escaped query values (so "&", "+" and "=" survive).
    private func klipyURL(_ path: String, query: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(string: "https://catbird.blue/klipy/v2/\(path)") else {
            return nil
        }
        if !query.isEmpty {
            components.queryItems = query
            let encodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
            components.percentEncodedQuery = encodedQuery
        }
        return components.url
    }

    private func loadCategories() async {
        await MainActor.run {
            isLoadingCategories = true
            categoriesFailed = false
        }
        do {
            guard let url = klipyURL("categories") else { throw URLError(.badURL) }
            let (data, _) = try await URLSession.shared.data(from: url)
            let response = try JSONDecoder().decode(TenorCategoriesResponse.self, from: data)
            
            await MainActor.run {
                self.categories = response.tags
                self.isLoadingCategories = false
            }
        } catch {
            logger.debug("Failed to load categories: \(error)")
            await MainActor.run {
                self.isLoadingCategories = false
                self.categoriesFailed = true
            }
        }
    }
    
    private func loadSuggestions(query: String) async {
        guard !query.isEmpty else { return }
        
        do {
            guard let url = klipyURL("autocomplete", query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: "8")
            ]) else { throw URLError(.badURL) }
            let (data, response) = try await URLSession.shared.data(from: url)
            
            // Check for HTTP errors
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
                logger.debug("Autocomplete API returned status code: \(httpResponse.statusCode)")
                await MainActor.run {
                    self.suggestions = []
                    self.showingSuggestions = false
                }
                return
            }
            
            struct AutocompleteResponse: Codable {
                let results: [String]
            }
            
            let autocompleteResponse = try JSONDecoder().decode(AutocompleteResponse.self, from: data)
            
            await MainActor.run {
                // Only show suggestions if we have results and search text hasn't changed
                if !autocompleteResponse.results.isEmpty && query == self.searchText {
                    self.suggestions = autocompleteResponse.results
                    self.showingSuggestions = true
                } else {
                    self.suggestions = []
                    self.showingSuggestions = false
                }
            }
        } catch {
            await MainActor.run {
                self.suggestions = []
                self.showingSuggestions = false
            }
            logger.debug("Failed to load suggestions for '\(query)': \(error)")
        }
    }
    
    private func searchGifs(query: String) async {
        guard !query.isEmpty else { return }
        
        await MainActor.run {
            searchTask?.cancel()
            isLoading = true
            hasSearched = false
            searchFailed = false
            showingSuggestions = false
            showingSearch = true
            isLoadingMore = false
            nextCursor = nil // Reset cursor for new search
            currentQuery = query
        }
        
        do {
            guard let url = klipyURL("search", query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: "20")
            ]) else { throw URLError(.badURL) }
            let (data, _) = try await URLSession.shared.data(from: url)
            let response = try JSONDecoder().decode(TenorSearchResponse.self, from: data)
            
            await MainActor.run {
                guard self.currentQuery == query else { return }
                self.gifs = response.results
                self.nextCursor = response.next
                self.isLoading = false
                self.hasSearched = true
                self.showingSearch = true
            }
        } catch {
            await MainActor.run {
                guard self.currentQuery == query else { return }
                self.isLoading = false
                self.hasSearched = true
                self.searchFailed = true
                self.showingSearch = true
            }
            logger.debug("Failed to search GIFs: \(error)")
        }
    }
    
    private func loadMoreGifs() async {
        guard let cursor = nextCursor, !isLoadingMore, let query = currentQuery else { 
            return 
        }
        
        await MainActor.run {
            isLoadingMore = true
        }
        
        do {
            guard let url = klipyURL("search", query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: "20"),
                URLQueryItem(name: "pos", value: cursor)
            ]) else { throw URLError(.badURL) }
            let (data, _) = try await URLSession.shared.data(from: url)
            let response = try JSONDecoder().decode(TenorSearchResponse.self, from: data)
            
            await MainActor.run {
                // Deduplicate GIFs to avoid showing the same GIF twice
                let existingIDs = Set(self.gifs.map { $0.id })
                let newGifs = response.results.filter { !existingIDs.contains($0.id) }
                
                self.gifs.append(contentsOf: newGifs)
                self.nextCursor = response.next
                self.isLoadingMore = false
            }
        } catch {
            await MainActor.run {
                self.isLoadingMore = false
            }
            logger.debug("Failed to load more GIFs: \(error)")
        }
    }
}

// MARK: - Platform Chrome

private struct GifPickerInlineTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

// MARK: - Category Card View

struct CategoryCardView: View {
    let category: TenorCategory
    let onTap: () -> Void
    @State private var featuredGif: TenorGif?
    @State private var isLoadingFeaturedGif = false
    
    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 8) {
                Group {
                    if let featuredGif = featuredGif {
                        // Show animated GIF for the category
                        AnimatedCategoryGifView(gif: featuredGif)
                    } else if isLoadingFeaturedGif {
                        loadingView
                    } else {
                        // Fallback to static image
                        staticImageView
                    }
                }
                .frame(height: 100) // Slightly taller for better proportions
        .catbirdClip(.md)
                .clipped()
                
                Text(category.name)
                    .appFont(AppTextRole.caption)
                    .fontWeight(.medium)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .foregroundColor(.primary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PlainButtonStyle())
        .task {
            await loadFeaturedGif()
        }
    }
    
    @ViewBuilder
    private var staticImageView: some View {
        LazyImage(url: URL(string: category.image)) { state in
            if let image = state.image {
                image
                    .resizable()
                    .scaledToFill()
                    .frame(height: 100)
                    .clipped()
            } else if state.isLoading {
                loadingView
            } else {
                placeholderView
            }
        }
        .pipeline(ImageLoadingManager.shared.pipeline)
        .priority(.normal)
    }
    
    @ViewBuilder
    private var loadingView: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color(platformColor: .platformSystemGray6))
            .frame(height: 100)
            .overlay(
                ProgressView()
                    .controlSize(.regular)
            )
    }
    
    @ViewBuilder
    private var placeholderView: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color(platformColor: .platformSystemGray5))
            .frame(height: 100)
            .overlay(
                VStack(spacing: 4) {
                    Image(systemName: "photo")
                        .appFont(size: 24)
                        .foregroundColor(.secondary)
                    Text("GIF", comment: "Placeholder label for a GIF category tile")
                        .appFont(AppTextRole.caption2)
                        .foregroundColor(.secondary)
                }
            )
    }
    
    // Load a featured GIF for this category to show as animated preview
    private func loadFeaturedGif() async {
        isLoadingFeaturedGif = true
        
        do {
            let encodedQuery = category.searchterm.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            let url = URL(string: "https://catbird.blue/klipy/v2/search?q=\(encodedQuery)&limit=1")!
            let (data, _) = try await URLSession.shared.data(from: url)
            let response = try JSONDecoder().decode(TenorSearchResponse.self, from: data)
            
            await MainActor.run {
                if let firstGif = response.results.first {
                    self.featuredGif = firstGif
                }
                self.isLoadingFeaturedGif = false
            }
        } catch {
            await MainActor.run {
                self.isLoadingFeaturedGif = false
            }
            // Silently fail and use static image
        }
    }
}

// MARK: - Animated Category GIF View

struct AnimatedCategoryGifView: View {
    let gif: TenorGif
    @State private var player: AVPlayer?
    @State private var hasError = false
    @State private var failureObserver: (any NSObjectProtocol)?
    
    var body: some View {
        Group {
            if hasError {
                // Fallback to SimpleGifView if video fails
                SimpleGifView(gif: gif, onTap: {})
                    .allowsHitTesting(false) // Disable tap for category preview
            } else if let player = player {
                // Use video player for smooth animation like other GIF views
                PlayerLayerView(
                    player: player,
                    gravity: .resizeAspectFill,
                    shouldLoop: true
                )
                .aspectRatio(2.0, contentMode: .fill) // Good category aspect ratio
                .clipped()
            } else {
                // Loading state
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(platformColor: .platformSystemGray6))
                    .overlay(
                        ProgressView()
                            .controlSize(.regular)
                    )
            }
        }
        .onAppear {
            setupVideoPlayer()
        }
        .onDisappear {
            cleanupPlayer()
        }
    }
    
    private func setupVideoPlayer() {
        // onAppear can fire again without onDisappear; a second player would orphan the
        // first one's failure observer.
        guard player == nil else {
            player?.play()
            return
        }
        guard let videoURL = bestVideoURL else {
            hasError = true
            return
        }
        
        let playerItem = AVPlayerItem(url: videoURL)
        let avPlayer = AVPlayer(playerItem: playerItem)
        
        // Configure for GIF-like behavior (PlayerLayerView manages playback looping)
        avPlayer.isMuted = true // GIFs are silent
        avPlayer.actionAtItemEnd = .none
        
        // Monitor for player errors. The token is removed in cleanupPlayer, so the
        // observer can't outlive this tile.
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { _ in
            self.hasError = true
        }
        
        self.player = avPlayer
        
        // Start playing immediately
        avPlayer.play()
    }
    
    private func cleanupPlayer() {
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
            self.failureObserver = nil
        }
        player?.pause()
        player = nil
    }
    
    /// Get the best video URL for category animation (prefer smaller sizes for performance)
    private var bestVideoURL: URL? {
        // For categories, prefer smaller video formats for better performance
        if let nanoMP4 = gif.media_formats.nanomp4 {
            return URL(string: nanoMP4.url)
        } else if let tinyMP4 = gif.media_formats.tinymp4 {
            return URL(string: tinyMP4.url)
        } else if let loopedMP4 = gif.media_formats.loopedmp4 {
            return URL(string: loopedMP4.url)
        } else if let mp4 = gif.media_formats.mp4 {
            return URL(string: mp4.url)
        }
        return nil
    }
}

// MARK: - GIF Grid Item View

struct GifGridItemView: View {
    let gif: TenorGif
    let onTap: () -> Void
    
    var body: some View {
        GifVideoView(gif: gif, onTap: onTap)
    }
}

#Preview("GIF Picker") {
  NavigationStack {
    GifPickerView(onGifSelected: { _ in })
  }
}
