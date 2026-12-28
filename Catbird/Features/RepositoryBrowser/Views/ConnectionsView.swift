import Charts
import OSLog
import SwiftData
import SwiftUI

private let connectionsLogger = Logger(subsystem: "blue.catbird", category: "RepositoryConnections")

// MARK: - Connections Browser

/// Single-stack archival view for browsing social connections parsed from a CAR repository.
struct RepositoryConnectionsView: View {
  let repository: RepositoryRecord
  @Binding var searchQuery: String
  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @State private var viewModel: ConnectionsViewModel
  @State private var selectedConnection: ParsedConnection?
  @State private var showingAnalytics = false

  init(repository: RepositoryRecord, searchQuery: Binding<String> = .constant("")) {
    self.repository = repository
    self._searchQuery = searchQuery
    self._viewModel = State(initialValue: ConnectionsViewModel(repositoryID: repository.id))
  }

  var body: some View {
    VStack(spacing: 0) {
      filterControlsBar

      CatbirdHairline()

      if viewModel.connections.isEmpty && !viewModel.isLoading {
        emptyConnectionsView
      } else {
        connectionsContentView
      }
    }
    .background(theme.surface(.canvas))
    .sheet(isPresented: $showingAnalytics) {
      ConnectionsAnalyticsView(viewModel: viewModel)
    }
    .sheet(item: $selectedConnection) { connection in
      ConnectionDetailView(connection: connection, repository: repository)
    }
    .onAppear {
      viewModel.setModelContext(modelContext)
      viewModel.searchQuery = searchQuery
      if viewModel.connections.isEmpty {
        viewModel.loadConnections()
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
          ForEach(ConnectionTypeFilter.allCases, id: \.self) { filter in
            CatbirdChip(
              title: Text(verbatim: filter.displayName),
              isSelected: viewModel.connectionTypeFilter == filter,
              size: .sm
            ) {
              viewModel.connectionTypeFilter = filter
            }
          }
        }
        .padding(.leading, Space.screenMargin)
        .padding(.vertical, Space.xs)
      }

      Menu {
        Button("Refresh", systemImage: "arrow.clockwise") {
          viewModel.loadConnections()
        }

        Button("Analytics", systemImage: "chart.bar") {
          showingAnalytics = true
        }

        Picker("Sort Order", selection: $viewModel.sortOrder) {
          ForEach(ConnectionSortOrder.allCases, id: \.self) { order in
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
      .accessibilityLabel(Text("Sort and Analytics Options"))
      .padding(.trailing, Space.sm)
    }
  }

  // MARK: - Connections Content View

  private var connectionsContentView: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Space.xl) {
        if !viewModel.connectionsByType.isEmpty {
          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Connection Summary") {
              Button {
                showingAnalytics = true
              } label: {
                Text("Analytics")
                  .appFont(AppTextRole.caption2.weight(.semibold))
                  .foregroundStyle(theme.accentText)
                  .frame(minHeight: ControlHeight.minHitTarget)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }

            let sortedTypes = Array(viewModel.connectionsByType.keys.sorted())
            ForEach(Array(sortedTypes.enumerated()), id: \.element) { index, type in
              ArchivalKeyValueRow(
                label: LocalizedStringResource(stringLiteral: type.capitalized),
                value: (viewModel.connectionsByType[type] ?? 0).formatted(.number),
                showsHairline: index < sortedTypes.count - 1
              )
            }
          }
        }

        VStack(alignment: .leading, spacing: 0) {
          ArchivalSectionLabel("Connections") {
            Text(viewModel.filteredConnections.count, format: .number)
              .appFont(AppTextRole.caption2.monospacedDigits())
              .foregroundStyle(theme.text(.secondary))
          }

          if viewModel.filteredConnections.isEmpty && !viewModel.isLoading {
            ArchivalEmptyState(
              systemImage: "magnifyingglass",
              title: "No Matching Connections",
              message: "Try adjusting your search query or connection filter.",
              actionTitle: "Reset Filters"
            ) {
              viewModel.connectionTypeFilter = .all
              viewModel.showParseErrors = false
              searchQuery = ""
            }
          } else {
            ForEach(viewModel.filteredConnections, id: \.id) { connection in
              ConnectionRowView(connection: connection) {
                selectedConnection = connection
              }
              CatbirdHairline()
            }
          }
        }

        if viewModel.isLoading {
          HStack(spacing: Space.sm) {
            ProgressView()
              .progressViewStyle(.circular)
            Text("Loading connections…")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }
          .frame(maxWidth: .infinity)
          .padding(Space.lg)
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.lg)
      .catbirdMeasure(.feed)
    }
    .refreshable {
      viewModel.loadConnections()
    }
  }

  // MARK: - Empty Connections View

  private var emptyConnectionsView: some View {
    ArchivalEmptyState(
      systemImage: "person.2.badge.minus",
      title: "No Connection Data",
      message:
        "No social connections found in this repository. This could indicate parsing issues or no follow/follower records in the backup.",
      actionTitle: "Retry Loading",
      action: { viewModel.loadConnections() }
    )
  }
}

// MARK: - Connections ViewModel

@MainActor
@Observable
final class ConnectionsViewModel {
  private let repositoryID: UUID
  private var modelContext: ModelContext?

  var connections: [ParsedConnection] = []
  var isLoading = false
  var errorMessage: String?
  var searchQuery = ""
  var sortOrder: ConnectionSortOrder = .dateDescending
  var connectionTypeFilter: ConnectionTypeFilter = .all
  var showParseErrors = false

  init(repositoryID: UUID) {
    self.repositoryID = repositoryID
  }

  func setModelContext(_ context: ModelContext) {
    self.modelContext = context
  }

  var filteredConnections: [ParsedConnection] {
    var filtered = connections

    if !searchQuery.isEmpty {
      filtered = filtered.filter { connection in
        connection.targetUserDID.localizedCaseInsensitiveContains(searchQuery)
          || connection.recordKey.localizedCaseInsensitiveContains(searchQuery)
      }
    }

    switch connectionTypeFilter {
    case .all:
      break
    case .follows:
      filtered = filtered.filter { $0.connectionType == "follow" }
    case .blocks:
      filtered = filtered.filter { $0.connectionType == "block" }
    case .mutes:
      filtered = filtered.filter { $0.connectionType == "mute" }
    case .lists:
      filtered = filtered.filter { $0.connectionType.contains("list") }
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
    case .type:
      filtered.sort { $0.connectionType < $1.connectionType }
    }

    return filtered
  }

  var connectionsByType: [String: Int] {
    Dictionary(grouping: filteredConnections) { $0.connectionType }
      .mapValues { $0.count }
  }

  var connectionTimeline: [ConnectionTimelinePoint] {
    let calendar = Calendar.current
    let grouped = Dictionary(grouping: filteredConnections) { connection in
      calendar.startOfDay(for: connection.createdAt)
    }

    return grouped.map { date, dayConnections in
      ConnectionTimelinePoint(date: date, count: dayConnections.count)
    }.sorted { $0.date < $1.date }
  }

  func loadConnections() {
    guard let modelContext = modelContext else { return }

    isLoading = true
    errorMessage = nil

    do {
      let descriptor = FetchDescriptor<ParsedConnection>(
        predicate: #Predicate { $0.repositoryRecordID == repositoryID },
        sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
      )
      connections = try modelContext.fetch(descriptor)
    } catch {
      connectionsLogger.error("Failed to load repository connections: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(
          localized: "load connections",
          comment: "Action phrase for error shown when loading repository connections fails."
        )
      )
    }

    isLoading = false
  }
}

// MARK: - Supporting Views

private struct ConnectionsTimelineChart: View {
  let timeline: [ConnectionTimelinePoint]
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Chart {
      ForEach(timeline, id: \.date) { point in
        BarMark(
          x: .value("Date", point.date),
          y: .value("Connections", point.count)
        )
        .foregroundStyle(theme.accentChrome)
      }
    }
    .chartXAxis {
      AxisMarks(values: .stride(by: .month)) { _ in
        AxisGridLine()
        AxisTick()
        AxisValueLabel(format: .dateTime.month(.abbreviated))
      }
    }
    .chartYAxis {
      AxisMarks { _ in
        AxisGridLine()
        AxisTick()
        AxisValueLabel()
      }
    }
    .padding(Space.md)
  }
}

private struct ConnectionRowView: View {
  let connection: ParsedConnection
  let onTap: () -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: onTap) {
      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
          ConnectionTypeIcon(type: connection.connectionType)

          Text(verbatim: ArchivalIdentifierFormatter.truncatedDID(connection.targetUserDID))
            .appFont(AppTextRole.footnote.weight(.medium).monospaced())
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)

          Spacer(minLength: Space.sm)

          if !connection.parseSuccessful {
            Image(systemName: "exclamationmark.triangle.fill")
              .catbirdSymbol(.compact)
              .foregroundStyle(CatbirdTone.warning.color(in: theme))
          }

          Text(verbatim: connection.connectionType.capitalized)
            .appFont(AppTextRole.caption2.weight(.medium))
            .foregroundStyle(theme.text(.secondary))
        }

        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
          Text(connection.ageDescription)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))

          Spacer(minLength: Space.sm)

          Text(verbatim: ArchivalIdentifierFormatter.truncatedRecordURI(recordKey: connection.recordKey))
            .appFont(AppTextRole.caption2.monospaced())
            .foregroundStyle(theme.text(.secondary))
        }
      }
      .padding(.vertical, Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

private struct ConnectionTypeIcon: View {
  let type: String
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Group {
      switch type.lowercased() {
      case "follow":
        Image(systemName: "person.badge.plus.fill")
          .foregroundStyle(theme.accentText)
      case "block":
        Image(systemName: "person.badge.minus.fill")
          .foregroundStyle(CatbirdTone.danger.color(in: theme))
      case "mute":
        Image(systemName: "speaker.slash.fill")
          .foregroundStyle(CatbirdTone.warning.color(in: theme))
      default:
        Image(systemName: "person.2.fill")
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .catbirdSymbol(.compact)
  }
}

// MARK: - Connection Detail View

private struct ConnectionDetailView: View {
  let connection: ParsedConnection
  let repository: RepositoryRecord
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
              ConnectionTypeIcon(type: connection.connectionType)
              Text(verbatim: connection.connectionType.capitalized)
                .appFont(AppTextRole.title3.weight(.semibold))
                .foregroundStyle(theme.text(.primary))
              Spacer()
              RepositoryConfidenceBadge(confidence: connection.parseConfidence)
            }

            Text(connection.ageDescription)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }

          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Connection Information")
            ArchivalKeyValueRow(label: "Connection Type", value: connection.connectionType.capitalized)
            ArchivalKeyValueRow(label: "Target DID", value: connection.targetUserDID, isMonospaced: true)
            ArchivalKeyValueRow(label: "Record Key", value: connection.recordKey, isMonospaced: true)
            ArchivalKeyValueRow(
              label: "Confidence",
              value: connection.parseConfidence.formatted(.percent.precision(.fractionLength(1)))
            )
            ArchivalKeyValueRow(
              label: "Parse Status",
              value: connection.parseSuccessful
                ? String(localized: "Success", comment: "Record parse status when parsing succeeded.")
                : String(localized: "Failed", comment: "Record parse status when parsing failed."),
              tone: connection.parseSuccessful ? .success : .danger
            )
            ArchivalKeyValueRow(
              label: "Created",
              value: connection.createdAt.formatted(date: .abbreviated, time: .shortened),
              showsHairline: false
            )
          }

          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Technical Details")
            ArchivalKeyValueRow(label: "CID", value: connection.recordCID, isMonospaced: true)
            ArchivalKeyValueRow(
              label: "Data Size",
              value: ByteCountFormatter.string(
                fromByteCount: Int64(connection.rawCBORData.count),
                countStyle: .file
              ),
              showsHairline: false
            )
          }

          if !connection.parseSuccessful {
            CatbirdNotice(
              tone: .error,
              title: Text("Parse Error"),
              message: Text(
                connection.parseErrorMessage
                  ?? String(
                    localized: "Unknown parsing error",
                    comment: "Fallback message when a record failed to parse without a specific error message."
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
      .navigationTitle("Connection Detail")
      .modifier(ArchivalInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .automatic) {
          Button("Close") {
            dismiss()
          }
        }
      }
      .modifier(RepositoryRawDataSheet(rawCBORData: connection.rawCBORData))
    }
  }
}

// MARK: - Analytics View

private struct ConnectionsAnalyticsView: View {
  var viewModel: ConnectionsViewModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Summary")
            ArchivalKeyValueRow(
              label: "Total Connections",
              value: viewModel.connections.count.formatted(.number)
            )
            ArchivalKeyValueRow(
              label: "Connection Types",
              value: viewModel.connectionsByType.count.formatted(.number)
            )
            ArchivalKeyValueRow(
              label: "Parse Success",
              value: parseSuccessRate.formatted(.percent.precision(.fractionLength(1))),
              tone: .success
            )
            ArchivalKeyValueRow(
              label: "Avg Confidence",
              value: averageConfidence.formatted(.percent.precision(.fractionLength(1))),
              showsHairline: false
            )
          }

          if !viewModel.connectionTimeline.isEmpty {
            VStack(alignment: .leading, spacing: Space.md) {
              ArchivalSectionLabel("Connection Timeline")

              ConnectionsTimelineChart(timeline: viewModel.connectionTimeline)
                .frame(height: 240)
                .background(theme.surface(.card))
                .catbirdClip(.sm)
            }
          }

          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Connection Types")
            let sortedTypes = Array(viewModel.connectionsByType.keys.sorted())
            ForEach(Array(sortedTypes.enumerated()), id: \.element) { index, type in
              ArchivalKeyValueRow(
                label: LocalizedStringResource(stringLiteral: type.capitalized),
                value: (viewModel.connectionsByType[type] ?? 0).formatted(.number),
                showsHairline: index < sortedTypes.count - 1
              )
            }
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.lg)
        .catbirdMeasure(.feed)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Analytics")
      .modifier(ArchivalInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .automatic) {
          Button("Done") {
            dismiss()
          }
        }
      }
    }
  }

  private var parseSuccessRate: Double {
    guard !viewModel.connections.isEmpty else { return 0 }
    let successful = viewModel.connections.filter { $0.parseSuccessful }.count
    return Double(successful) / Double(viewModel.connections.count)
  }

  private var averageConfidence: Double {
    guard !viewModel.connections.isEmpty else { return 0 }
    let total = viewModel.connections.reduce(0) { $0 + $1.parseConfidence }
    return total / Double(viewModel.connections.count)
  }
}

// MARK: - Supporting Types

struct ConnectionTimelinePoint {
  let date: Date
  let count: Int
}

enum ConnectionTypeFilter: String, CaseIterable {
  case all
  case follows
  case blocks
  case mutes
  case lists

  var displayName: String {
    switch self {
    case .all:
      return String(localized: "All Types", comment: "Filter option showing all social connection types.")
    case .follows:
      return String(localized: "Follows", comment: "Filter option showing only follow records.")
    case .blocks:
      return String(localized: "Blocks", comment: "Filter option showing only block records.")
    case .mutes:
      return String(localized: "Mutes", comment: "Filter option showing only mute records.")
    case .lists:
      return String(localized: "Lists", comment: "Filter option showing only list records.")
    }
  }
}

enum ConnectionSortOrder: String, CaseIterable {
  case dateAscending = "date_asc"
  case dateDescending = "date_desc"
  case confidence
  case type

  var displayName: String {
    switch self {
    case .dateAscending:
      return String(localized: "Oldest First", comment: "Sort order option from oldest to newest.")
    case .dateDescending:
      return String(localized: "Newest First", comment: "Sort order option from newest to oldest.")
    case .confidence:
      return String(localized: "Parse Confidence", comment: "Sort order option by record parsing confidence score.")
    case .type:
      return String(localized: "Connection Type", comment: "Sort order option grouping by social connection type.")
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
      originalCarSize: 1_024_000
    )

    return RepositoryConnectionsView(repository: sampleRepository)
      .modelContainer(for: [RepositoryRecord.self, ParsedConnection.self], inMemory: true)
  }
#endif
