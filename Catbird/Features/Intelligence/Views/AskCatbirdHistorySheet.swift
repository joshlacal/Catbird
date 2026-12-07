import SwiftUI

// MARK: - History Browser Presentation Helpers

enum AskCatbirdHistoryCategory: String, CaseIterable, Identifiable, Sendable {
  case all
  case general
  case postsAndThreads
  case profiles
  case feedsAndLists

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all:
      String(localized: "All", comment: "Ask Catbird history filter chip for all conversations.")
    case .general:
      String(localized: "General", comment: "Ask Catbird history filter chip for general conversations.")
    case .postsAndThreads:
      String(localized: "Posts & Threads", comment: "Ask Catbird history filter chip for post and thread conversations.")
    case .profiles:
      String(localized: "Profiles", comment: "Ask Catbird history filter chip for profile conversations.")
    case .feedsAndLists:
      String(localized: "Feeds & Lists", comment: "Ask Catbird history filter chip for feed and list conversations.")
    }
  }

  /// Filter chips appear only when a user has at least 6 saved chats spanning more than one category.
  static func shouldShowFilterRow(for summaries: [CopilotConversationSummary]) -> Bool {
    guard summaries.count >= 6 else { return false }
    let distinct = Set(summaries.map { category(for: $0.contextKind) })
    return distinct.count > 1
  }

  static func category(for kind: CopilotContextKind) -> Self {
    switch kind {
    case .post, .thread:
      .postsAndThreads
    case .profile:
      .profiles
    case .feed, .list, .starterPack, .smartFilter:
      .feedsAndLists
    case .general, .topic, .search, .bookmarks, .notifications:
      .general
    }
  }

  func matches(_ kind: CopilotContextKind) -> Bool {
    switch self {
    case .all: true
    default: Self.category(for: kind) == self
    }
  }

  /// When a category maps 1:1 to a single `CopilotContextKind`, push that predicate down to SQLite.
  var exactContextKind: CopilotContextKind? {
    switch self {
    case .profiles: .profile
    default: nil
    }
  }
}

enum AskCatbirdHistoryRecencySection: String, CaseIterable, Identifiable, Sendable {
  case today
  case yesterday
  case previous7Days
  case earlier

  var id: String { rawValue }

  var title: String {
    switch self {
    case .today:
      String(localized: "Today", comment: "Ask Catbird history section header for conversations updated today.")
    case .yesterday:
      String(localized: "Yesterday", comment: "Ask Catbird history section header for conversations updated yesterday.")
    case .previous7Days:
      String(localized: "Previous 7 Days", comment: "Ask Catbird history section header for conversations updated in the last 7 days.")
    case .earlier:
      String(localized: "Earlier", comment: "Ask Catbird history section header for older conversations.")
    }
  }

  static func section(
    for date: Date,
    relativeTo now: Date = Date(),
    calendar: Calendar = .current
  ) -> Self {
    if calendar.isDate(date, inSameDayAs: now) {
      return .today
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(date, inSameDayAs: yesterday) {
      return .yesterday
    }
    if let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)),
       date >= sevenDaysAgo {
      return .previous7Days
    }
    return .earlier
  }
}

enum AskCatbirdHistoryRowPresentation {
  static func symbol(for kind: CopilotContextKind) -> String {
    switch kind {
    case .general, .post: "text.bubble"
    case .thread: "bubble.left.and.bubble.right"
    case .profile: "person.crop.circle"
    case .feed: "number"
    case .topic: "flame"
    case .search: "magnifyingglass"
    case .list: "list.bullet.rectangle"
    case .starterPack: "person.3"
    case .bookmarks: "bookmark"
    case .notifications: "bell"
    case .smartFilter: "line.3.horizontal.decrease.circle"
    }
  }
}

// MARK: - All Conversations Sheet

struct AskCatbirdHistorySheet: View {
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let accountDID: String
  let activeConversationID: UUID?
  let loadSummaries: (CopilotHistoryFilter) async throws -> [CopilotConversationSummary]?
  let onSelect: (UUID) -> Void
  let onDelete: (UUID) async -> Void
  let onClearAll: () async -> Void

  @State private var allSummaries: [CopilotConversationSummary] = []
  @State private var searchResults: [CopilotConversationSummary] = []
  @State private var searchQuery: String = ""
  @State private var selectedCategory: AskCatbirdHistoryCategory = .all
  @State private var isLoading: Bool = true
  @State private var errorMessage: String?
  @State private var confirmingClearAll: Bool = false

  init(
    accountDID: String,
    activeConversationID: UUID? = nil,
    loadSummaries: ((CopilotHistoryFilter) async throws -> [CopilotConversationSummary]?)? = nil,
    onSelect: @escaping (UUID) -> Void,
    onDelete: @escaping (UUID) async -> Void,
    onClearAll: @escaping () async -> Void
  ) {
    self.accountDID = accountDID
    self.activeConversationID = activeConversationID
    self.loadSummaries = loadSummaries ?? { filter in
      try await CopilotHistoryStore.shared.summaries(for: accountDID, filter: filter)
    }
    self.onSelect = onSelect
    self.onDelete = onDelete
    self.onClearAll = onClearAll
  }

  private var trimmedQuery: String {
    searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var showsCategoryFilter: Bool {
    AskCatbirdHistoryCategory.shouldShowFilterRow(for: allSummaries)
  }

  private var displayedSummaries: [CopilotConversationSummary] {
    let source = trimmedQuery.isEmpty ? allSummaries : searchResults
    guard selectedCategory != .all else { return source }
    return source.filter { selectedCategory.matches($0.contextKind) }
  }

  private var groupedSections: [(section: AskCatbirdHistoryRecencySection, items: [CopilotConversationSummary])] {
    let now = Date()
    let grouped = Dictionary(grouping: displayedSummaries) { summary in
      AskCatbirdHistoryRecencySection.section(for: summary.updatedAt, relativeTo: now)
    }
    return AskCatbirdHistoryRecencySection.allCases.compactMap { section in
      guard let items = grouped[section], !items.isEmpty else { return nil }
      return (section, items)
    }
  }

  private struct QueryIdentity: Equatable {
    let accountDID: String
    let query: String
    let category: AskCatbirdHistoryCategory
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if let errorMessage {
          AskCatbirdNotice(
            text: errorMessage,
            icon: "exclamationmark.triangle.fill",
            tone: .danger,
            onDismiss: { self.errorMessage = nil }
          )
          .padding(.top, Space.sm)
        }

        if showsCategoryFilter {
          categoryFilterBar
        }

        contentBody
      }
      .navigationTitle("Conversations")
      .platformInlineNavigationTitle()
      .searchable(text: $searchQuery, prompt: Text("Search conversations"))
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
        if !allSummaries.isEmpty {
          ToolbarItem(placement: .primaryAction) {
            Button(role: .destructive) {
              confirmingClearAll = true
            } label: {
              Image(systemName: "trash")
            }
            .accessibilityLabel("Clear All History")
            .accessibilityIdentifier("ask-catbird-history-clear-all")
          }
        }
      }
      .confirmationDialog(
        "Clear All Ask Catbird History?",
        isPresented: $confirmingClearAll,
        titleVisibility: .visible
      ) {
        Button("Clear All History", role: .destructive) {
          Task {
            await onClearAll()
            allSummaries = []
            searchResults = []
            selectedCategory = .all
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("This deletes every saved Ask Catbird conversation for this account.")
      }
      .task(id: QueryIdentity(accountDID: accountDID, query: trimmedQuery, category: selectedCategory)) {
        await reload()
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large], usesGroupedBackground: true)
    .accessibilityIdentifier("ask-catbird-history-sheet")
  }

  private var categoryFilterBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(AskCatbirdHistoryCategory.allCases) { category in
          CatbirdChip(
            title: Text(verbatim: category.title),
            isSelected: selectedCategory == category,
            size: .sm
          ) {
            selectedCategory = category
          }
        }
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.sm)
    }
    .accessibilityIdentifier("ask-catbird-history-filters")
  }

  /// Brand rule (`10-delight.md`): never show the companion bird (`CatbirdEmptyState`)
  /// when history loading failed and an error banner is visible.
  static func showsEmptyBirdState(
    isLoading: Bool,
    allSummariesEmpty: Bool,
    trimmedQuery: String,
    errorMessage: String?
  ) -> Bool {
    !isLoading && allSummariesEmpty && trimmedQuery.isEmpty && errorMessage == nil
  }

  @ViewBuilder
  private var contentBody: some View {
    if isLoading && allSummaries.isEmpty {
      VStack {
        Spacer()
        ProgressView()
        Spacer()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if errorMessage != nil && allSummaries.isEmpty {
      VStack(spacing: Space.md) {
        Image(systemName: "exclamationmark.circle")
          .catbirdSymbol(.prominent)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)
        Text("Unable to load conversations")
          .appFont(AppTextRole.title3.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .accessibilityAddTraits(.isHeader)
        Button("Try Again") {
          Task { await reload() }
        }
        .buttonStyle(.catbird(.tonal, size: .md))
      }
      .padding(Space.x3l)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityIdentifier("ask-catbird-history-error-state")
    } else if Self.showsEmptyBirdState(
      isLoading: isLoading,
      allSummariesEmpty: allSummaries.isEmpty,
      trimmedQuery: trimmedQuery,
      errorMessage: errorMessage
    ) {
      CatbirdEmptyState(
        "No Past Chats",
        message: "Your Ask Catbird conversations will stay here for this account."
      )
    } else if displayedSummaries.isEmpty {
      if !trimmedQuery.isEmpty {
        ContentUnavailableView.search(text: trimmedQuery)
      } else {
        ContentUnavailableView(
          "No Matching Conversations",
          systemImage: "text.bubble",
          description: Text("Try another category to see your saved chats.")
        )
      }
    } else {
      List {
        ForEach(groupedSections, id: \.section) { group in
          Section {
            ForEach(group.items) { summary in
              historyRow(summary)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                  Button(role: .destructive) {
                    Task { await deleteSummary(summary.id) }
                  } label: {
                    Label("Delete", systemImage: "trash")
                  }
                }
            }
          } header: {
            Text(group.section.title)
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(theme.text(.secondary))
          }
        }
      }
    }
  }

  private func historyRow(_ summary: CopilotConversationSummary) -> some View {
    Button {
      onSelect(summary.id)
      dismiss()
    } label: {
      HStack(alignment: .top, spacing: Space.md) {
        Image(systemName: AskCatbirdHistoryRowPresentation.symbol(for: summary.contextKind))
          .catbirdSymbol(.inline)
          .foregroundStyle(theme.text(.secondary))
          .frame(width: IconSize.md, alignment: .center)
          .padding(.top, Space.hairline)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Text(summary.title)
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .lineLimit(1)
            Spacer(minLength: Space.xs)
            if summary.id == activeConversationID {
              Image(systemName: "checkmark")
                .appFont(AppTextRole.caption.weight(.semibold))
                .foregroundStyle(theme.accentText)
                .accessibilityLabel("Current conversation")
            }
          }

          if !summary.snippet.isEmpty {
            Text(summary.snippet)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
          }

          HStack(spacing: Space.xs) {
            if !summary.contextTitle.isEmpty {
              Text(summary.contextTitle)
                .lineLimit(1)
              Text("·")
                .accessibilityHidden(true)
            }
            Text(summary.updatedAt, style: .relative)
              .lineLimit(1)
          }
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
        }
      }
      .padding(.vertical, Space.xs)
      .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @MainActor
  private func reload() async {
    guard !accountDID.isEmpty else {
      allSummaries = []
      searchResults = []
      isLoading = false
      return
    }
    isLoading = true
    errorMessage = nil
    do {
      if trimmedQuery.isEmpty {
        if let fetched = try await loadSummaries(.all) {
          allSummaries = fetched
          searchResults = []
          if !AskCatbirdHistoryCategory.shouldShowFilterRow(for: fetched) {
            selectedCategory = .all
          }
        }
      } else {
        if allSummaries.isEmpty, let baseline = try await loadSummaries(.all) {
          allSummaries = baseline
        }
        let filter = CopilotHistoryFilter.search(query: trimmedQuery, kind: selectedCategory.exactContextKind)
        if let fetched = try await loadSummaries(filter) {
          searchResults = fetched
        }
      }
    } catch is CancellationError {
      return
    } catch {
      errorMessage = error.localizedDescription
    }
    isLoading = false
  }

  @MainActor
  private func deleteSummary(_ id: UUID) async {
    await onDelete(id)
    allSummaries.removeAll { $0.id == id }
    searchResults.removeAll { $0.id == id }
    if !AskCatbirdHistoryCategory.shouldShowFilterRow(for: allSummaries) {
      selectedCategory = .all
    }
  }
}
