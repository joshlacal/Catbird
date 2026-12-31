import OSLog
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

private let repositoryDetailLogger = Logger(subsystem: "blue.catbird", category: "RepositoryDetail")

// MARK: - Repository Detail View

/// Single-stack archival CAR folio hosting Overview, Timeline, Connections, Media, Search, and Diagnostics.
struct RepositoryDetailView: View {
  let repositoryID: UUID
  @Environment(\.modelContext) private var modelContext
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var repository: RepositoryRecord?
  @State private var selectedTab: DetailTab = .overview
  @State private var searchQuery = ""
  @State private var timelineScrollTarget: Date?
  @State private var isLoading = true
  @State private var errorMessage: String?
  @State private var isExportingAll = false
  @State private var exportedFileURL: URL?

  private var navigationTitleText: Text {
    if let repository {
      return Text(verbatim: RepositoryIdentifierFormat.displayHandle(repository.userHandle))
    }
    return Text("Repository", comment: "Fallback navigation title for the repository detail screen.")
  }

  private var searchPrompt: LocalizedStringKey {
    switch selectedTab {
    case .timeline:
      return "Search timeline…"
    case .connections:
      return "Search connections…"
    case .media:
      return "Search media references…"
    case .search:
      return "Search across all records…"
    case .overview, .diagnostics:
      return "Search archive…"
    }
  }

  var body: some View {
    NavigationStack {
      Group {
        if let repository {
          repositoryDetailContent(repository)
        } else if isLoading {
          loadingView
        } else {
          errorView
        }
      }
      .background(theme.surface(.canvas))
      .navigationTitle(navigationTitleText)
      .modifier(RepositoryInlineTitleDisplayModeModifier())
      .searchable(text: $searchQuery, prompt: searchPrompt)
      .onSubmit(of: .search) {
        if selectedTab.routesSearchToUniversalSearch {
          selectTab(.search)
        }
      }
      .onChange(of: searchQuery) { _, newValue in
        if !newValue.isEmpty, selectedTab.routesSearchToUniversalSearch {
          selectTab(.search)
        }
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") {
            dismiss()
          }
        }

        if let repository {
          ToolbarItemGroup(placement: .primaryAction) {
            Button {
              exportAllData(for: repository)
            } label: {
              Image(systemName: "square.and.arrow.up")
            }
            .disabled(isExportingAll)
            .accessibilityLabel(Text("Export All Data"))

            Menu {
              Button("Refresh Data", systemImage: "arrow.clockwise") {
                loadRepository()
              }

              Button("Export All Data", systemImage: "square.and.arrow.up") {
                exportAllData(for: repository)
              }
              .disabled(isExportingAll)

              Divider()

              Button("Archive Overview", systemImage: "doc.text") {
                selectTab(.overview)
              }

              Button("Run Diagnostics", systemImage: "stethoscope") {
                selectTab(.diagnostics)
              }
            } label: {
              Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel(Text("More Options"))
          }
        }
      }
    }
    .onAppear {
      loadRepository()
    }
    .fileExporter(
      isPresented: Binding(
        get: { exportedFileURL != nil },
        set: { if !$0 { exportedFileURL = nil } }
      ),
      document: exportedFileURL.map { RepositoryExportFileDocument(url: $0) },
      contentType: .json,
      defaultFilename: (repository?.userHandle ?? "repository") + "_export.json"
    ) { result in
      if case .failure(let error) = result {
        repositoryDetailLogger.error("Repository file export failed: \(error.localizedDescription)")
        errorMessage = UserFacingError.message(
          for: error,
          action: String(
            localized: "export repository data",
            comment: "Action phrase for error alert when exporting parsed repository data fails."
          )
        )
      }
      exportedFileURL = nil
    }
    .alert(
      "Repository Error",
      isPresented: Binding(
        get: { errorMessage != nil },
        set: { if !$0 { errorMessage = nil } }
      )
    ) {
      Button("OK") {
        errorMessage = nil
      }
    } message: {
      Text(errorMessage ?? "")
    }
  }

  private func selectTab(_ tab: DetailTab) {
    Motion.withAnimation(MotionIntent.instant, reduceMotion: reduceMotion) {
      selectedTab = tab
    }
  }

  // MARK: - Repository Detail Content

  @ViewBuilder
  private func repositoryDetailContent(_ repository: RepositoryRecord) -> some View {
    VStack(spacing: 0) {
      RepositoryProvenanceStrip(repository: repository)

      RepositorySectionRail(selectedTab: selectedTab) { tab in
        selectTab(tab)
      }

      tabContent(for: selectedTab, repository: repository)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  @ViewBuilder
  private func tabContent(for tab: DetailTab, repository: RepositoryRecord) -> some View {
    switch tab {
    case .overview:
      RepositoryOverviewView(
        repository: repository,
        onSelectTab: { targetTab in
          selectTab(targetTab)
        },
        onScrubToDate: { targetDate in
          timelineScrollTarget = targetDate
          selectTab(.timeline)
        }
      )
    case .timeline:
      RepositoryTimelineView(
        repository: repository,
        searchQuery: $searchQuery,
        scrollToDate: $timelineScrollTarget
      )
    case .connections:
      RepositoryConnectionsView(
        repository: repository,
        searchQuery: $searchQuery
      )
    case .media:
      RepositoryMediaGalleryView(
        repository: repository,
        searchQuery: $searchQuery
      )
    case .search:
      RepositoryUniversalSearchView(
        repository: repository,
        searchQuery: $searchQuery
      )
    case .diagnostics:
      RepositoryDiagnosticsView(repository: repository)
    }
  }

  // MARK: - Loading & Error Views

  private var loadingView: some View {
    VStack(spacing: Space.lg) {
      ProgressView()
        .progressViewStyle(CircularProgressViewStyle())

      Text("Loading Repository…")
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var errorView: some View {
    VStack(spacing: Space.xl) {
      Image(systemName: "exclamationmark.triangle")
        .appFont(AppTextRole.largeTitle)
        .foregroundStyle(CatbirdTone.warning.color(in: theme))

      Text("Repository Not Found")
        .appFont(AppTextRole.title2.weight(.semibold))
        .foregroundStyle(theme.text(.primary))

      Text("The requested repository could not be loaded. It may have been deleted or corrupted.")
        .appFont(AppTextRole.body)
        .multilineTextAlignment(.center)
        .foregroundStyle(theme.text(.secondary))

      Button("Retry") {
        loadRepository()
      }
      .buttonStyle(.catbird(.tonal))
    }
    .padding(Space.screenMargin)
    .catbirdMeasure(.prose)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - Repository Loading & Export

extension RepositoryDetailView {
  fileprivate func loadRepository() {
    isLoading = true
    errorMessage = nil

    do {
      let descriptor = FetchDescriptor<RepositoryRecord>(
        predicate: #Predicate { $0.id == repositoryID }
      )

      let repositories = try modelContext.fetch(descriptor)

      if let foundRepository = repositories.first {
        repository = foundRepository
      } else {
        errorMessage = String(
          localized: "Repository not found",
          comment: "Error shown when a parsed repository record cannot be found."
        )
      }
    } catch {
      repositoryDetailLogger.error("Failed to load repository record: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(
          localized: "load repository",
          comment: "Action phrase for error shown when loading a repository record fails."
        )
      )
    }

    isLoading = false
  }

  fileprivate func exportAllData(for repository: RepositoryRecord) {
    guard !isExportingAll else { return }
    isExportingAll = true
    let repoData = RepositoryData(from: repository)
    let viewModel = RepositoryBrowserViewModel(modelContext: modelContext)
    Task { @MainActor in
      defer { isExportingAll = false }
      do {
        exportedFileURL = try await viewModel.exportRepositoryData(repoData, format: .json)
      } catch {
        repositoryDetailLogger.error("Repository data export failed: \(error.localizedDescription)")
        errorMessage = UserFacingError.message(
          for: error,
          action: String(
            localized: "export repository data",
            comment: "Action phrase for error alert when exporting parsed repository data fails."
          )
        )
      }
    }
  }
}

private struct RepositoryExportFileDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.json, .data] }
  let url: URL

  init(url: URL) {
    self.url = url
  }

  init(configuration: ReadConfiguration) throws {
    throw CocoaError(.fileReadNoPermission)
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    try FileWrapper(url: url)
  }
}

// MARK: - Provenance Strip & Section Rail

private struct RepositoryProvenanceStrip: View {
  let repository: RepositoryRecord
  @Environment(\.catbirdTheme) private var theme

  private var confidenceText: String {
    repository.parsingConfidenceScore.formatted(.percent.precision(.fractionLength(1)))
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Space.xs) {
        Text(verbatim: RepositoryIdentifierFormat.truncatedDID(repository.userDID))
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)

        Text(verbatim: "·")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)

        Text(
          "Parsed \(repository.parsingAgeDescription)",
          comment: "Compact relative time showing when the repository backup was parsed."
        )
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
        .lineLimit(1)

        Text(verbatim: "·")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)

        Text(
          "\(confidenceText) confidence",
          comment: "Compact parsing confidence percentage in provenance strip."
        )
        .appFont(AppTextRole.caption.monospacedDigits())
        .foregroundStyle(theme.text(.secondary))
        .lineLimit(1)

        Spacer(minLength: 0)
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .catbirdMeasure(.prose)

      CatbirdHairline(extent: .fullWidth)
    }
    .background(theme.surface(.canvas))
  }
}

private struct RepositorySectionRail: View {
  let selectedTab: DetailTab
  let onSelect: (DetailTab) -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.xl) {
            ForEach(DetailTab.allCases, id: \.self) { tab in
              let isActive = tab == selectedTab
              Button {
                onSelect(tab)
              } label: {
                VStack(spacing: 0) {
                  Text(tab.displayName)
                    .appFont(
                      isActive
                        ? AppTextRole.footnote.weight(.semibold)
                        : AppTextRole.footnote.weight(.medium)
                    )
                    .foregroundStyle(isActive ? theme.accentText : theme.text(.secondary))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minHeight: ControlHeight.minHitTarget)

                  Rectangle()
                    .fill(isActive ? theme.accentChrome : Color.clear)
                    .frame(height: Space.hairline)
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .id(tab)
              .accessibilityAddTraits(isActive ? .isSelected : [])
            }
          }
          .padding(.horizontal, Space.screenMargin)
        }
        .onChange(of: selectedTab) { _, newTab in
          proxy.scrollTo(newTab, anchor: .center)
        }
      }

      CatbirdHairline(extent: .fullWidth)
    }
    .background(theme.surface(.canvas))
  }
}

// MARK: - Repository Overview View

private struct RepositoryOverviewView: View {
  let repository: RepositoryRecord
  let onSelectTab: (DetailTab) -> Void
  let onScrubToDate: (Date) -> Void

  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var recentPosts: [ParsedPost] = []
  @State private var scrubberPreviewStops: [OverviewScrubberStop] = []
  @State private var isLogsExpanded = false

  private var logLines: [String] {
    repository.parsingLogs
      .split(whereSeparator: \.isNewline)
      .map(String.init)
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xxl) {
        ArchiveCompositionStrip(
          postCount: repository.postCount,
          connectionCount: repository.connectionCount,
          mediaCount: repository.mediaCount,
          onSelectTab: onSelectTab
        )

        archiveProvenanceSection

        if !recentPosts.isEmpty {
          recentTimelineIndexSection
        }

        if !logLines.isEmpty {
          parsingLogsDrawer
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.xl)
      .catbirdMeasure(.prose)
    }
    .background(theme.surface(.canvas))
    .onAppear {
      loadRecentTimelinePreview()
    }
  }

  // MARK: - Archive Provenance Section

  private var archiveProvenanceSection: some View {
    VStack(alignment: .leading, spacing: 0) {
      RepositoryFolioSectionHeader(title: "Archive Provenance")

      RepositoryFolioRow(
        label: "Total Records",
        value: repository.totalRecordCount.formatted(.number)
      )

      RepositoryFolioRow(
        label: "Parsed Successfully",
        value: repository.successfullyParsedCount.formatted(.number)
      )

      RepositoryFolioRow(
        label: "Parse Errors",
        value: repository.failedParseCount.formatted(.number),
        valueTone: repository.failedParseCount > 0 ? .warning : nil
      )

      if repository.unknownRecordTypeCount > 0 {
        RepositoryFolioRow(
          label: "Unknown Types",
          value: repository.unknownRecordTypeCount.formatted(.number)
        )
      }

      RepositoryFolioRow(
        label: "Archive Size",
        value: ByteCountFormatter.string(fromByteCount: repository.originalCarSize, countStyle: .file),
        showsHairline: repository.repositoryCommit != nil || repository.repositoryLastModified != nil
      )

      if let commit = repository.repositoryCommit {
        RepositoryFolioRow(
          label: "Commit Hash",
          value: RepositoryIdentifierFormat.truncatedHash(commit),
          isMonospaced: true,
          showsHairline: repository.repositoryLastModified != nil
        )
      }

      if let lastModified = repository.repositoryLastModified {
        RepositoryFolioRow(
          label: "Last Modified",
          value: lastModified.formatted(date: .abbreviated, time: .omitted),
          showsHairline: false
        )
      }
    }
  }

  // MARK: - Recent Timeline Index Preview

  private var recentTimelineIndexSection: some View {
    VStack(alignment: .leading, spacing: 0) {
      RepositoryFolioSectionHeader(
        title: "Recent Timeline Index",
        trailingActionTitle: "View all"
      ) {
        onSelectTab(.timeline)
      }

      HStack(alignment: .top, spacing: 0) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(recentPosts.prefix(2).enumerated()), id: \.element.id) { index, post in
            Button {
              onScrubToDate(post.createdAt)
            } label: {
              VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                  Text(post.createdAt, format: .dateTime.month(.abbreviated).day())
                    .appFont(AppTextRole.caption.monospacedDigits())
                    .foregroundStyle(theme.text(.secondary))

                  Spacer(minLength: Space.sm)

                  Text(verbatim: RepositoryIdentifierFormat.truncatedRecordURI(recordKey: post.recordKey))
                    .appFont(AppTextRole.caption.monospaced())
                    .foregroundStyle(theme.text(.secondary))
                    .lineLimit(1)
                }

                Text(post.displayText)
                  .appFont(AppTextRole.subheadline)
                  .foregroundStyle(theme.text(.primary))
                  .lineLimit(2)
                  .multilineTextAlignment(.leading)
              }
              .padding(.vertical, Space.md)
              .padding(.trailing, Space.md)
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if index == 0 && recentPosts.count > 1 {
              CatbirdHairline(extent: .fullWidth)
                .padding(.trailing, Space.md)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if !scrubberPreviewStops.isEmpty {
          CatbirdHairline(axis: .vertical)

          VStack(alignment: .trailing, spacing: 0) {
            ForEach(scrubberPreviewStops) { stop in
              Button {
                onScrubToDate(stop.targetDate)
              } label: {
                Text(verbatim: stop.label)
                  .appFont(
                    stop.isYear
                      ? AppTextRole.caption2.weight(.semibold).monospacedDigits()
                      : AppTextRole.caption2
                  )
                  .foregroundStyle(stop.isYear ? theme.accentText : theme.text(.secondary))
                  .frame(
                    minWidth: ControlHeight.minHitTarget,
                    minHeight: ControlHeight.minHitTarget,
                    alignment: .trailing
                  )
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.leading, Space.xs)
        }
      }

      CatbirdHairline(extent: .fullWidth)
    }
  }

  // MARK: - Collapsible Parsing Logs Drawer

  private var parsingLogsDrawer: some View {
    VStack(alignment: .leading, spacing: 0) {
      CatbirdHairline(extent: .fullWidth)

      Button {
        Motion.withAnimation(MotionIntent.instant, reduceMotion: reduceMotion) {
          isLogsExpanded.toggle()
        }
      } label: {
        HStack(spacing: Space.sm) {
          HStack(spacing: Space.xs) {
            Text("Parsing Logs")
              .appFont(AppTextRole.footnote.weight(.medium))
              .foregroundStyle(theme.text(.primary))

            Text(
              "(\(logLines.count.formatted(.number)) entries)",
              comment: "Entry count shown next to collapsible Parsing Logs drawer."
            )
            .appFont(AppTextRole.footnote.monospacedDigits())
            .foregroundStyle(theme.text(.secondary))
          }

          Spacer(minLength: Space.sm)

          Image(systemName: "chevron.right")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.secondary))
            .rotationEffect(.degrees(isLogsExpanded ? 90 : 0))
            .catbirdAnimation(MotionIntent.instant, value: isLogsExpanded)
        }
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(isLogsExpanded ? Text("Expanded") : Text("Collapsed"))

      if isLogsExpanded {
        CatbirdHairline(extent: .fullWidth)

        VStack(alignment: .leading, spacing: Space.sm) {
          ForEach(Array(logLines.prefix(40).enumerated()), id: \.offset) { _, line in
            Text(verbatim: line)
              .appFont(AppTextRole.caption.monospaced())
              .foregroundStyle(theme.text(.secondary))
              .frame(maxWidth: .infinity, alignment: .leading)
          }

          if logLines.count > 40 {
            Text(
              "Showing first 40 of \(logLines.count.formatted(.number)) entries. Open Diagnostics for full log analysis.",
              comment: "Footer note when parsing logs are truncated in the overview drawer."
            )
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.tertiary))
          }
        }
        .padding(.vertical, Space.md)
      }

      CatbirdHairline(extent: .fullWidth)
    }
  }
}

// MARK: - Overview Data Loading

extension RepositoryOverviewView {
  fileprivate func loadRecentTimelinePreview() {
    let repoID = repository.id
    var descriptor = FetchDescriptor<ParsedPost>(
      predicate: #Predicate { $0.repositoryRecordID == repoID },
      sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
    )
    descriptor.fetchLimit = 200

    do {
      let posts = try modelContext.fetch(descriptor)
      recentPosts = Array(posts.prefix(2))
      scrubberPreviewStops = buildPreviewScrubberStops(from: posts)
    } catch {
      repositoryDetailLogger.error("Failed to load recent timeline preview: \(error.localizedDescription)")
    }
  }

  fileprivate func buildPreviewScrubberStops(from posts: [ParsedPost]) -> [OverviewScrubberStop] {
    guard let latestPost = posts.first else { return [] }
    let calendar = Calendar.current
    var stops: [OverviewScrubberStop] = []

    let latestYear = calendar.component(.year, from: latestPost.createdAt)
    stops.append(
      OverviewScrubberStop(
        id: "year-\(latestYear)",
        label: String(latestYear),
        targetDate: calendar.startOfDay(for: latestPost.createdAt),
        isYear: true
      )
    )

    var seenMonthKeys: Set<String> = []
    for post in posts {
      let components = calendar.dateComponents([.year, .month], from: post.createdAt)
      guard let year = components.year, let month = components.month else { continue }
      let key = "\(year)-\(month)"
      if seenMonthKeys.insert(key).inserted {
        let monthLabel = post.createdAt.formatted(.dateTime.month(.abbreviated))
        stops.append(
          OverviewScrubberStop(
            id: "month-\(key)",
            label: monthLabel,
            targetDate: calendar.startOfDay(for: post.createdAt),
            isYear: false
          )
        )
        if stops.count >= 4 {
          break
        }
      }
    }

    return stops
  }
}

private struct OverviewScrubberStop: Identifiable {
  let id: String
  let label: String
  let targetDate: Date
  let isYear: Bool
}

// MARK: - Responsive Archive Composition Strip

private struct ArchiveCompositionStrip: View {
  let postCount: Int
  let connectionCount: Int
  let mediaCount: Int
  let onSelectTab: (DetailTab) -> Void

  @Environment(\.catbirdTheme) private var theme

  private var total: Int {
    max(0, postCount) + max(0, connectionCount) + max(0, mediaCount)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      GeometryReader { geometry in
        let availableWidth = max(geometry.size.width, 0)
        HStack(spacing: Space.hairline) {
          if total > 0 {
            if postCount > 0 {
              Rectangle()
                .fill(theme.text(.primary))
                .frame(width: segmentWidth(count: postCount, totalWidth: availableWidth))
                .contentShape(Rectangle())
                .onTapGesture {
                  onSelectTab(.timeline)
                }
            }
            if connectionCount > 0 {
              Rectangle()
                .fill(theme.text(.secondary))
                .frame(width: segmentWidth(count: connectionCount, totalWidth: availableWidth))
                .contentShape(Rectangle())
                .onTapGesture {
                  onSelectTab(.connections)
                }
            }
            if mediaCount > 0 {
              Rectangle()
                .fill(theme.border(.prominent))
                .frame(width: segmentWidth(count: mediaCount, totalWidth: availableWidth))
                .contentShape(Rectangle())
                .onTapGesture {
                  onSelectTab(.media)
                }
            }
          } else {
            Rectangle()
              .fill(theme.surface(.card))
          }
        }
        .frame(width: availableWidth, height: Space.sm, alignment: .leading)
        .catbirdClip(.xs)
      }
      .frame(height: Space.sm)

      HStack(spacing: Space.sm) {
        ArchiveCompositionLegendButton(
          swatchColor: theme.text(.primary),
          title: "Posts",
          count: postCount
        ) {
          onSelectTab(.timeline)
        }

        Spacer(minLength: Space.xs)

        ArchiveCompositionLegendButton(
          swatchColor: theme.text(.secondary),
          title: "Connections",
          count: connectionCount
        ) {
          onSelectTab(.connections)
        }

        Spacer(minLength: Space.xs)

        ArchiveCompositionLegendButton(
          swatchColor: theme.border(.prominent),
          title: "Media",
          count: mediaCount
        ) {
          onSelectTab(.media)
        }
      }
    }
  }

  private func segmentWidth(count: Int, totalWidth: CGFloat) -> CGFloat {
    guard total > 0, count > 0, totalWidth > 0 else { return 0 }
    let activeSegments = [postCount, connectionCount, mediaCount].filter { $0 > 0 }.count
    let separatorAllowance = CGFloat(max(0, activeSegments - 1)) * Space.hairline
    let usableWidth = max(0, totalWidth - separatorAllowance)
    let ratio = CGFloat(count) / CGFloat(total)
    return max(Space.xs, usableWidth * ratio)
  }
}

private struct ArchiveCompositionLegendButton: View {
  let swatchColor: Color
  let title: LocalizedStringResource
  let count: Int
  let action: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.xs) {
        Rectangle()
          .fill(swatchColor)
          .frame(width: Space.sm, height: Space.sm)

        Text(title)
          .appFont(AppTextRole.caption.weight(.medium))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

        Text(count, format: .number)
          .appFont(AppTextRole.caption.monospacedDigits())
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

// MARK: - Supporting Types

enum DetailTab: String, CaseIterable {
  case overview
  case timeline
  case connections
  case media
  case search
  case diagnostics

  var routesSearchToUniversalSearch: Bool {
    self == .overview || self == .diagnostics
  }

  var displayName: String {
    switch self {
    case .overview:
      return String(localized: "Overview", comment: "Repository detail tab title for overview summary.")
    case .timeline:
      return String(localized: "Timeline", comment: "Repository detail tab title for chronological post timeline.")
    case .connections:
      return String(localized: "Connections", comment: "Repository detail tab title for social connections.")
    case .media:
      return String(localized: "Media", comment: "Repository detail tab title for media attachments.")
    case .search:
      return String(localized: "Search", comment: "Repository detail tab title for universal record search.")
    case .diagnostics:
      return String(localized: "Diagnostics", comment: "Repository detail tab title for parsing diagnostics.")
    }
  }
}

#if DEBUG
  #Preview {
    let sampleRepository = RepositoryRecord(
      backupRecordID: UUID(),
      userDID: "did:plc:z72i7hdynmk6r22z27h6tvur",
      userHandle: "alice.bsky.social",
      totalRecordCount: 1924,
      successfullyParsedCount: 1912,
      failedParseCount: 12,
      parsingStatus: .completed,
      parsingConfidenceScore: 0.994,
      parsingLogs: "app.bsky.feed.post: 1428 ok\napp.bsky.graph.follow: 312 ok",
      originalCarSize: 14_800_000,
      repositoryCommit: "3j6k8m2p9q1r5t8w7v4x",
      repositoryLastModified: Date(),
      postCount: 1428,
      connectionCount: 312,
      mediaCount: 184
    )

    return RepositoryDetailView(repositoryID: sampleRepository.id)
      .modelContainer(
        for: [RepositoryRecord.self, ParsedPost.self, ParsedConnection.self, ParsedMedia.self, ParsedProfile.self],
        inMemory: true
      )
  }
#endif
