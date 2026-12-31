import Foundation
import OSLog
import Petrel
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Timeline Browser

/// Chronological post history view with trailing year-and-month index scrubber.
struct RepositoryTimelineView: View {
  let repository: RepositoryRecord
  @Binding var searchQuery: String
  @Binding var scrollToDate: Date?

  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @State private var viewModel: TimelineViewModel
  @State private var selectedPost: ParsedPost?
  @State private var activeScrubberStopID: String?

  init(
    repository: RepositoryRecord,
    searchQuery: Binding<String> = .constant(""),
    scrollToDate: Binding<Date?> = .constant(nil)
  ) {
    self.repository = repository
    self._searchQuery = searchQuery
    self._scrollToDate = scrollToDate
    self._viewModel = State(wrappedValue: TimelineViewModel(repositoryID: repository.id))
  }

  var body: some View {
    VStack(spacing: 0) {
      timelineControlsBar
      CatbirdHairline(extent: .fullWidth)

      if viewModel.posts.isEmpty && !viewModel.isLoading {
        emptyTimelineView
      } else {
        timelineContentWithScrubber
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
      if let target = scrollToDate {
        viewModel.loadPosts(through: target)
        if viewModel.posts.isEmpty && !viewModel.isLoading {
          scrollToDate = nil
        }
      }
    }
    .onChange(of: searchQuery) { _, newValue in
      viewModel.searchQuery = newValue
    }
  }

  // MARK: - Inline Controls Bar

  private var timelineControlsBar: some View {
    HStack(spacing: Space.sm) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(PostTypeFilter.allCases, id: \.self) { filter in
            CatbirdChip(
              title: Text(filter.displayName),
              isSelected: viewModel.postTypeFilter == filter,
              size: .sm
            ) {
              viewModel.postTypeFilter = filter
            }
          }
        }
        .padding(.leading, Space.screenMargin)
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
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.accentText)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .padding(.trailing, Space.sm)
      .accessibilityLabel(Text("Timeline Filter and Sort Options"))
    }
    .padding(.vertical, Space.xs)
    .catbirdMeasure(.feed)
  }

  // MARK: - Timeline Content + Trailing Scrubber

  private var timelineContentWithScrubber: some View {
    ScrollViewReader { proxy in
      HStack(spacing: 0) {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            ForEach(viewModel.groupedPosts, id: \.date) { group in
              Section {
                ForEach(group.posts, id: \.id) { post in
                  TimelinePostRow(post: post) {
                    selectedPost = post
                  }
                  .onAppear {
                    if post.id == viewModel.posts.last?.id {
                      viewModel.loadMorePosts()
                    }
                  }

                  CatbirdHairline(extent: .contentInset())
                }
              } header: {
                TimelineDateHeader(date: group.date, count: group.posts.count)
              }
              .id(group.date)
            }

            if viewModel.isLoading {
              HStack(spacing: Space.sm) {
                ProgressView()
                  .progressViewStyle(CircularProgressViewStyle())
                Text("Loading posts…")
                  .appFont(AppTextRole.footnote)
                  .foregroundStyle(theme.text(.secondary))
              }
              .frame(maxWidth: .infinity)
              .padding(Space.lg)
            }
          }
          .catbirdMeasure(.feed)
        }
        .refreshable {
          viewModel.resetPagination()
          viewModel.loadPosts()
        }

        if !viewModel.scrubberStops.isEmpty {
          CatbirdHairline(axis: .vertical)

          TimelineScrubberRail(
            stops: viewModel.scrubberStops,
            activeStopID: $activeScrubberStopID
          ) { stop in
            proxy.scrollTo(stop.targetGroupDate, anchor: .top)
          }
        }
      }
      .onAppear {
        applyPendingScrollTarget(using: proxy)
      }
      .onChange(of: scrollToDate) { _, _ in
        applyPendingScrollTarget(using: proxy)
      }
    }
  }

  private func applyPendingScrollTarget(using proxy: ScrollViewProxy) {
    guard let target = scrollToDate else { return }
    let previousCount = viewModel.posts.count
    let matchedGroup = viewModel.resolveScrollTargetGroup(for: target)
    scrollToDate = nil

    guard let matchedGroup else { return }
    if viewModel.posts.count != previousCount {
      Task { @MainActor in
        proxy.scrollTo(matchedGroup.date, anchor: .top)
      }
    } else {
      proxy.scrollTo(matchedGroup.date, anchor: .top)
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
      VStack(spacing: Space.xl) {
        Image(systemName: "calendar.badge.exclamationmark")
          .appFont(AppTextRole.largeTitle)
          .foregroundStyle(theme.text(.secondary))

        Text("No Timeline Data")
          .appFont(AppTextRole.title2.weight(.semibold))
          .foregroundStyle(theme.text(.primary))

        Text(
          "No posts found in this repository's timeline. This could indicate parsing issues or an empty repository."
        )
        .appFont(AppTextRole.body)
        .multilineTextAlignment(.center)
        .foregroundStyle(theme.text(.secondary))

        Button("Retry Loading") {
          viewModel.loadPosts()
        }
        .buttonStyle(.catbird(.tonal))
      }
      .padding(Space.screenMargin)
      .catbirdMeasure(.prose)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

// MARK: - Chronological Scrubber Rail

struct TimelineScrubberRail: View {
  let stops: [TimelineScrubberStop]
  @Binding var activeStopID: String?
  let onSelectStop: (TimelineScrubberStop) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var scrollOffset: CGFloat = 0

  nonisolated static func stopIndex(
    forViewportY viewportY: CGFloat,
    scrollOffset: CGFloat,
    rowHeight: CGFloat,
    stopCount: Int
  ) -> Int? {
    guard stopCount > 0, rowHeight > 0 else { return nil }
    let contentY = viewportY + max(0, scrollOffset)
    let index = Int(floor(contentY / rowHeight))
    guard (0..<stopCount).contains(index) else { return nil }
    return index
  }

  var body: some View {
    ScrollView(.vertical, showsIndicators: false) {
      VStack(alignment: .trailing, spacing: 0) {
        ForEach(stops) { stop in
          let isActive = activeStopID == stop.id || (activeStopID == nil && stop.id == stops.first?.id)
          Button {
            activeStopID = stop.id
            onSelectStop(stop)
          } label: {
            Text(verbatim: stop.label)
              .appFont(
                stop.isYear
                  ? AppTextRole.caption2.weight(.semibold).monospacedDigits()
                  : AppTextRole.caption2
              )
              .foregroundStyle(isActive || stop.isYear ? theme.accentText : theme.text(.secondary))
              .lineLimit(1)
              .frame(minWidth: ControlHeight.minHitTarget, alignment: .trailing)
              .frame(height: ControlHeight.minHitTarget)
              .padding(.trailing, Space.sm)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(verbatim: stop.accessibilityLabel))
        }
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .onScrollGeometryChange(for: CGFloat.self) { geometry in
      geometry.contentOffset.y + geometry.contentInsets.top
    } action: { _, newOffset in
      scrollOffset = max(0, newOffset)
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 0)
        .onChanged { value in
          guard
            let index = Self.stopIndex(
              forViewportY: value.location.y,
              scrollOffset: scrollOffset,
              rowHeight: ControlHeight.minHitTarget,
              stopCount: stops.count
            )
          else { return }
          let stop = stops[index]
          if activeStopID != stop.id {
            activeStopID = stop.id
            onSelectStop(stop)
          }
        }
    )
    .frame(width: ControlHeight.minHitTarget + Space.sm)
    .background(theme.surface(.canvas))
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

  private var currentPage = 0
  private let pageSize = 100
  private var hasMorePosts = true

  init(repositoryID: UUID) {
    self.repositoryID = repositoryID
  }

  func setModelContext(_ context: ModelContext) {
    self.modelContext = context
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

    let groups = grouped.map { date, posts in
      TimelineGroup(
        date: date,
        posts: posts.sorted {
          sortOrder == .dateAscending ? $0.createdAt < $1.createdAt : $0.createdAt > $1.createdAt
        }
      )
    }

    return groups.sorted {
      sortOrder == .dateAscending ? $0.date < $1.date : $0.date > $1.date
    }
  }

  var scrubberStops: [TimelineScrubberStop] {
    let calendar = Calendar.current
    var stops: [TimelineScrubberStop] = []
    var seenYears: Set<Int> = []
    var seenYearMonths: Set<String> = []

    for group in groupedPosts {
      let components = calendar.dateComponents([.year, .month], from: group.date)
      guard let year = components.year, let month = components.month else { continue }

      if seenYears.insert(year).inserted {
        stops.append(
          TimelineScrubberStop(
            id: "year-\(year)",
            label: String(year),
            accessibilityLabel: String(year),
            targetGroupDate: group.date,
            isYear: true
          )
        )
      }

      let monthKey = "\(year)-\(month)"
      if seenYearMonths.insert(monthKey).inserted {
        let shortMonth = group.date.formatted(.dateTime.month(.abbreviated))
        let fullLabel = group.date.formatted(.dateTime.month(.wide).year())
        stops.append(
          TimelineScrubberStop(
            id: "month-\(monthKey)",
            label: shortMonth,
            accessibilityLabel: fullLabel,
            targetGroupDate: group.date,
            isYear: false
          )
        )
      }
    }

    return stops
  }

  func closestGroup(to targetDate: Date) -> TimelineGroup? {
    groupedPosts.min { lhs, rhs in
      abs(lhs.date.timeIntervalSince(targetDate)) < abs(rhs.date.timeIntervalSince(targetDate))
    }
  }

  func loadPosts(through targetDate: Date) {
    if posts.isEmpty && hasMorePosts {
      loadPosts()
    }

    let targetDay = Calendar.current.startOfDay(for: targetDate)
    while hasMorePosts && errorMessage == nil {
      guard let oldestLoaded = posts.last else { break }
      if Calendar.current.startOfDay(for: oldestLoaded.createdAt) <= targetDay {
        break
      }
      let countBefore = posts.count
      loadMorePosts()
      if posts.count <= countBefore {
        break
      }
    }
  }

  @discardableResult
  func resolveScrollTargetGroup(for targetDate: Date) -> TimelineGroup? {
    loadPosts(through: targetDate)
    return closestGroup(to: targetDate)
  }

  func loadPosts() {
    guard let modelContext else {
      logger.error("loadPosts called but modelContext is nil")
      errorMessage = String(
        localized: "ModelContext not available",
        comment: "Internal error when SwiftData model context is missing."
      )
      return
    }

    isLoading = true
    errorMessage = nil

    do {
      let repoDescriptor = FetchDescriptor<RepositoryRecord>(
        predicate: #Predicate { $0.id == repositoryID }
      )
      let repositories = try modelContext.fetch(repoDescriptor)

      guard !repositories.isEmpty else {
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
  let count: Int
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text(date, format: Date.FormatStyle(date: .abbreviated, time: .omitted))
          .appFont(AppTextRole.caption.weight(.semibold).monospacedDigits())
          .textCase(.uppercase)
          .foregroundStyle(theme.text(.secondary))

        Spacer(minLength: Space.sm)

        Text(count, format: .number)
          .appFont(AppTextRole.caption.monospacedDigits())
          .foregroundStyle(theme.text(.tertiary))
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)

      CatbirdHairline(extent: .fullWidth)
    }
    .background(theme.surface(.grouped))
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

          Text(verbatim: RepositoryIdentifierFormat.truncatedRecordURI(recordKey: post.recordKey))
            .appFont(AppTextRole.caption2.monospaced())
            .foregroundStyle(theme.text(.tertiary))
            .lineLimit(1)

          if !post.parseSuccessful {
            Image(systemName: "exclamationmark.triangle.fill")
              .appFont(AppTextRole.caption)
              .foregroundStyle(CatbirdTone.warning.color(in: theme))
          }
        }

        Text(post.displayText)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.leading)
          .lineLimit(5)

        if hasInlineMetadata {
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
              .foregroundStyle(theme.text(.secondary))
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
              .foregroundStyle(theme.text(.secondary))
            }

            Spacer(minLength: 0)

            Text(post.parseConfidence, format: .percent.precision(.fractionLength(0)))
              .appFont(AppTextRole.caption2.monospacedDigits())
              .foregroundStyle(theme.text(.tertiary))
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private var hasInlineMetadata: Bool {
    post.replyToRecordKey != nil
      || post.quotedRecordKey != nil
      || post.mediaAttachmentCount > 0
      || post.hasExternalLinks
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
          .foregroundStyle(theme.semantic(.success))
      } else {
        Image(systemName: "text.bubble")
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .appFont(AppTextRole.caption)
  }
}

// MARK: - Post Detail View

private struct PostDetailView: View {
  let post: ParsedPost
  let repository: RepositoryRecord
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  @State private var exportDocument: PostJSONExportDocument?
  @State private var showingExporter = false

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
          VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
              PostTypeIcon(post: post)

              Text(verbatim: post.postType)
                .appFont(AppTextRole.subheadline.weight(.semibold))
                .foregroundStyle(theme.text(.primary))

              Spacer()

              Text(post.createdAt, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                .appFont(AppTextRole.caption.monospacedDigits())
                .foregroundStyle(theme.text(.secondary))
            }

            Text(post.displayText)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .textSelection(.enabled)
              .padding(Space.lg)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(theme.surface(.card))
              .catbirdClip(.sm)
          }

          VStack(alignment: .leading, spacing: 0) {
            RepositoryFolioSectionHeader(title: "Record Metadata")

            RepositoryFolioRow(label: "Record Key", value: post.recordKey, isMonospaced: true)
            RepositoryFolioRow(label: "Record CID", value: post.recordCID, isMonospaced: true)
            RepositoryFolioRow(
              label: "Parse Confidence",
              value: post.parseConfidence.formatted(.percent.precision(.fractionLength(1)))
            )
            RepositoryFolioRow(
              label: "Media Attachments",
              value: post.mediaAttachmentCount.formatted(.number)
            )
            RepositoryFolioRow(
              label: "Parse Status",
              value: post.parseSuccessful
                ? String(localized: "Success", comment: "Record parse status when parsing succeeded.")
                : String(localized: "Failed", comment: "Record parse status when parsing failed."),
              valueTone: post.parseSuccessful ? .success : .danger,
              showsHairline: post.replyToRecordKey != nil || post.quotedRecordKey != nil
            )

            if let replyKey = post.replyToRecordKey {
              RepositoryFolioRow(
                label: "Reply To",
                value: replyKey,
                isMonospaced: true,
                showsHairline: post.quotedRecordKey != nil
              )
            }

            if let quoteKey = post.quotedRecordKey {
              RepositoryFolioRow(
                label: "Quoted Record",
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
        .padding(Space.screenMargin)
        .catbirdMeasure(.prose)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Post Record")
      .modifier(RepositoryInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") {
            dismiss()
          }
        }

        ToolbarItem(placement: .primaryAction) {
          Button {
            prepareJSONExport()
          } label: {
            Image(systemName: "square.and.arrow.up")
          }
          .accessibilityLabel(Text("Export Post JSON"))
        }
      }
      .fileExporter(
        isPresented: $showingExporter,
        document: exportDocument,
        contentType: .json,
        defaultFilename: "\(repository.userHandle)_post_\(post.recordKey).json"
      ) { _ in
        exportDocument = nil
      }
      .modifier(RepositoryRawDataSheet(rawCBORData: post.rawCBORData, extraSections: rawDataExtraSections))
    }
  }

  private func prepareJSONExport() {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    if let data = try? encoder.encode(ParsedPostExport(post)) {
      exportDocument = PostJSONExportDocument(data: data)
      showingExporter = true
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

struct TimelineGroup {
  let date: Date
  let posts: [ParsedPost]
}

struct TimelineScrubberStop: Identifiable {
  let id: String
  let label: String
  let accessibilityLabel: String
  let targetGroupDate: Date
  let isYear: Bool
}

enum TimelineSortOrder: String, CaseIterable {
  case dateAscending = "date_asc"
  case dateDescending = "date_desc"
  case confidence = "confidence"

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
  case all = "all"
  case originalPosts = "original"
  case replies = "replies"
  case quotes = "quotes"
  case withMedia = "media"

  var displayName: String {
    switch self {
    case .all:
      return String(localized: "All Posts", comment: "Timeline filter option showing all post types.")
    case .originalPosts:
      return String(localized: "Original", comment: "Timeline filter option showing only top-level original posts.")
    case .replies:
      return String(localized: "Replies", comment: "Timeline filter option showing only reply posts.")
    case .quotes:
      return String(localized: "Quotes", comment: "Timeline filter option showing only quote posts.")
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
