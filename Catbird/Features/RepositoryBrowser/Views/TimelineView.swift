import Foundation
import OSLog
import Petrel
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Timeline Browser

/// Single-stack archival timeline view with chronological year/month index scrubbing.
struct RepositoryTimelineView: View {
  let repository: RepositoryRecord
  @Binding var searchQuery: String
  @Binding var targetMonthKey: String?
  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @State private var viewModel: TimelineViewModel
  @State private var selectedPost: ParsedPost?
  @State private var activeMonthKey: String?

  init(
    repository: RepositoryRecord,
    searchQuery: Binding<String> = .constant(""),
    targetMonthKey: Binding<String?> = .constant(nil)
  ) {
    self.repository = repository
    self._searchQuery = searchQuery
    self._targetMonthKey = targetMonthKey
    self._viewModel = State(wrappedValue: TimelineViewModel(repositoryID: repository.id))
  }

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  var body: some View {
    VStack(spacing: 0) {
      filterControlsBar

      CatbirdHairline()

      if viewModel.posts.isEmpty && !viewModel.isLoading {
        emptyTimelineView
      } else {
        timelineContentView
      }
    }
    .background(theme.surface(.canvas))
    .sheet(item: $selectedPost) { post in
      PostDetailView(post: post, repository: repository)
    }
    .onAppear {
      viewModel.setModelContext(modelContext)
      viewModel.searchQuery = searchQuery
      if viewModel.posts.isEmpty {
        viewModel.loadPosts()
      }
    }
    .onChange(of: searchQuery) { _, newValue in
      viewModel.searchQuery = newValue
    }
  }

  // MARK: - Inline Filter Controls

  private var filterControlsBar: some View {
    HStack(spacing: Space.sm) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(PostTypeFilter.allCases, id: \.self) { filter in
            CatbirdChip(
              title: Text(verbatim: filter.displayName),
              isSelected: viewModel.postTypeFilter == filter,
              size: .sm
            ) {
              viewModel.postTypeFilter = filter
            }
          }
        }
        .padding(.leading, Space.screenMargin)
        .padding(.vertical, Space.xs)
      }

      Menu {
        Button("Refresh", systemImage: "arrow.clockwise") {
          viewModel.resetPagination()
          viewModel.loadPosts()
        }

        Picker("Sort Order", selection: $viewModel.sortOrder) {
          ForEach(TimelineSortOrder.allCases, id: \.self) { order in
            Label(order.displayName, systemImage: order.systemImage).tag(order)
          }
        }

        Toggle("Show Parse Errors", isOn: $viewModel.showParseErrors)
      } label: {
        Image(systemName: "line.3.horizontal.decrease.circle")
          .catbirdSymbol(.toolbar)
          .foregroundStyle(theme.text(.primary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(Text("Sort and Filter Options"))
      .padding(.trailing, Space.sm)
    }
  }

  // MARK: - Timeline Content + Scrubber

  private var timelineContentView: some View {
    ScrollViewReader { proxy in
      let groups = viewModel.groupedPosts
      let scrubberStops = viewModel.scrubberStops

      HStack(alignment: .top, spacing: 0) {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if groups.isEmpty && !viewModel.isLoading {
              ArchivalEmptyState(
                systemImage: "magnifyingglass",
                title: "No Matching Posts",
                message: "Try adjusting your search query or post filter to view archived posts.",
                actionTitle: "Reset Filters"
              ) {
                viewModel.postTypeFilter = .all
                viewModel.showParseErrors = false
                searchQuery = ""
              }
            } else {
              ForEach(groups) { group in
                TimelineDateHeader(date: group.date, postCount: group.posts.count)
                  .id(group.id)
                  .onAppear {
                    if activeMonthKey == nil {
                      activeMonthKey = group.monthKey
                    }
                  }

                ForEach(group.posts, id: \.id) { post in
                  TimelinePostRow(post: post) {
                    selectedPost = post
                  }
                  .onAppear {
                    if post == viewModel.posts.last {
                      viewModel.loadMorePosts()
                    }
                  }

                  CatbirdHairline()
                }
              }
            }

            if viewModel.isLoading {
              HStack(spacing: Space.sm) {
                ProgressView()
                  .progressViewStyle(.circular)
                Text("Loading posts…")
                  .appFont(AppTextRole.footnote)
                  .foregroundStyle(theme.text(.secondary))
              }
              .frame(maxWidth: .infinity)
              .padding(Space.lg)
            }
          }
          .padding(.horizontal, Space.screenMargin)
          .padding(.bottom, Space.xxl)
          .catbirdMeasure(.feed)
        }
        .refreshable {
          viewModel.resetPagination()
          viewModel.loadPosts()
        }

        if scrubberStops.count > 1 {
          TimelineMonthScrubber(
            stops: scrubberStops,
            activeMonthKey: activeMonthKey ?? scrubberStops.first?.monthKey
          ) { selectedStop in
            jumpToMonth(selectedStop.monthKey, groups: groups, proxy: proxy, animated: !effectiveReduceMotion)
          }
        }
      }
      .onChange(of: targetMonthKey) { _, requestedMonthKey in
        guard let requestedMonthKey else { return }
        jumpToMonth(requestedMonthKey, groups: groups, proxy: proxy, animated: !effectiveReduceMotion)
        targetMonthKey = nil
      }
      .onChange(of: groups.count) { _, _ in
        if let requestedMonthKey = targetMonthKey, !groups.isEmpty {
          jumpToMonth(requestedMonthKey, groups: groups, proxy: proxy, animated: !effectiveReduceMotion)
          targetMonthKey = nil
        }
      }
    }
  }

  private func jumpToMonth(
    _ monthKey: String,
    groups: [TimelineGroup],
    proxy: ScrollViewProxy,
    animated: Bool
  ) {
    activeMonthKey = monthKey
    guard let targetGroup = groups.first(where: { $0.monthKey == monthKey }) ?? groups.first else {
      return
    }
    if animated {
      Motion.withAnimation(MotionIntent.instant, reduceMotion: effectiveReduceMotion) {
        proxy.scrollTo(targetGroup.id, anchor: .top)
      }
    } else {
      proxy.scrollTo(targetGroup.id, anchor: .top)
    }
  }

  // MARK: - Empty Timeline View

  @ViewBuilder
  private var emptyTimelineView: some View {
    if let errorMessage = viewModel.errorMessage {
      ErrorStateView(
        message: errorMessage,
        title: String(
          localized: "Couldn’t Load Posts",
          comment: "Error state title when repository posts fail to load."
        ),
        style: .fullScreen,
        retryAction: { viewModel.loadPosts() }
      )
    } else {
      ArchivalEmptyState(
        systemImage: "calendar.badge.exclamationmark",
        title: "No Timeline Data",
        message:
          "No posts found in this repository's timeline. This could indicate parsing issues or an empty repository.",
        actionTitle: "Retry Loading",
        action: { viewModel.loadPosts() }
      )
    }
  }
}

// MARK: - Timeline Month Scrubber

private struct TimelineMonthScrubber: View {
  let stops: [TimelineScrubberStop]
  let activeMonthKey: String?
  let onSelectStop: (TimelineScrubberStop) -> Void
  @Environment(\.catbirdTheme) private var theme
  @State private var lastScrubbedKey: String?

  var body: some View {
    GeometryReader { geometry in
      VStack(spacing: 0) {
        ForEach(stops) { stop in
          let isActive = stop.monthKey == activeMonthKey
          Button {
            triggerSelectionHaptic()
            onSelectStop(stop)
          } label: {
            Text(verbatim: stop.label)
              .appFont(
                stop.isYear
                  ? AppTextRole.caption2.weight(.semibold).monospacedDigits()
                  : AppTextRole.caption2.weight(isActive ? .semibold : .regular).monospaced()
              )
              .foregroundStyle(isActive ? theme.accentText : theme.text(.secondary))
              .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .trailing)
              .padding(.trailing, Space.sm)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(verbatim: stop.accessibilityLabel))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            guard !stops.isEmpty, geometry.size.height > 0 else { return }
            let clampedY = min(max(value.location.y, 0), geometry.size.height - 1)
            let ratio = clampedY / geometry.size.height
            let index = min(max(Int(ratio * CGFloat(stops.count)), 0), stops.count - 1)
            let stop = stops[index]
            if lastScrubbedKey != stop.monthKey {
              lastScrubbedKey = stop.monthKey
              triggerSelectionHaptic()
              onSelectStop(stop)
            }
          }
          .onEnded { _ in
            lastScrubbedKey = nil
          }
      )
    }
    .frame(width: ControlHeight.minHitTarget)
  }

  private func triggerSelectionHaptic() {
    #if os(iOS)
      PlatformHaptics.selection()
    #endif
  }
}

// MARK: - Timeline ViewModel

@MainActor
@Observable
final class TimelineViewModel {
  private let repositoryID: UUID
  private var modelContext: ModelContext?
  private let logger = Logger(subsystem: "blue.catbird", category: "TimelineViewModel")

  var posts: [ParsedPost] = []
  var isLoading = false
  var errorMessage: String?
  var searchQuery = ""
  var sortOrder: TimelineSortOrder = .dateDescending
  var postTypeFilter: PostTypeFilter = .all
  var showParseErrors = false

  // Pagination properties
  private var currentPage = 0
  private let pageSize = 100
  private var hasMorePosts = true

  init(repositoryID: UUID) {
    self.repositoryID = repositoryID
    logger.debug("TimelineViewModel initialized for repository: \(repositoryID.uuidString)")
  }

  func setModelContext(_ context: ModelContext) {
    self.modelContext = context
    logger.debug("TimelineViewModel received ModelContext")
  }

  var filteredPosts: [ParsedPost] {
    var filtered = posts

    if !searchQuery.isEmpty {
      filtered = filtered.filter { post in
        post.text.localizedCaseInsensitiveContains(searchQuery)
          || post.recordKey.localizedCaseInsensitiveContains(searchQuery)
      }
    }

    switch postTypeFilter {
    case .all:
      break
    case .originalPosts:
      filtered = filtered.filter { $0.replyToRecordKey == nil && $0.quotedRecordKey == nil }
    case .replies:
      filtered = filtered.filter { $0.replyToRecordKey != nil }
    case .quotes:
      filtered = filtered.filter { $0.quotedRecordKey != nil }
    case .withMedia:
      filtered = filtered.filter { $0.mediaAttachmentCount > 0 }
    }

    if !showParseErrors {
      filtered = filtered.filter { $0.parseSuccessful }
    }

    switch sortOrder {
    case .dateAscending:
      filtered.sort { $0.createdAt < $1.createdAt }
    case .dateDescending:
      filtered.sort { $0.createdAt > $1.createdAt }
    case .confidence:
      filtered.sort { $0.parseConfidence > $1.parseConfidence }
    }

    return filtered
  }

  var groupedPosts: [TimelineGroup] {
    let calendar = Calendar.current
    let grouped = Dictionary(grouping: filteredPosts) { post in
      calendar.startOfDay(for: post.createdAt)
    }

    let mapped = grouped.map { date, dayPosts -> TimelineGroup in
      let year = calendar.component(.year, from: date)
      let month = calendar.component(.month, from: date)
      let monthKey = String(format: "%04d-%02d", year, month)
      let sortedDayPosts =
        sortOrder == .dateAscending
        ? dayPosts.sorted { $0.createdAt < $1.createdAt }
        : dayPosts.sorted { $0.createdAt > $1.createdAt }
      return TimelineGroup(date: date, monthKey: monthKey, posts: sortedDayPosts)
    }

    return sortOrder == .dateAscending
      ? mapped.sorted { $0.date < $1.date }
      : mapped.sorted { $0.date > $1.date }
  }

  var scrubberStops: [TimelineScrubberStop] {
    let calendar = Calendar.current
    var seenMonths: Set<String> = []
    var seenYears: Set<Int> = []
    var stops: [TimelineScrubberStop] = []

    for group in groupedPosts {
      let year = calendar.component(.year, from: group.date)
      let monthKey = group.monthKey

      if seenYears.insert(year).inserted {
        stops.append(
          TimelineScrubberStop(
            id: "year-\(year)",
            label: String(year),
            monthKey: monthKey,
            isYear: true,
            accessibilityLabel: String(year)
          )
        )
      }

      if seenMonths.insert(monthKey).inserted {
        let monthShort = group.date.formatted(.dateTime.month(.abbreviated))
        let monthFull = group.date.formatted(.dateTime.month(.wide).year())
        stops.append(
          TimelineScrubberStop(
            id: monthKey,
            label: monthShort,
            monthKey: monthKey,
            isYear: false,
            accessibilityLabel: monthFull
          )
        )
      }

      if stops.count >= 12 {
        break
      }
    }

    return stops
  }

  func loadPosts() {
    guard let modelContext = modelContext else {
      logger.error("loadPosts called but modelContext is nil")
      errorMessage = String(
        localized: "ModelContext not available",
        comment: "Internal error when SwiftData model context is missing."
      )
      return
    }

    logger.debug("Loading posts for repository: \(self.repositoryID.uuidString)")
    isLoading = true
    errorMessage = nil

    do {
      let repoDescriptor = FetchDescriptor<RepositoryRecord>(
        predicate: #Predicate { $0.id == repositoryID }
      )
      let repositories = try modelContext.fetch(repoDescriptor)

      if let repo = repositories.first {
        logger.debug("Found repository: \(repo.userHandle) with \(repo.postCount) posts")
      } else {
        logger.error("Repository not found for ID: \(self.repositoryID.uuidString)")
        errorMessage = String(
          localized: "Repository not found",
          comment: "Error shown when repository record cannot be found."
        )
        isLoading = false
        return
      }

      var descriptor = FetchDescriptor<ParsedPost>(
        predicate: #Predicate { $0.repositoryRecordID == repositoryID },
        sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
      )

      descriptor.fetchLimit = pageSize
      descriptor.fetchOffset = currentPage * pageSize

      let fetchedPosts = try modelContext.fetch(descriptor)
      logger.debug("Fetched \(fetchedPosts.count) posts from SwiftData (page \(self.currentPage))")

      if fetchedPosts.count < pageSize {
        hasMorePosts = false
      }

      if currentPage == 0 {
        posts = fetchedPosts
      } else {
        posts.append(contentsOf: fetchedPosts)
      }
    } catch {
      logger.error("Failed to load posts: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(
          localized: "load timeline",
          comment: "Action phrase for error shown when loading timeline posts fails."
        )
      )
    }

    isLoading = false
  }

  func loadMorePosts() {
    guard !isLoading && hasMorePosts else { return }
    currentPage += 1
    loadPosts()
  }

  func resetPagination() {
    currentPage = 0
    hasMorePosts = true
    posts.removeAll()
  }
}

// MARK: - Supporting Views

private struct TimelineDateHeader: View {
  let date: Date
  let postCount: Int
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.xs) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text(date, format: Date.FormatStyle(date: .abbreviated, time: .omitted))
          .appFont(AppTextRole.caption2.weight(.semibold))
          .textCase(.uppercase)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityAddTraits(.isHeader)

        Spacer(minLength: Space.sm)

        Text(postCount, format: .number)
          .appFont(AppTextRole.caption2.monospacedDigits())
          .foregroundStyle(theme.text(.secondary))
      }
      .padding(.top, Space.lg)

      CatbirdHairline()
    }
  }
}

private struct TimelinePostRow: View {
  let post: ParsedPost
  let onTap: () -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: onTap) {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
          PostTypeIcon(post: post)

          Text(post.createdAt, format: Date.FormatStyle(date: .omitted, time: .shortened))
            .appFont(AppTextRole.caption.monospacedDigits())
            .foregroundStyle(theme.text(.secondary))

          Spacer(minLength: Space.sm)

          if !post.parseSuccessful {
            Image(systemName: "exclamationmark.triangle.fill")
              .catbirdSymbol(.compact)
              .foregroundStyle(CatbirdTone.warning.color(in: theme))
          }

          Text(verbatim: ArchivalIdentifierFormatter.truncatedRecordURI(recordKey: post.recordKey))
            .appFont(AppTextRole.caption2.monospaced())
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        Text(post.displayText)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.leading)
          .lineLimit(6)

        if hasMetadataBadges {
          HStack(spacing: Space.md) {
            if post.replyToRecordKey != nil {
              Label {
                Text("Reply", comment: "Badge indicating a timeline post is a reply.")
              } icon: {
                Image(systemName: "arrowshape.turn.up.left")
              }
              .appFont(AppTextRole.caption2)
              .foregroundStyle(theme.accentText)
            }

            if post.quotedRecordKey != nil {
              Label {
                Text("Quote", comment: "Badge indicating a timeline post quotes another post.")
              } icon: {
                Image(systemName: "quote.bubble")
              }
              .appFont(AppTextRole.caption2)
              .foregroundStyle(CatbirdTone.success.color(in: theme))
            }

            if post.mediaAttachmentCount > 0 {
              Label {
                Text(post.mediaAttachmentCount, format: .number)
              } icon: {
                Image(systemName: "photo")
              }
              .appFont(AppTextRole.caption2.monospacedDigits())
              .foregroundStyle(theme.text(.secondary))
            }

            if post.hasExternalLinks {
              Label {
                Text("Link", comment: "Badge indicating a timeline post contains an external link.")
              } icon: {
                Image(systemName: "link")
              }
              .appFont(AppTextRole.caption2)
              .foregroundStyle(CatbirdTone.info.color(in: theme))
            }

            Spacer(minLength: Space.xs)

            if post.parseConfidence < 0.99 {
              RepositoryConfidenceBadge(confidence: post.parseConfidence)
            }
          }
        }
      }
      .padding(.vertical, Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private var hasMetadataBadges: Bool {
    post.replyToRecordKey != nil
      || post.quotedRecordKey != nil
      || post.mediaAttachmentCount > 0
      || post.hasExternalLinks
      || post.parseConfidence < 0.99
  }
}

private struct PostTypeIcon: View {
  let post: ParsedPost
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Group {
      if post.replyToRecordKey != nil {
        Image(systemName: "arrowshape.turn.up.left.fill")
          .foregroundStyle(theme.accentText)
      } else if post.quotedRecordKey != nil {
        Image(systemName: "quote.bubble.fill")
          .foregroundStyle(CatbirdTone.success.color(in: theme))
      } else {
        Image(systemName: "text.bubble.fill")
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .catbirdSymbol(.compact)
  }
}

// MARK: - Post Detail View

private struct PostDetailView: View {
  let post: ParsedPost
  let repository: RepositoryRecord
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @State private var exportDocument: PostJSONExportDocument?
  @State private var exportErrorMessage: String?

  private var rawDataExtraSections: [RepositoryRawDataSection] {
    var sections: [RepositoryRawDataSection] = []
    if !post.facets.isEmpty && post.facets != "[]" {
      sections.append(RepositoryRawDataSection(title: "Facets (Rich Text)", content: post.facets))
    }
    if !post.embeds.isEmpty && post.embeds != "[]" {
      sections.append(RepositoryRawDataSection(title: "Embeds", content: post.embeds))
    }
    return sections
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
              PostTypeIcon(post: post)
              Text(verbatim: post.postType)
                .appFont(AppTextRole.title3.weight(.semibold))
                .foregroundStyle(theme.text(.primary))
              Spacer()
              RepositoryConfidenceBadge(confidence: post.parseConfidence)
            }

            Text(post.ageDescription)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }

          VStack(alignment: .leading, spacing: Space.sm) {
            ArchivalSectionLabel("Content")

            Text(post.displayText)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(Space.lg)
              .background(theme.surface(.card))
              .catbirdClip(.sm)
          }

          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Metadata")
            ArchivalKeyValueRow(label: "Record Key", value: post.recordKey, isMonospaced: true)
            ArchivalKeyValueRow(label: "Post Type", value: post.postType)
            ArchivalKeyValueRow(
              label: "Confidence",
              value: post.parseConfidence.formatted(.percent.precision(.fractionLength(1)))
            )
            ArchivalKeyValueRow(
              label: "Media Count",
              value: post.mediaAttachmentCount.formatted(.number)
            )
            ArchivalKeyValueRow(
              label: "Has Links",
              value: post.hasExternalLinks
                ? String(localized: "Yes", comment: "Affirmative boolean value in metadata grid.")
                : String(localized: "No", comment: "Negative boolean value in metadata grid.")
            )
            ArchivalKeyValueRow(
              label: "Has Mentions",
              value: post.hasMentions
                ? String(localized: "Yes", comment: "Affirmative boolean value in metadata grid.")
                : String(localized: "No", comment: "Negative boolean value in metadata grid.")
            )
            ArchivalKeyValueRow(
              label: "Has Hashtags",
              value: post.hasHashtags
                ? String(localized: "Yes", comment: "Affirmative boolean value in metadata grid.")
                : String(localized: "No", comment: "Negative boolean value in metadata grid.")
            )
            ArchivalKeyValueRow(
              label: "Parse Status",
              value: post.parseSuccessful
                ? String(localized: "Success", comment: "Record parse status when parsing succeeded.")
                : String(localized: "Failed", comment: "Record parse status when parsing failed."),
              tone: post.parseSuccessful ? .success : .danger,
              showsHairline: false
            )
          }

          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Technical Details")
            ArchivalKeyValueRow(
              label: "CID",
              value: post.recordCID,
              isMonospaced: true,
              showsHairline: post.replyToRecordKey != nil || post.quotedRecordKey != nil
            )
            if let replyKey = post.replyToRecordKey {
              ArchivalKeyValueRow(
                label: "Reply To",
                value: replyKey,
                isMonospaced: true,
                showsHairline: post.quotedRecordKey != nil
              )
            }
            if let quoteKey = post.quotedRecordKey {
              ArchivalKeyValueRow(
                label: "Quote",
                value: quoteKey,
                isMonospaced: true,
                showsHairline: false
              )
            }
          }

          if !post.parseSuccessful {
            CatbirdNotice(
              tone: .error,
              title: Text("Parse Error"),
              message: Text(
                post.parseErrorMessage
                  ?? String(
                    localized: "Unknown parsing error",
                    comment: "Fallback message when a post record failed to parse without a specific error message."
                  )
              )
            )
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.lg)
        .catbirdMeasure(.feed)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Post Detail")
      .modifier(ArchivalInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .automatic) {
          Button {
            prepareJSONExport()
          } label: {
            Image(systemName: "square.and.arrow.up")
          }
          .accessibilityLabel(Text("Export Post JSON"))
        }

        ToolbarItem(placement: .automatic) {
          Button("Close") {
            dismiss()
          }
        }
      }
      .modifier(RepositoryRawDataSheet(rawCBORData: post.rawCBORData, extraSections: rawDataExtraSections))
      .fileExporter(
        isPresented: Binding(
          get: { exportDocument != nil },
          set: { if !$0 { exportDocument = nil } }
        ),
        document: exportDocument,
        contentType: .json,
        defaultFilename: "\(repository.userHandle)_\(post.recordKey).json"
      ) { result in
        if case .failure(let error) = result {
          exportErrorMessage = UserFacingError.message(
            for: error,
            action: String(
              localized: "export post JSON",
              comment: "Action phrase when exporting a single archived post as JSON fails."
            )
          )
        }
        exportDocument = nil
      }
      .alert(
        "Export Error",
        isPresented: Binding(
          get: { exportErrorMessage != nil },
          set: { if !$0 { exportErrorMessage = nil } }
        )
      ) {
        Button("OK") {
          exportErrorMessage = nil
        }
      } message: {
        Text(exportErrorMessage ?? "")
      }
    }
  }

  private func prepareJSONExport() {
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      encoder.dateEncodingStrategy = .iso8601
      let data = try encoder.encode(ParsedPostExport(post))
      exportDocument = PostJSONExportDocument(data: data)
    } catch {
      exportErrorMessage = UserFacingError.message(
        for: error,
        action: String(
          localized: "encode post JSON",
          comment: "Action phrase when encoding a single archived post to JSON fails."
        )
      )
    }
  }
}

private struct PostJSONExportDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.json] }
  let data: Data

  init(data: Data) {
    self.data = data
  }

  init(configuration: ReadConfiguration) throws {
    self.data = configuration.file.regularFileContents ?? Data()
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

// MARK: - Supporting Types

struct TimelineGroup: Identifiable {
  let date: Date
  let monthKey: String
  let posts: [ParsedPost]

  var id: Date { date }
}

struct TimelineScrubberStop: Identifiable {
  let id: String
  let label: String
  let monthKey: String
  let isYear: Bool
  let accessibilityLabel: String
}

enum TimelineSortOrder: String, CaseIterable {
  case dateAscending = "date_asc"
  case dateDescending = "date_desc"
  case confidence

  var displayName: String {
    switch self {
    case .dateAscending:
      return String(localized: "Oldest First", comment: "Sort order option from oldest to newest.")
    case .dateDescending:
      return String(localized: "Newest First", comment: "Sort order option from newest to oldest.")
    case .confidence:
      return String(localized: "Parse Confidence", comment: "Sort order option by record parsing confidence score.")
    }
  }

  var systemImage: String {
    switch self {
    case .dateAscending:
      return "arrow.up"
    case .dateDescending:
      return "arrow.down"
    case .confidence:
      return "checkmark.circle"
    }
  }
}

enum PostTypeFilter: String, CaseIterable {
  case all
  case originalPosts = "original"
  case replies
  case quotes
  case withMedia = "media"

  var displayName: String {
    switch self {
    case .all:
      return String(localized: "All Posts", comment: "Timeline filter option showing all post types.")
    case .originalPosts:
      return String(
        localized: "Original Posts",
        comment: "Timeline filter option showing only top-level original posts."
      )
    case .replies:
      return String(localized: "Replies", comment: "Timeline filter option showing only reply posts.")
    case .quotes:
      return String(localized: "Quote Posts", comment: "Timeline filter option showing only quote posts.")
    case .withMedia:
      return String(
        localized: "With Media",
        comment: "Timeline filter option showing only posts containing media attachments."
      )
    }
  }
}

#if DEBUG
  #Preview {
    let sampleRepository = RepositoryRecord(
      backupRecordID: UUID(),
      userDID: "did:plc:example",
      userHandle: "alice.bsky.social",
      originalCarSize: 1_024_000
    )

    return RepositoryTimelineView(repository: sampleRepository)
      .modelContainer(for: [RepositoryRecord.self, ParsedPost.self], inMemory: true)
  }
#endif
