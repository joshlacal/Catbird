import SwiftUI
import SwiftData

// MARK: - Universal Search

/// Universal search across all repository data types
/// This searches parsing results across posts, connections, and media
struct RepositoryUniversalSearchView: View {
  let repository: RepositoryRecord
  @Binding var searchQuery: String
  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @State private var viewModel: UniversalSearchViewModel
  @State private var selectedSearchResult: SearchResult?
  @State private var showingAdvancedSearch = false

  init(repository: RepositoryRecord, searchQuery: Binding<String> = .constant("")) {
    self.repository = repository
    self._searchQuery = searchQuery
    self._viewModel = State(
      wrappedValue: UniversalSearchViewModel(
        repositoryID: repository.id,
        accountDID: repository.userDID
      )
    )
  }

  private var filteredResultCount: Int {
    viewModel.groupedResults.reduce(0) { $0 + $1.results.count }
  }

  var body: some View {
    VStack(spacing: 0) {
      filterToolbar
      CatbirdHairline(extent: .fullWidth)

      if viewModel.searchQuery.isEmpty {
        searchSuggestionsView
      } else if viewModel.isSearching {
        searchLoadingView
      } else if viewModel.groupedResults.isEmpty {
        emptySearchView
      } else {
        searchResultsView
      }
    }
    .background(theme.surface(.canvas))
    .onAppear {
      viewModel.setModelContext(modelContext)
      syncSearchQuery(searchQuery, immediate: searchQuery.count >= 2)
    }
    .onChange(of: searchQuery) { _, newValue in
      syncSearchQuery(newValue, immediate: false)
    }
    .sheet(isPresented: $showingAdvancedSearch) {
      AdvancedSearchView(viewModel: viewModel)
    }
    .sheet(item: $selectedSearchResult) { result in
      SearchResultDetailView(result: result, repository: repository)
    }
  }

  private func syncSearchQuery(_ query: String, immediate: Bool) {
    guard viewModel.searchQuery != query || (immediate && !query.isEmpty && viewModel.searchResults.isEmpty) else {
      return
    }
    viewModel.searchQuery = query
    if query.isEmpty {
      viewModel.searchResults = []
    } else if immediate {
      viewModel.performSearch()
    } else {
      viewModel.performSearchWithDelay()
    }
  }

  // MARK: - Inline Filter Bar

  private var filterToolbar: some View {
    HStack(spacing: Space.sm) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(SearchResultType.allCases, id: \.self) { type in
            CatbirdChip(
              title: Text(verbatim: type.displayName),
              systemImage: type.systemImage,
              isSelected: viewModel.resultTypeFilter == type
            ) {
              viewModel.resultTypeFilter = type
            }
          }
        }
        .padding(.vertical, Space.sm)
      }

      Menu {
        Button("Advanced Search", systemImage: "magnifyingglass.circle") {
          showingAdvancedSearch = true
        }

        Button("Clear History", systemImage: "trash") {
          viewModel.clearSearchHistory()
        }
        .disabled(viewModel.searchHistory.isEmpty)

        Picker("Sort Order", selection: $viewModel.sortOrder) {
          ForEach(SearchSortOrder.allCases, id: \.self) { order in
            Label(order.displayName, systemImage: order.systemImage).tag(order)
          }
        }
      } label: {
        Image(systemName: "slider.horizontal.3")
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .accessibilityLabel("Search Options")
    }
    .padding(.leading, Space.screenMargin)
    .padding(.trailing, Space.xs)
  }

  // MARK: - Search Suggestions View

  private var searchSuggestionsView: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xxl) {
        // Search tips
        VStack(alignment: .leading, spacing: 0) {
          RepositoryFolioSectionHeader(title: "Search Tips")

          SearchTipRow(icon: "text.quote", tip: "Search post content", example: "hello world")
          SearchTipRow(icon: "person.2", tip: "Find connections", example: "did:plc:")
          SearchTipRow(icon: "photo", tip: "Media alt text", example: "sunset")
          SearchTipRow(icon: "calendar", tip: "Date ranges", example: "2024-01-01")
          SearchTipRow(icon: "number", tip: "Record keys", example: "3k", showsHairline: false)
        }

        // Recent searches
        if !viewModel.searchHistory.isEmpty {
          VStack(alignment: .leading, spacing: 0) {
            RepositoryFolioSectionHeader(
              title: "Recent Searches",
              trailingActionTitle: "Clear"
            ) {
              viewModel.clearSearchHistory()
            }

            ForEach(Array(viewModel.searchHistory.enumerated()), id: \.element) { index, query in
              VStack(spacing: 0) {
                Button {
                  searchQuery = query
                  viewModel.searchQuery = query
                  viewModel.performSearch()
                } label: {
                  HStack(spacing: Space.md) {
                    Image(systemName: "clock")
                      .appFont(AppTextRole.footnote)
                      .foregroundStyle(theme.text(.tertiary))

                    Text(verbatim: query)
                      .appFont(AppTextRole.body)
                      .foregroundStyle(theme.text(.primary))
                      .lineLimit(1)

                    Spacer()

                    Image(systemName: "arrow.up.left")
                      .appFont(AppTextRole.caption)
                      .foregroundStyle(theme.text(.tertiary))
                  }
                  .frame(minHeight: ControlHeight.minHitTarget)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if index < viewModel.searchHistory.count - 1 {
                  CatbirdHairline(extent: .fullWidth)
                }
              }
            }
          }
        }

        // Archive index summary
        VStack(alignment: .leading, spacing: 0) {
          RepositoryFolioSectionHeader(title: "Archive Index")

          RepositoryFolioRow(
            label: "Posts",
            value: repository.postCount.formatted(.number)
          )
          RepositoryFolioRow(
            label: "Connections",
            value: repository.connectionCount.formatted(.number)
          )
          RepositoryFolioRow(
            label: "Media References",
            value: repository.mediaCount.formatted(.number)
          )
          RepositoryFolioRow(
            label: "Profiles",
            value: repository.profileCount.formatted(.number),
            showsHairline: false
          )
        }
      }
      .padding(Space.screenMargin)
      .catbirdMeasure(.prose)
    }
  }

  // MARK: - Search Loading View

  private var searchLoadingView: some View {
    VStack(spacing: Space.lg) {
      ProgressView()
        .progressViewStyle(CircularProgressViewStyle())

      Text("Searching…")
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.secondary))

      Text(
        "Scanning \(repository.totalRecordCount) records",
        comment: "Progress subtitle while searching repository records. Placeholder is the total record count."
      )
      .appFont(AppTextRole.caption.monospacedDigits())
      .foregroundStyle(theme.text(.tertiary))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(Space.screenMargin)
  }

  // MARK: - Empty Search View

  private var emptySearchView: some View {
    VStack(spacing: Space.lg) {
      Image(systemName: "magnifyingglass")
        .appFont(AppTextRole.title1)
        .foregroundStyle(theme.text(.tertiary))

      Text("No Results")
        .appFont(AppTextRole.title2.weight(.semibold))
        .foregroundStyle(theme.text(.primary))

      Text(
        "No results found for \"\(viewModel.searchQuery)\". Try adjusting your search terms or filters."
      )
      .appFont(AppTextRole.subheadline)
      .multilineTextAlignment(.center)
      .foregroundStyle(theme.text(.secondary))

      Button("Advanced Search") {
        showingAdvancedSearch = true
      }
      .buttonStyle(.catbird(.tonal))
    }
    .padding(Space.screenMargin)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .catbirdMeasure(.prose)
  }

  // MARK: - Search Results View

  private var searchResultsView: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Space.xl) {
        SearchSummaryView(viewModel: viewModel, totalCount: filteredResultCount)

        ForEach(viewModel.groupedResults, id: \.type) { group in
          VStack(alignment: .leading, spacing: 0) {
            SearchResultTypeHeader(type: group.type, count: group.results.count)

            ForEach(Array(group.results.enumerated()), id: \.element.id) { index, result in
              RepoSearchResultRow(
                result: result,
                showsHairline: index < group.results.count - 1
              ) {
                selectedSearchResult = result
              }
            }
          }
        }
      }
      .padding(Space.screenMargin)
      .catbirdMeasure(.feed)
    }
  }
}

// MARK: - Universal Search ViewModel

@MainActor
@Observable
final class UniversalSearchViewModel {
    private let repositoryID: UUID
  private let accountDID: String
  private let defaults: UserDefaults
    private var modelContext: ModelContext?
    private var searchTask: Task<Void, Never>?
    
    var searchQuery = ""
    var isSearching = false
    var searchResults: [SearchResult] = []
    var searchHistory: [String] = []
    var resultTypeFilter: SearchResultType = .all
    var sortOrder: SearchSortOrder = .relevance
    
    // Advanced search options
    var dateRangeStart: Date?
    var dateRangeEnd: Date?
    var confidenceThreshold: Double = 0.0
    var includeParseErrors = false
    
  init(
    repositoryID: UUID,
    accountDID: String,
    defaults: UserDefaults = .standard
  ) {
        self.repositoryID = repositoryID
    self.accountDID = accountDID
    self.defaults = defaults
        loadSearchHistory()
    }
    
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
    }
    
    var groupedResults: [SearchResultGroup] {
        let filtered = filteredResults
        let grouped = Dictionary(grouping: filtered) { $0.type }
        
        return SearchResultType.allCases.compactMap { type in
            guard let results = grouped[type], !results.isEmpty else { return nil }
            return SearchResultGroup(type: type, results: results)
        }
    }
    
    private var filteredResults: [SearchResult] {
        var filtered = searchResults
        
        // Apply result type filter
        if resultTypeFilter != .all {
            filtered = filtered.filter { $0.type == resultTypeFilter }
        }
        
        // Apply date range filter
        if let startDate = dateRangeStart {
            filtered = filtered.filter { $0.date >= startDate }
        }
        
        if let endDate = dateRangeEnd {
            filtered = filtered.filter { $0.date <= endDate }
        }
        
        // Apply confidence filter
        if confidenceThreshold > 0 {
            filtered = filtered.filter { $0.confidence >= confidenceThreshold }
        }
        
        // Apply parse error filter
        if !includeParseErrors {
            filtered = filtered.filter { $0.parseSuccessful }
        }
        
        // Apply sort order
        switch sortOrder {
        case .relevance:
            // Keep original relevance order
            break
        case .dateAscending:
            filtered.sort { $0.date < $1.date }
        case .dateDescending:
            filtered.sort { $0.date > $1.date }
        case .confidence:
            filtered.sort { $0.confidence > $1.confidence }
        case .type:
            filtered.sort { $0.type.rawValue < $1.type.rawValue }
        }
        
        return filtered
    }
    
    func performSearch() {
        guard !searchQuery.isEmpty, let modelContext = modelContext else {
            searchResults = []
            return
        }
        
        addToSearchHistory(searchQuery)
        
        searchTask?.cancel()
        
        searchTask = Task { @MainActor in
            isSearching = true
            searchResults = []
            
            do {
                let results = try await performUniversalSearch(query: searchQuery, context: modelContext)
                if !Task.isCancelled {
                    searchResults = results
                }
            } catch {
                print("Search error: \(error)")
                searchResults = []
            }
            
            isSearching = false
        }
    }
    
    func performSearchWithDelay() {
        searchTask?.cancel()
        
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 second delay
            
            if !Task.isCancelled {
                performSearch()
            }
        }
    }
    
  func performUniversalSearch(query: String, context: ModelContext) async throws -> [SearchResult] {
    var allResults: [SearchResult] = []
    allResults.append(contentsOf: try searchPosts(query: query, context: context))
    allResults.append(contentsOf: try searchConnections(query: query, context: context))
    allResults.append(contentsOf: try searchMedia(query: query, context: context))
    allResults.append(contentsOf: try searchProfiles(query: query, context: context))

    return allResults.sorted { lhs, rhs in
      let lhsScore = calculateAdvancedRelevanceScore(for: lhs, query: query)
      let rhsScore = calculateAdvancedRelevanceScore(for: rhs, query: query)
      return lhsScore > rhsScore
    }
  }

  private func calculateAdvancedRelevanceScore(for result: SearchResult, query: String) -> Double {
    let queryLower = query.lowercased()
    let queryWords = queryLower.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
    var score: Double = 0

    let allText = "\(result.title) \(result.content) \(result.subtitle)".lowercased()
    let textWords = allText.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }

    for queryWord in queryWords {
      let termFrequency = Double(textWords.filter { $0.contains(queryWord) }.count)
      if termFrequency > 0 {
        let tfScore = 1.0 + log(termFrequency)

        if result.title.lowercased().contains(queryWord) {
          score += tfScore * 15.0
          if result.title.lowercased() == queryWord {
            score += 25.0
          }
          if result.title.lowercased().hasPrefix(queryWord) {
            score += 10.0
          }
        }

        if result.content.lowercased().contains(queryWord) {
          score += tfScore * 8.0
        }

        if result.subtitle.lowercased().contains(queryWord) {
          score += tfScore * 5.0
        }
      }
    }

    for queryWord in queryWords where queryWord.count >= 3 {
      let fuzzyMatches = textWords.filter { textWord in
        levenshteinDistance(queryWord, textWord) <= max(1, queryWord.count / 4)
      }

      for match in fuzzyMatches {
        let distance = levenshteinDistance(queryWord, match)
        score += max(0, 3.0 - Double(distance))
      }
    }

    let queryPhrase = queryWords.joined(separator: " ")
    if allText.localizedStandardContains(queryPhrase) {
      score += 20.0
    }

    if queryWords.count > 1 {
      score += calculateWordProximity(queryWords: queryWords, in: textWords) * 5.0
    }

    score += result.confidence * 8.0
    score += min(5.0, Double(result.content.count) / 100.0)

    switch result.type {
    case .post:
      score += 2.0
    case .profile:
      score += 4.0
    case .connection:
      score += 1.0
    case .media:
      score += 3.0
    case .all:
      break
    }

    let daysSinceDate = Date().timeIntervalSince(result.date) / (24 * 60 * 60)
    if daysSinceDate < 1 {
      score += 12.0
    } else if daysSinceDate < 7 {
      score += 8.0
    } else if daysSinceDate < 30 {
      score += 4.0
    } else if daysSinceDate < 90 {
      score += 2.0
    }

    if queryWords.count > 3 {
      score *= 1.2
    }

    let wordCount = Double(textWords.count)
    if wordCount > 100 {
      let normalizationFactor = log(wordCount) / log(100.0)
      score /= normalizationFactor
    }

    return max(0, score)
  }

  private func levenshteinDistance(_ source: String, _ target: String) -> Int {
    let sourceChars = Array(source)
    let targetChars = Array(target)
    let sourceLength = sourceChars.count
    let targetLength = targetChars.count

    if sourceLength == 0 { return targetLength }
    if targetLength == 0 { return sourceLength }

    var matrix = Array(repeating: Array(repeating: 0, count: targetLength + 1), count: sourceLength + 1)

    for row in 0...sourceLength {
      matrix[row][0] = row
    }

    for col in 0...targetLength {
      matrix[0][col] = col
    }

    for row in 1...sourceLength {
      for col in 1...targetLength {
        let cost = sourceChars[row - 1] == targetChars[col - 1] ? 0 : 1
        matrix[row][col] = min(
          matrix[row - 1][col] + 1,
          matrix[row][col - 1] + 1,
          matrix[row - 1][col - 1] + cost
        )
      }
    }

    return matrix[sourceLength][targetLength]
  }

  private func calculateWordProximity(queryWords: [String], in textWords: [String]) -> Double {
    var proximityScore: Double = 0

    for index in 0..<(queryWords.count - 1) {
      let word1 = queryWords[index]
      let word2 = queryWords[index + 1]

      let positions1 = textWords.enumerated().compactMap { $1.contains(word1) ? $0 : nil }
      let positions2 = textWords.enumerated().compactMap { $1.contains(word2) ? $0 : nil }

      var minDistance = Int.max
      for pos1 in positions1 {
        for pos2 in positions2 {
          minDistance = min(minDistance, abs(pos2 - pos1))
        }
      }

      if minDistance != Int.max {
        proximityScore += max(0, 5.0 - Double(minDistance))
      }
    }

    return proximityScore
  }
    
    private func addToSearchHistory(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !searchHistory.contains(trimmed) else { return }
        
        searchHistory.insert(trimmed, at: 0)
        
        // Keep only the last 10 searches
        if searchHistory.count > 10 {
            searchHistory = Array(searchHistory.prefix(10))
        }
        
        saveSearchHistory()
    }
    
    func clearSearchHistory() {
        searchHistory = []
    RepositorySearchHistoryStore.clear(for: accountDID, in: defaults)
    }
    
    private func loadSearchHistory() {
    searchHistory = RepositorySearchHistoryStore.load(for: accountDID, in: defaults)
    }
    
    private func saveSearchHistory() {
    RepositorySearchHistoryStore.save(searchHistory, for: accountDID, in: defaults)
    }
}

extension UniversalSearchViewModel {
  private func searchPosts(query: String, context: ModelContext) throws -> [SearchResult] {
    let allPosts = try context.fetch(FetchDescriptor<ParsedPost>())
    let posts = allPosts.filter { post in
      post.repositoryRecordID == repositoryID
        && (post.text.localizedStandardContains(query)
          || post.recordKey.localizedStandardContains(query))
    }

    return posts.map { post in
      SearchResult(
        id: post.id,
        type: .post,
        title: String(post.text.prefix(100)),
        subtitle: post.postType,
        content: post.text,
        date: post.createdAt,
        confidence: post.parseConfidence,
        parseSuccessful: post.parseSuccessful,
        recordKey: post.recordKey,
        originalObject: .post(post)
      )
    }
  }

  private func searchConnections(query: String, context: ModelContext) throws -> [SearchResult] {
    let allConnections = try context.fetch(FetchDescriptor<ParsedConnection>())
    let connections = allConnections.filter { connection in
      connection.repositoryRecordID == repositoryID
        && (connection.targetUserDID.localizedStandardContains(query)
          || connection.recordKey.localizedStandardContains(query))
    }

    return connections.map { connection in
      SearchResult(
        id: connection.id,
        type: .connection,
        title: connection.targetUserDID,
        subtitle: connection.connectionType.capitalized,
        content: String(
          localized: "Connection to \(connection.targetUserDID)",
          comment: "Search result content describing a social connection to a target DID."
        ),
        date: connection.createdAt,
        confidence: connection.parseConfidence,
        parseSuccessful: connection.parseSuccessful,
        recordKey: connection.recordKey,
        originalObject: .connection(connection)
      )
    }
  }

  private func searchMedia(query: String, context: ModelContext) throws -> [SearchResult] {
    let allMediaItems = try context.fetch(FetchDescriptor<ParsedMedia>())
    let mediaItems = allMediaItems.filter { media in
      media.repositoryRecordID == repositoryID
        && (media.altText?.localizedStandardContains(query) == true
          || media.mediaType.localizedStandardContains(query)
          || media.mimeType?.localizedStandardContains(query) == true
          || media.blobCID.localizedStandardContains(query)
          || media.recordKey.localizedStandardContains(query))
    }

    return mediaItems.map { media in
      SearchResult(
        id: media.id,
        type: .media,
        title: media.altText ?? media.mediaType,
        subtitle: media.mimeType
          ?? String(localized: "Unknown type", comment: "Fallback media MIME type in repository search results."),
        content: media.altText
          ?? String(
            localized: "Media attachment",
            comment: "Fallback content description for a media search result without alt text."
          ),
        date: media.discoveredAt,
        confidence: media.parseConfidence,
        parseSuccessful: media.parseSuccessful,
        recordKey: media.recordKey,
        originalObject: .media(media)
      )
    }
  }

  private func searchProfiles(query: String, context: ModelContext) throws -> [SearchResult] {
    let allProfiles = try context.fetch(FetchDescriptor<ParsedProfile>())
    let profiles = allProfiles.filter { profile in
      profile.repositoryRecordID == repositoryID
        && (profile.displayName?.localizedStandardContains(query) == true
          || profile.profileDescription?.localizedStandardContains(query) == true
          || profile.recordKey.localizedStandardContains(query))
    }

    return profiles.map { profile in
      SearchResult(
        id: profile.id,
        type: .profile,
        title: profile.displayName
          ?? String(
            localized: "Profile",
            comment: "Fallback title for a profile search result without a display name."
          ),
        subtitle: String(
          localized: "Profile information",
          comment: "Subtitle for a profile record in repository search results."
        ),
        content: profile.profileDescription
          ?? String(
            localized: "User profile",
            comment: "Fallback content description for a profile search result without a bio."
          ),
        date: profile.updatedAt,
        confidence: profile.parseConfidence,
        parseSuccessful: profile.parseSuccessful,
        recordKey: profile.recordKey,
        originalObject: .profile(profile)
      )
    }
  }
}

// MARK: - Supporting Views

private struct SearchTipRow: View {
  let icon: String
  let tip: LocalizedStringResource
  let example: String
  var showsHairline: Bool = true
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Space.md) {
        Image(systemName: icon)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.accentChrome)
          .frame(width: Space.xl)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(tip)
            .appFont(AppTextRole.body.weight(.medium))
            .foregroundStyle(theme.text(.primary))

          Text(
            "e.g. \"\(example)\"",
            comment: "Example search query shown beneath a search tip. Placeholder is a literal query example."
          )
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.secondary))
        }

        Spacer()
      }
      .padding(.vertical, Space.md)

      if showsHairline {
        CatbirdHairline(extent: .fullWidth)
      }
    }
  }
}

private struct SearchSummaryView: View {
  var viewModel: UniversalSearchViewModel
  let totalCount: Int
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(
        "Found \(totalCount) results",
        comment: "Summary header showing total number of repository search results."
      )
      .appFont(AppTextRole.headline.weight(.semibold).monospacedDigits())
      .foregroundStyle(theme.text(.primary))

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(SearchResultType.allCases.filter { $0 != .all }, id: \.self) { type in
            let count = viewModel.searchResults.filter { $0.type == type }.count
            if count > 0 {
              CatbirdBadge(
                Text(count, format: .number),
                systemImage: type.systemImage,
                tone: type.badgeTone
              )
            }
          }
        }
      }
    }
  }
}

private struct SearchResultTypeHeader: View {
  let type: SearchResultType
  let count: Int
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Space.sm) {
        Image(systemName: type.systemImage)
          .appFont(AppTextRole.caption)
          .foregroundStyle(type.tone.color(in: theme))

        Text(
          "\(type.displayName) (\(count.formatted(.number)))",
          comment: "Section header for a category of repository search results. First placeholder is the category name, second is the formatted count."
        )
        .appFont(AppTextRole.caption.weight(.medium).monospacedDigits())
        .textCase(.uppercase)
        .tracking(0.6)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityAddTraits(.isHeader)

        Spacer()
      }
      .padding(.bottom, Space.sm)

      CatbirdHairline(extent: .fullWidth)
    }
  }
}

private struct RepoSearchResultRow: View {
  let result: SearchResult
  var showsHairline: Bool = true
  let onTap: () -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      Button(action: onTap) {
        VStack(alignment: .leading, spacing: Space.sm) {
          HStack(alignment: .top, spacing: Space.md) {
            Image(systemName: result.type.systemImage)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(result.type.tone.color(in: theme))
              .frame(width: Space.xl)

            VStack(alignment: .leading, spacing: Space.hairline) {
              Text(verbatim: result.title)
                .appFont(AppTextRole.body.weight(.medium))
                .foregroundStyle(theme.text(.primary))
                .lineLimit(2)

              Text(verbatim: result.subtitle)
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
            }

            Spacer(minLength: Space.sm)

            VStack(alignment: .trailing, spacing: Space.hairline) {
              RepositoryConfidenceBadge(confidence: result.confidence)

              if !result.parseSuccessful {
                Image(systemName: "exclamationmark.triangle.fill")
                  .foregroundStyle(theme.semantic(.warning))
                  .appFont(AppTextRole.caption)
              }
            }
          }

          Text(verbatim: result.content)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(3)

          HStack(spacing: Space.sm) {
            Text(verbatim: RepositoryIdentifierFormat.truncatedRecordURI(recordKey: result.recordKey))
              .appFont(AppTextRole.caption2.monospaced())
              .foregroundStyle(theme.text(.tertiary))

            Spacer()

            Text(result.date, style: .relative)
              .appFont(AppTextRole.caption2.monospacedDigits())
              .foregroundStyle(theme.text(.tertiary))
          }
        }
        .padding(.vertical, Space.md)
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if showsHairline {
        CatbirdHairline(extent: .fullWidth)
      }
    }
  }
}

// MARK: - Advanced Search View

private struct AdvancedSearchView: View {
  var viewModel: UniversalSearchViewModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        Section("Date Range") {
          DatePicker(
            "Start Date",
            selection: Binding(
              get: { viewModel.dateRangeStart ?? Date.distantPast },
              set: { viewModel.dateRangeStart = $0 }
            ),
            displayedComponents: .date
          )

          DatePicker(
            "End Date",
            selection: Binding(
              get: { viewModel.dateRangeEnd ?? Date() },
              set: { viewModel.dateRangeEnd = $0 }
            ),
            displayedComponents: .date
          )
        }

        Section("Filters") {
          Picker(
            "Result Type",
            selection: Binding(
              get: { viewModel.resultTypeFilter },
              set: { viewModel.resultTypeFilter = $0 }
            )
          ) {
            ForEach(SearchResultType.allCases, id: \.self) { type in
              Text(type.displayName).tag(type)
            }
          }

          VStack(alignment: .leading, spacing: Space.sm) {
            Text(
              "Confidence Threshold: \(viewModel.confidenceThreshold.formatted(.percent.precision(.fractionLength(0))))",
              comment: "Slider label for minimum parse confidence filter in advanced repository search. Placeholder is a formatted percentage."
            )
            .appFont(AppTextRole.caption.monospacedDigits())

            Slider(
              value: Binding(
                get: { viewModel.confidenceThreshold },
                set: { viewModel.confidenceThreshold = $0 }
              ),
              in: 0...1,
              step: 0.1
            )
          }

          Toggle(
            "Include Parse Errors",
            isOn: Binding(
              get: { viewModel.includeParseErrors },
              set: { viewModel.includeParseErrors = $0 }
            )
          )
        }

        Section("Sort Order") {
          Picker(
            "Sort by",
            selection: Binding(
              get: { viewModel.sortOrder },
              set: { viewModel.sortOrder = $0 }
            )
          ) {
            ForEach(SearchSortOrder.allCases, id: \.self) { order in
              Label(order.displayName, systemImage: order.systemImage).tag(order)
            }
          }
        }
      }
      .navigationTitle("Advanced Search")
      .modifier(RepositoryInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .automatic) {
          Button("Reset") {
            viewModel.dateRangeStart = nil
            viewModel.dateRangeEnd = nil
            viewModel.confidenceThreshold = 0.0
            viewModel.includeParseErrors = false
            viewModel.resultTypeFilter = .all
            viewModel.sortOrder = .relevance
          }
        }

        ToolbarItem(placement: .automatic) {
          Button("Done") {
            dismiss()
          }
        }
      }
    }
  }
}

// MARK: - Search Result Detail View

private struct SearchResultDetailView: View {
  let result: SearchResult
  let repository: RepositoryRecord
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          // Result header
          VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
              Image(systemName: result.type.systemImage)
                .foregroundStyle(result.type.tone.color(in: theme))

              Text(result.type.displayName)
                .appFont(AppTextRole.title2.weight(.bold))
                .foregroundStyle(theme.text(.primary))
            }

            Text(result.date, style: .relative)
              .appFont(AppTextRole.subheadline.monospacedDigits())
              .foregroundStyle(theme.text(.secondary))
          }

          CatbirdHairline(extent: .fullWidth)

          // Content
          VStack(alignment: .leading, spacing: Space.md) {
            RepositoryFolioSectionHeader(title: "Content")

            Text(verbatim: result.content)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(Space.lg)
              .background(theme.surface(.card))
              .catbirdClip(.sm)
          }

          // Metadata
          VStack(alignment: .leading, spacing: 0) {
            RepositoryFolioSectionHeader(title: "Metadata")

            RepositoryFolioRow(label: "Type", value: result.type.displayName)
            RepositoryFolioRow(
              label: "Record Key",
              value: result.recordKey,
              isMonospaced: true
            )
            RepositoryFolioRow(
              label: "Confidence",
              value: result.confidence.formatted(.percent.precision(.fractionLength(1)))
            )
            RepositoryFolioRow(
              label: "Parse Status",
              value: result.parseSuccessful
                ? String(localized: "Success", comment: "Record parse status when parsing succeeded.")
                : String(localized: "Failed", comment: "Record parse status when parsing failed."),
              valueTone: result.parseSuccessful ? .success : .danger,
              showsHairline: false
            )
          }
        }
        .padding(Space.screenMargin)
        .catbirdMeasure(.prose)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Search Result")
      .modifier(RepositoryInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .automatic) {
          Button("Done") {
            dismiss()
          }
        }
      }
    }
  }
}

// MARK: - Supporting Types

struct SearchResult: Identifiable {
  let id: UUID
  let type: SearchResultType
  let title: String
  let subtitle: String
  let content: String
  let date: Date
  let confidence: Double
  let parseSuccessful: Bool
  let recordKey: String
  let originalObject: SearchResultObject
}

enum SearchResultObject {
  case post(ParsedPost)
  case connection(ParsedConnection)
  case media(ParsedMedia)
  case profile(ParsedProfile)
}

enum SearchResultType: String, CaseIterable {
  case all
  case post
  case connection
  case media
  case profile

  var displayName: String {
    switch self {
    case .all:
      return String(localized: "All Types", comment: "Repository search filter option showing all record types.")
    case .post:
      return String(localized: "Posts", comment: "Repository search filter option showing post records.")
    case .connection:
      return String(localized: "Connections", comment: "Repository search filter option showing social connection records.")
    case .media:
      return String(localized: "Media", comment: "Repository search filter option showing media records.")
    case .profile:
      return String(localized: "Profiles", comment: "Repository search filter option showing profile records.")
    }
  }

  var systemImage: String {
    switch self {
    case .all:
      return "magnifyingglass"
    case .post:
      return "text.bubble"
    case .connection:
      return "person.2"
    case .media:
      return "photo"
    case .profile:
      return "person.circle"
    }
  }

  var tone: CatbirdTone {
    switch self {
    case .all:
      return .neutral
    case .post:
      return .accent
    case .connection:
      return .success
    case .media:
      return .info
    case .profile:
      return .warning
    }
  }

  var badgeTone: CatbirdBadgeTone {
    switch self {
    case .all:
      return .neutral
    case .post:
      return .accent
    case .connection:
      return .success
    case .media:
      return .info
    case .profile:
      return .warning
    }
  }
}

struct SearchResultGroup {
  let type: SearchResultType
  let results: [SearchResult]
}

enum SearchSortOrder: String, CaseIterable {
  case relevance = "relevance"
  case dateAscending = "date_asc"
  case dateDescending = "date_desc"
  case confidence = "confidence"
  case type = "type"

  var displayName: String {
    switch self {
    case .relevance:
      return String(localized: "Relevance", comment: "Repository search sort option ordering by match relevance.")
    case .dateAscending:
      return String(localized: "Oldest First", comment: "Sort order option from oldest to newest.")
    case .dateDescending:
      return String(localized: "Newest First", comment: "Sort order option from newest to oldest.")
    case .confidence:
      return String(localized: "Parse Confidence", comment: "Sort order option by record parsing confidence score.")
    case .type:
      return String(localized: "Result Type", comment: "Repository search sort option grouping by record type.")
    }
  }

  var systemImage: String {
    switch self {
    case .relevance:
      return "star"
    case .dateAscending:
      return "arrow.up"
    case .dateDescending:
      return "arrow.down"
    case .confidence:
      return "checkmark.circle"
    case .type:
      return "textformat"
    }
  }
}

#if DEBUG
#Preview {
  let sampleRepository = RepositoryRecord(
    backupRecordID: UUID(),
    userDID: "did:plc:example",
    userHandle: "alice.bsky.social",
    originalCarSize: 1024000
  )

  return RepositoryUniversalSearchView(repository: sampleRepository)
    .modelContainer(
      for: [RepositoryRecord.self, ParsedPost.self, ParsedConnection.self, ParsedMedia.self, ParsedProfile.self],
      inMemory: true
    )
}
#endif
