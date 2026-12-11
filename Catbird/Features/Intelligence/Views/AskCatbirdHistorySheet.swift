import OSLog
import SwiftUI

private let askCatbirdHistorySheetLogger = Logger(subsystem: "blue.catbird", category: "AskCatbirdHistorySheet")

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

// MARK: - Reusable Conversation List (Sidebar, Compact Stack & Standalone Sheet)

/// Reusable Ask Catbird conversation browser powering both the adaptive `NavigationSplitView`
/// sidebar / compact conversation list inside `CatbirdCopilotSheet` and the standalone
/// `AskCatbirdHistorySheet` used from Settings.
struct AskCatbirdConversationListView: View {
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  let accountDID: String
  let activeConversationID: UUID?
  let refreshToken: Int
  let usesLiquidGlassSurface: Bool
  let loadSummaries: (CopilotHistoryFilter) async throws -> [CopilotConversationSummary]?
  let onSelect: (UUID) -> Void
  let onNewChat: (() -> Void)?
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
    refreshToken: Int = 0,
    usesLiquidGlassSurface: Bool = false,
    loadSummaries: ((CopilotHistoryFilter) async throws -> [CopilotConversationSummary]?)? = nil,
    onSelect: @escaping (UUID) -> Void,
    onNewChat: (() -> Void)? = nil,
    onDelete: @escaping (UUID) async -> Void,
    onClearAll: @escaping () async -> Void
  ) {
    self.accountDID = accountDID
    self.activeConversationID = activeConversationID
    self.refreshToken = refreshToken
    self.usesLiquidGlassSurface = usesLiquidGlassSurface
    self.loadSummaries = loadSummaries ?? { filter in
      try await CopilotHistoryStore.shared.summaries(for: accountDID, filter: filter)
    }
    self.onSelect = onSelect
    self.onNewChat = onNewChat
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
    let refreshToken: Int
  }

  var body: some View {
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
    .searchable(text: $searchQuery, prompt: Text("Search conversations"))
    .toolbar {
      if let onNewChat {
        ToolbarItem(placement: .primaryAction) {
          Button(action: onNewChat) {
            Image(systemName: "square.and.pencil")
          }
          .accessibilityLabel("New Chat")
          .accessibilityIdentifier("ask-catbird-history-new-chat")
        }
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
    .task(id: QueryIdentity(
      accountDID: accountDID,
      query: trimmedQuery,
      category: selectedCategory,
      refreshToken: refreshToken
    )) {
      await reload()
    }
    .accessibilityIdentifier("ask-catbird-history-list")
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
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
    .accessibilityIdentifier("ask-catbird-history-filters")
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
    } else if AskCatbirdHistorySheet.showsEmptyBirdState(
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
      .modifier(
        AskCatbirdConversationListStyleModifier(
          usesLiquidGlassSurface: usesLiquidGlassSurface && !theme.isTrueBlack && !reduceTransparency
        )
      )
    }
  }

  private func historyRow(_ summary: CopilotConversationSummary) -> some View {
    let isActive = summary.id == activeConversationID
    return Button {
      onSelect(summary.id)
    } label: {
      HStack(alignment: .top, spacing: Space.md) {
        Image(systemName: AskCatbirdHistoryRowPresentation.symbol(for: summary.contextKind))
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(isActive ? theme.accentText : theme.text(.secondary))
          .frame(width: AvatarSize.sm, height: AvatarSize.sm)
          .background(theme.surface(.elevated), in: Radius.sm.shape)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Text(summary.title)
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .lineLimit(1)
            Spacer(minLength: Space.xs)
            if isActive {
              Image(systemName: "checkmark.circle.fill")
                .appFont(AppTextRole.footnote)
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
            Text(AskCatbirdTimestampFormatting.relativeTimestamp(from: summary.updatedAt))
              .lineLimit(1)
              .accessibilityLabel(
                AskCatbirdTimestampFormatting.accessibleRelativeTimestamp(from: summary.updatedAt)
              )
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
      askCatbirdHistorySheetLogger.error("Failed to load Ask Catbird history summaries: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "load conversation history", comment: "Action phrase when loading Ask Catbird history sheet fails")
      ) {
        errorMessage = message
      }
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

private struct AskCatbirdConversationListStyleModifier: ViewModifier {
  let usesLiquidGlassSurface: Bool

  func body(content: Content) -> some View {
    #if os(iOS)
    if usesLiquidGlassSurface {
      content
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    } else {
      content.listStyle(.insetGrouped)
    }
    #else
    if usesLiquidGlassSurface {
      content
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    } else {
      content.listStyle(.sidebar)
    }
    #endif
  }
}

// MARK: - All Conversations Sheet

struct AskCatbirdHistorySheet: View {
  @Environment(\.dismiss) private var dismiss

  let accountDID: String
  let activeConversationID: UUID?
  let loadSummaries: (CopilotHistoryFilter) async throws -> [CopilotConversationSummary]?
  let onSelect: (UUID) -> Void
  let onDelete: (UUID) async -> Void
  let onClearAll: () async -> Void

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

  var body: some View {
    NavigationStack {
      AskCatbirdConversationListView(
        accountDID: accountDID,
        activeConversationID: activeConversationID,
        loadSummaries: loadSummaries,
        onSelect: { selectedID in
          onSelect(selectedID)
          dismiss()
        },
        onDelete: onDelete,
        onClearAll: onClearAll
      )
      .navigationTitle("Conversations")
      .platformInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large], usesGroupedBackground: true, prefersLiquidGlass: true)
    .accessibilityIdentifier("ask-catbird-history-sheet")
  }
}
