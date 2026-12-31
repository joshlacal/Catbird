import OSLog
import SwiftUI

/// System log viewer for debugging and diagnostics.
struct SystemLogView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var logService: SystemLogService?
  @State private var error: Error?
  @State private var searchText = ""
  @State private var selectedSeverity: SystemLogSeverityFilter = .all
  @State private var catbirdLogsOnly = false
  @State private var showingClearConfirmation = false
  // periphery:ignore - selected by the log list and presented through the sheet binding.
  @State private var showingLogDetail: LogEntry?

  private var allEntries: [LogEntry] {
    logService?.logEntries ?? []
  }

  private var filteredEntries: [LogEntry] {
    let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return allEntries.filter { entry in
      guard selectedSeverity.matches(entry.level) else { return false }
      guard !trimmedQuery.isEmpty else { return true }
      return entry.message.localizedCaseInsensitiveContains(trimmedQuery)
        || entry.subsystem.localizedCaseInsensitiveContains(trimmedQuery)
        || entry.category.localizedCaseInsensitiveContains(trimmedQuery)
        || entry.level.displayName.localizedCaseInsensitiveContains(trimmedQuery)
    }
  }

  private var exportText: String {
    Self.formatExportText(for: filteredEntries)
  }

  var body: some View {
    Group {
      if let logService {
        LogConsoleBody(
          logService: logService,
          allEntries: allEntries,
          filteredEntries: filteredEntries,
          selectedSeverity: $selectedSeverity,
          showingLogDetail: $showingLogDetail,
          exportText: exportText,
          onSelectTimeRange: updateTimeRange
        )
      } else if let error {
        SystemLogErrorView(error: error, onRetry: initializeLogService)
      } else {
        SystemLogLoadingView()
      }
    }
    .background(theme.surface(.canvas))
    .navigationTitle("System Logs")
    .modifier(SystemLogInlineTitleModifier())
    .searchable(text: $searchText, prompt: "Search logs…")
    .toolbar {
      if logService != nil {
        ToolbarItem(placement: .primaryAction) {
          Menu {
            Button {
              Task { await logService?.loadRecentLogs() }
            } label: {
              Label("Refresh", systemImage: "arrow.clockwise")
            }

            Button {
              toggleCatbirdSubsystemFilter()
            } label: {
              Label(
                catbirdLogsOnly ? "Show All Subsystems" : "Catbird Logs Only",
                systemImage: catbirdLogsOnly ? "checkmark.circle.fill" : "line.3.horizontal.decrease.circle"
              )
            }

            ShareLink(item: exportText) {
              Label("Export Logs", systemImage: "square.and.arrow.up")
            }
            .disabled(filteredEntries.isEmpty)

            Divider()

            Button(role: .destructive) {
              showingClearConfirmation = true
            } label: {
              Label("Clear Logs", systemImage: "trash")
            }
            .disabled(allEntries.isEmpty)
          } label: {
            Image(systemName: "ellipsis.circle")
              .accessibilityLabel("More")
          }
        }
      }
    }
    .confirmationDialog(
      "Clear System Logs?",
      isPresented: $showingClearConfirmation,
      titleVisibility: .visible
    ) {
      Button("Clear Logs", role: .destructive) {
        logService?.clearLogs()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This clears the loaded log entries from this view. You can refresh to reload recent logs from the system.")
    }
    .sheet(item: $showingLogDetail) { logEntry in
      SystemLogDetailView(logEntry: logEntry)
    }
    .appDisplayScale(appState: appState)
    .task {
      await initializeLogService()
    }
  }

  private func initializeLogService() async {
    do {
      let service = try SystemLogService()
      await MainActor.run {
        self.logService = service
        self.error = nil
      }
      await service.loadRecentLogs()
    } catch {
      await MainActor.run {
        self.error = error
        self.logService = nil
      }
    }
  }

  private func updateTimeRange(_ range: LogTimeRange) {
    guard let logService else { return }
    var updated = logService.filterSettings
    updated.timeRange = range
    Task {
      await logService.updateFilter(updated)
    }
  }

  private func toggleCatbirdSubsystemFilter() {
    guard let logService else { return }
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      catbirdLogsOnly.toggle()
    }
    var updated = logService.filterSettings
    updated.subsystems = catbirdLogsOnly ? [OSLog.subsystem] : []
    Task {
      await logService.updateFilter(updated)
    }
  }

  private static func formatExportText(for entries: [LogEntry]) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .short
    formatter.timeStyle = .medium
    return entries.map { entry in
      let timestamp = formatter.string(from: entry.timestamp)
      return "[\(timestamp)] [\(entry.level.displayName)] [\(entry.category)] \(entry.message)"
    }.joined(separator: "\n")
  }
}

// MARK: - Console Body

private struct LogConsoleBody: View {
  let logService: SystemLogService
  let allEntries: [LogEntry]
  let filteredEntries: [LogEntry]
  @Binding var selectedSeverity: SystemLogSeverityFilter
  @Binding var showingLogDetail: LogEntry?
  let exportText: String
  let onSelectTimeRange: (LogTimeRange) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private func count(for filter: SystemLogSeverityFilter) -> Int {
    guard filter != .all else { return allEntries.count }
    return allEntries.reduce(0) { $0 + (filter.matches($1.level) ? 1 : 0) }
  }

  var body: some View {
    VStack(spacing: 0) {
      severityChipStrip
      CatbirdHairline()
      SystemLogStatusBarView(
        filteredCount: filteredEntries.count,
        isLoading: logService.isLoading,
        timeRange: logService.filterSettings.timeRange,
        exportText: exportText,
        onSelectTimeRange: onSelectTimeRange
      )
      CatbirdHairline()

      if filteredEntries.isEmpty {
        SystemLogEmptyStateView(isLoading: logService.isLoading)
      } else {
        List {
          ForEach(filteredEntries) { entry in
            SystemLogEntryRow(entry: entry) {
              showingLogDetail = entry
            }
            .listRowBackground(Color.clear)
          }

          if logService.isLoading {
            HStack {
              Spacer()
              ProgressView()
                .padding(Space.md)
              Spacer()
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
          }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
      }
    }
  }

  private var severityChipStrip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(SystemLogSeverityFilter.allCases) { filter in
          let itemCount = count(for: filter)
          CatbirdChip(
            title: Text(verbatim: "\(filter.title) (\(itemCount))"),
            isSelected: selectedSeverity == filter,
            size: .sm
          ) {
            Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
              selectedSeverity = filter
            }
          }
          .monospacedDigit()
          .accessibilityIdentifier("system-logs-filter-\(filter.rawValue)")
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.xs)
    }
  }
}

#if DEBUG
  #Preview {
    AsyncPreviewContent { _ in
      SystemLogView()
    }
  }
#endif
