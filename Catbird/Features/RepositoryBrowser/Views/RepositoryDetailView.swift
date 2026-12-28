import OSLog
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

private let repositoryDetailLogger = Logger(subsystem: "blue.catbird", category: "RepositoryDetail")

// MARK: - Repository Detail View

/// Single-stack archival folio for browsing all aspects of a parsed ATProto CAR repository.
struct RepositoryDetailView: View {
  let repositoryID: UUID
  @Environment(\.modelContext) private var modelContext
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @State private var repository: RepositoryRecord?
  @State private var selectedTab: DetailTab = .overview
  @State private var searchQuery = ""
  @State private var targetTimelineMonthKey: String?
  @State private var isLoading = true
  @State private var errorMessage: String?
  @State private var isExportingAll = false
  @State private var exportedFileURL: URL?

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var navigationTitleText: Text {
    if let repository {
      return Text(verbatim: ArchivalIdentifierFormatter.displayHandle(repository.userHandle))
    }
    return Text("Repository", comment: "Fallback navigation title for the repository detail screen.")
  }

  private var searchPromptText: Text {
    switch selectedTab {
    case .overview, .search:
      return Text("Search archive…", comment: "Search prompt for searching across all repository records.")
    case .timeline:
      return Text("Search timeline…", comment: "Search prompt for filtering repository timeline posts.")
    case .connections:
      return Text("Search connections…", comment: "Search prompt for filtering repository connections.")
    case .media:
      return Text("Search media…", comment: "Search prompt for filtering media blob references.")
    case .diagnostics:
      return Text("Search archive…", comment: "Search prompt for searching across all repository records.")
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
      .modifier(ArchivalInlineTitleDisplayModeModifier())
      .searchable(text: $searchQuery, prompt: searchPromptText)
      .onSubmit(of: .search) {
        if selectedTab == .overview || selectedTab == .diagnostics {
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
          ToolbarItem(placement: .automatic) {
            Button {
              exportAllData(for: repository)
            } label: {
              Image(systemName: "square.and.arrow.up")
            }
            .disabled(isExportingAll)
            .accessibilityLabel(Text("Export All Data"))
          }

          ToolbarItem(placement: .automatic) {
            Menu {
              Button("Refresh Data", systemImage: "arrow.clockwise") {
                loadRepository()
              }

              Button("Export All Data", systemImage: "square.and.arrow.up") {
                exportAllData(for: repository)
              }
              .disabled(isExportingAll)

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

  // MARK: - Repository Detail Content

  @ViewBuilder
  private func repositoryDetailContent(_ repository: RepositoryRecord) -> some View {
    VStack(spacing: 0) {
      ArchivalProvenanceStrip(repository: repository)

      ArchivalSectionRail(selectedTab: $selectedTab, onSelect: selectTab)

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
        onSelectTab: { nextTab in
          selectTab(nextTab)
        },
        onJumpToTimelineMonth: { monthKey in
          targetTimelineMonthKey = monthKey
          selectTab(.timeline)
        }
      )
    case .timeline:
      RepositoryTimelineView(
        repository: repository,
        searchQuery: $searchQuery,
        targetMonthKey: $targetTimelineMonthKey
      )
    case .connections:
      RepositoryConnectionsView(repository: repository, searchQuery: $searchQuery)
    case .media:
      RepositoryMediaGalleryView(repository: repository, searchQuery: $searchQuery)
    case .search:
      RepositoryUniversalSearchView(repository: repository, searchQuery: $searchQuery)
    case .diagnostics:
      RepositoryDiagnosticsView(repository: repository)
    }
  }

  private func selectTab(_ tab: DetailTab) {
    Motion.withAnimation(MotionIntent.instant, reduceMotion: effectiveReduceMotion) {
      selectedTab = tab
    }
  }

  // MARK: - Loading & Error Views

  private var loadingView: some View {
    VStack(spacing: Space.lg) {
      ProgressView()
        .progressViewStyle(.circular)

      Text("Loading Repository…")
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var errorView: some View {
    ArchivalEmptyState(
      systemImage: "exclamationmark.triangle",
      title: "Repository Not Found",
      message: "The requested repository could not be loaded. It may have been deleted or corrupted.",
      actionTitle: "Retry",
      action: loadRepository
    )
  }

  // MARK: - Repository Loading & Export

  private func loadRepository() {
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

  private func exportAllData(for repository: RepositoryRecord) {
    guard !isExportingAll else { return }
    isExportingAll = true
    let repoData = RepositoryData(from: repository)
    let exportViewModel = RepositoryBrowserViewModel(modelContext: modelContext)
    Task { @MainActor in
      defer { isExportingAll = false }
      do {
        exportedFileURL = try await exportViewModel.exportRepositoryData(repoData, format: .json)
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

private struct ArchivalProvenanceStrip: View {
  let repository: RepositoryRecord
  @Environment(\.catbirdTheme) private var theme

  private var confidenceText: String {
    repository.parsingConfidenceScore.formatted(.percent.precision(.fractionLength(1)))
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Space.xs) {
        Text(verbatim: ArchivalIdentifierFormatter.truncatedDID(repository.userDID))
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.secondary))

        Text(verbatim: "·")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)

        Text(
          "Parsed \(repository.parsingAgeDescription)",
          comment: "Compact relative time label showing when the repository backup was parsed."
        )
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))

        Text(verbatim: "·")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)

        Text(
          "\(confidenceText) confidence",
          comment: "Parse confidence percentage in provenance strip."
        )
        .appFont(AppTextRole.caption.monospacedDigits())
        .foregroundStyle(theme.text(.secondary))

        Spacer(minLength: 0)
      }
      .lineLimit(1)
      .padding(.horizontal, Space.screenMargin)
      .padding(.bottom, Space.sm)
      .padding(.top, Space.hairline)
      .catbirdMeasure(.feed)

      CatbirdHairline()
    }
    .background(theme.surface(.canvas))
  }
}

private struct ArchivalSectionRail: View {
  @Binding var selectedTab: DetailTab
  let onSelect: (DetailTab) -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.xl) {
            ForEach(DetailTab.allCases, id: \.self) { tab in
              sectionTabButton(for: tab)
                .id(tab)
            }
          }
          .padding(.horizontal, Space.screenMargin)
        }
        .onChange(of: selectedTab) { _, newTab in
          proxy.scrollTo(newTab, anchor: .center)
        }
      }
      .catbirdMeasure(.feed)

      CatbirdHairline()
    }
    .background(theme.surface(.canvas))
  }

  private func sectionTabButton(for tab: DetailTab) -> some View {
    let isActive = selectedTab == tab
    return Button {
      onSelect(tab)
    } label: {
      VStack(spacing: 0) {
        Text(tab.displayName)
          .appFont(AppTextRole.footnote.weight(isActive ? .semibold : .medium))
          .foregroundStyle(isActive ? theme.accentText : theme.text(.secondary))
          .fixedSize(horizontal: true, vertical: false)
          .frame(minHeight: ControlHeight.minHitTarget - Space.hairline)

        Rectangle()
          .fill(isActive ? theme.accentChrome : Color.clear)
          .frame(height: Space.hairline)
      }
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isActive ? [.isSelected] : [])
  }
}

// MARK: - Repository Overview View

private struct RepositoryOverviewView: View {
  let repository: RepositoryRecord
  let onSelectTab: (DetailTab) -> Void
  let onJumpToTimelineMonth: (String?) -> Void

  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  @State private var recentPosts: [ParsedPost] = []
  @State private var scrubberStops: [OverviewScrubberStop] = []
  @State private var isLoadingPreview = true
  @State private var isLogsExpanded = false

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var parsingLogEntries: [String] {
    repository.parsingLogs
      .split(whereSeparator: \.isNewline)
      .map { String($0).trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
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

        provenanceSection

        recentTimelineSection

        if !parsingLogEntries.isEmpty {
          parsingLogsDrawer
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.xxl)
      .catbirdMeasure(.feed)
    }
    .background(theme.surface(.canvas))
    .onAppear {
      loadOverviewPreview()
    }
  }

  // MARK: - Archive Provenance Section

  private var provenanceSection: some View {
    VStack(alignment: .leading, spacing: 0) {
      ArchivalSectionLabel("Archive Provenance")

      ArchivalKeyValueRow(
        label: "Total Records",
        value: repository.totalRecordCount.formatted(.number)
      )

      ArchivalKeyValueRow(
        label: "Parsed Successfully",
        value: repository.successfullyParsedCount.formatted(.number)
      )

      ArchivalKeyValueRow(
        label: "Parse Errors",
        value: repository.failedParseCount.formatted(.number)
      )

      if repository.unknownRecordTypeCount > 0 {
        ArchivalKeyValueRow(
          label: "Unknown Types",
          value: repository.unknownRecordTypeCount.formatted(.number)
        )
      }

      ArchivalKeyValueRow(
        label: "Archive Size",
        value: ByteCountFormatter.string(fromByteCount: repository.originalCarSize, countStyle: .file)
      )

      if let commit = repository.repositoryCommit, !commit.isEmpty {
        ArchivalKeyValueRow(
          label: "Commit Hash",
          value: ArchivalIdentifierFormatter.truncatedHash(commit),
          isMonospaced: true
        )
      }

      if let lastModified = repository.repositoryLastModified {
        ArchivalKeyValueRow(
          label: "Last Modified",
          value: lastModified.formatted(date: .abbreviated, time: .omitted)
        )
      }
    }
  }

  // MARK: - Recent Timeline Index Section

  private var recentTimelineSection: some View {
    VStack(alignment: .leading, spacing: 0) {
      ArchivalSectionLabel("Recent Timeline Index") {
        Button {
          onSelectTab(.timeline)
        } label: {
          Text("View all")
            .appFont(AppTextRole.footnote.weight(.medium))
            .foregroundStyle(theme.accentText)
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }

      if isLoadingPreview {
        HStack(spacing: Space.sm) {
          ProgressView()
            .controlSize(.small)
          Text("Loading detailed statistics…")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        .padding(.vertical, Space.lg)
        CatbirdHairline()
      } else if recentPosts.isEmpty {
        Text("No chronological posts indexed yet.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .padding(.vertical, Space.lg)
        CatbirdHairline()
      } else {
        HStack(alignment: .top, spacing: 0) {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(recentPosts.enumerated()), id: \.element.id) { index, post in
              Button {
                onSelectTab(.timeline)
              } label: {
                VStack(alignment: .leading, spacing: Space.xs) {
                  HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    Text(post.createdAt.formatted(.dateTime.month(.abbreviated).day()))
                      .appFont(AppTextRole.caption2.monospacedDigits())
                      .foregroundStyle(theme.text(.secondary))

                    Spacer(minLength: Space.sm)

                    Text(verbatim: ArchivalIdentifierFormatter.truncatedRecordURI(recordKey: post.recordKey))
                      .appFont(AppTextRole.caption2.monospaced())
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

              if index < recentPosts.count - 1 {
                CatbirdHairline()
                  .padding(.trailing, Space.md)
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)

          if !scrubberStops.isEmpty {
            CatbirdHairline(axis: .vertical)

            VStack(alignment: .trailing, spacing: Space.xs) {
              ForEach(scrubberStops) { stop in
                Button {
                  onJumpToTimelineMonth(stop.monthKey)
                } label: {
                  Text(verbatim: stop.label)
                    .appFont(AppTextRole.caption2.weight(stop.isYear ? .semibold : .regular).monospacedDigits())
                    .foregroundStyle(stop.isYear ? theme.accentText : theme.text(.secondary))
                    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget, alignment: .trailing)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
              }
            }
            .padding(.leading, Space.xs)
          }
        }

        CatbirdHairline()
      }
    }
  }

  // MARK: - Collapsible Parsing Logs Drawer

  private var parsingLogsDrawer: some View {
    VStack(alignment: .leading, spacing: 0) {
      CatbirdHairline()

      Button {
        Motion.withAnimation(MotionIntent.instant, reduceMotion: effectiveReduceMotion) {
          isLogsExpanded.toggle()
        }
      } label: {
        HStack(spacing: Space.sm) {
          HStack(spacing: Space.xs) {
            Text("Parsing Logs")
              .appFont(AppTextRole.footnote.weight(.medium))
              .foregroundStyle(theme.text(.primary))

            Text("(\(parsingLogEntries.count) entries)")
              .appFont(AppTextRole.footnote.monospacedDigits())
              .foregroundStyle(theme.text(.secondary))
          }

          Spacer(minLength: Space.sm)

          Image(systemName: isLogsExpanded ? "chevron.down" : "chevron.right")
            .catbirdSymbol(.inline)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(.isButton)

      if isLogsExpanded {
        CatbirdHairline()

        VStack(alignment: .leading, spacing: Space.sm) {
          ForEach(Array(parsingLogEntries.prefix(40).enumerated()), id: \.offset) { _, line in
            Text(verbatim: line)
              .appFont(AppTextRole.caption2.monospaced())
              .foregroundStyle(theme.text(.secondary))
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .padding(.vertical, Space.md)
      }

      CatbirdHairline()
    }
  }

  // MARK: - Preview Loading

  private func loadOverviewPreview() {
    isLoadingPreview = true
    let repoID = repository.id
    do {
      var descriptor = FetchDescriptor<ParsedPost>(
        predicate: #Predicate { $0.repositoryRecordID == repoID },
        sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
      )
      descriptor.fetchLimit = 200
      let posts = try modelContext.fetch(descriptor)
      recentPosts = Array(posts.prefix(2))
      scrubberStops = buildScrubberStops(from: posts)
    } catch {
      repositoryDetailLogger.error("Failed to load overview timeline preview: \(error.localizedDescription)")
      recentPosts = []
      scrubberStops = []
    }
    isLoadingPreview = false
  }

  private func buildScrubberStops(from posts: [ParsedPost]) -> [OverviewScrubberStop] {
    guard !posts.isEmpty else { return [] }
    let calendar = Calendar.current
    var seenKeys: Set<String> = []
    var stops: [OverviewScrubberStop] = []

    if let firstDate = posts.first?.createdAt {
      let year = calendar.component(.year, from: firstDate)
      let month = calendar.component(.month, from: firstDate)
      stops.append(
        OverviewScrubberStop(
          id: "year-\(year)",
          label: String(year),
          monthKey: String(format: "%04d-%02d", year, month),
          isYear: true
        )
      )
    }

    for post in posts {
      let year = calendar.component(.year, from: post.createdAt)
      let month = calendar.component(.month, from: post.createdAt)
      let key = String(format: "%04d-%02d", year, month)
      if seenKeys.insert(key).inserted {
        let monthLabel = post.createdAt.formatted(.dateTime.month(.abbreviated))
        stops.append(
          OverviewScrubberStop(
            id: key,
            label: monthLabel,
            monthKey: key,
            isYear: false
          )
        )
      }
      if stops.count >= 4 {
        break
      }
    }

    return stops
  }
}

// MARK: - Proportional Archive Composition Strip

private struct ArchiveCompositionStrip: View {
  let postCount: Int
  let connectionCount: Int
  let mediaCount: Int
  let onSelectTab: (DetailTab) -> Void
  @Environment(\.catbirdTheme) private var theme

  private var totalCount: Int {
    max(postCount + connectionCount + mediaCount, 0)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      GeometryReader { geometry in
        HStack(spacing: Space.hairline) {
          if totalCount > 0 {
            if postCount > 0 {
              Rectangle()
                .fill(theme.text(.primary))
                .frame(width: segmentWidth(count: postCount, totalWidth: geometry.size.width))
            }
            if connectionCount > 0 {
              Rectangle()
                .fill(theme.text(.secondary))
                .frame(width: segmentWidth(count: connectionCount, totalWidth: geometry.size.width))
            }
            if mediaCount > 0 {
              Rectangle()
                .fill(theme.border(.prominent))
                .frame(width: segmentWidth(count: mediaCount, totalWidth: geometry.size.width))
            }
          } else {
            Rectangle()
              .fill(theme.surface(.card))
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(theme.surface(.card))
        .catbirdClip(.xs)
      }
      .frame(height: Space.sm)

      HStack(spacing: Space.sm) {
        compositionButton(
          label: "Posts",
          count: postCount,
          swatchColor: theme.text(.primary),
          targetTab: .timeline
        )

        Spacer(minLength: Space.xs)

        compositionButton(
          label: "Connections",
          count: connectionCount,
          swatchColor: theme.text(.secondary),
          targetTab: .connections
        )

        Spacer(minLength: Space.xs)

        compositionButton(
          label: "Media",
          count: mediaCount,
          swatchColor: theme.border(.prominent),
          targetTab: .media
        )
      }
    }
  }

  private func segmentWidth(count: Int, totalWidth: CGFloat) -> CGFloat {
    guard totalCount > 0, count > 0, totalWidth > 0 else { return 0 }
    let ratio = CGFloat(count) / CGFloat(totalCount)
    let rawWidth = ratio * totalWidth
    return rawWidth.isFinite && rawWidth > 0 ? rawWidth : 0
  }

  private func compositionButton(
    label: LocalizedStringResource,
    count: Int,
    swatchColor: Color,
    targetTab: DetailTab
  ) -> some View {
    Button {
      onSelectTab(targetTab)
    } label: {
      HStack(spacing: Space.xs) {
        Rectangle()
          .fill(swatchColor)
          .frame(width: Space.sm, height: Space.sm)
          .accessibilityHidden(true)

        Text(label)
          .appFont(AppTextRole.caption2.weight(.medium))
          .foregroundStyle(theme.text(.primary))

        Text(count, format: .number)
          .appFont(AppTextRole.caption2.monospacedDigits())
          .foregroundStyle(theme.text(.secondary))
      }
      .lineLimit(1)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

// MARK: - Supporting Types

private struct OverviewScrubberStop: Identifiable {
  let id: String
  let label: String
  let monthKey: String
  let isYear: Bool
}

private enum DetailTab: String, CaseIterable {
  case overview
  case timeline
  case connections
  case media
  case search
  case diagnostics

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
    userDID: "did:plc:z72i7hdynmk6r22z27h6tvur4k9m",
    userHandle: "alice.bsky.social",
    originalCarSize: 14_800_000
  )

  return RepositoryDetailView(repositoryID: sampleRepository.id)
    .modelContainer(
      for: [RepositoryRecord.self, ParsedPost.self, ParsedConnection.self, ParsedMedia.self, ParsedProfile.self],
      inMemory: true
    )
}
#endif
