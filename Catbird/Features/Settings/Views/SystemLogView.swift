import SwiftUI
import OSLog

/// System log viewer for debugging and diagnostics
struct SystemLogView: View {
  @Environment(AppState.self) private var appState
  
  @State private var logService: SystemLogService?
  @State private var error: Error?
  @State private var showingFilters = false
  // periphery:ignore - selected by the log list and presented through the sheet binding.
  @State private var showingLogDetail: LogEntry?
  @State private var showingExportSheet = false
  @State private var exportText = ""
  
  var body: some View {
    // The sheet is built when it opens, and what `body` doesn’t read itself would be out of date there.
    let export = LogExportView(exportText: exportText)
    Group {
      if let logService = logService {
        LogContentView(
          logService: logService,
          showingFilters: $showingFilters,
          showingLogDetail: $showingLogDetail,
          showingExportSheet: $showingExportSheet,
          exportText: $exportText
        )
      } else if let error = error {
        ErrorView(error: error, onRetry: initializeLogService)
      } else {
        SystemLogLoadingView()
      }
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle("System Logs")
    .modifier(SystemLogInlineTitleModifier())
    .toolbar {
      if logService != nil {
        ToolbarItem(placement: .primaryAction) {
          Menu {
            Button {
              Task {
                await logService?.loadRecentLogs()
              }
            } label: {
              Label("Refresh", systemImage: "arrow.clockwise")
            }
            
            Button {
              showingFilters = true
            } label: {
              Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
            }
            
            Button {
              logService?.clearLogs()
            } label: {
              Label("Clear", systemImage: "trash")
            }
            
            Button {
              exportText = logService?.exportLogsAsText() ?? ""
              showingExportSheet = true
            } label: {
              Label("Export", systemImage: "square.and.arrow.up")
            }
          } label: {
            Image(systemName: "ellipsis.circle")
              .accessibilityLabel("More")
          }
        }
      }
    }
    .sheet(isPresented: $showingFilters) {
      if let logService = logService {
        LogFilterView(logService: logService)
      }
    }
    .sheet(item: $showingLogDetail) { logEntry in
      LogDetailView(logEntry: logEntry)
    }
    .sheet(isPresented: $showingExportSheet) {
      export
    }
    .appDisplayScale(appState: appState)
    .contrastAwareBackground(appState: appState, defaultColor: Color.systemBackground)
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
}

// MARK: - Log Content View

private struct LogContentView: View {
  @Bindable var logService: SystemLogService
  @Binding var showingFilters: Bool
  @Binding var showingLogDetail: LogEntry?
  @Binding var showingExportSheet: Bool
  @Binding var exportText: String
  @Environment(\.catbirdTheme) private var theme
  
  var body: some View {
    VStack(spacing: 0) {
      // Status bar with entry count and filters
      StatusBarView(logService: logService)
      
      // Log entries list
      if logService.logEntries.isEmpty {
        EmptyStateView(isLoading: logService.isLoading)
      } else {
        LogListView(
          entries: logService.logEntries,
          isLoading: logService.isLoading,
          showingLogDetail: $showingLogDetail
        )
      }
    }
    .background(theme.surface(.canvas))
  }
}

// MARK: - Status Bar

private struct StatusBarView: View {
  let logService: SystemLogService
  
  var body: some View {
    HStack {
      Text("\(logService.logEntries.count) entries", comment: "Count of system log entries shown in the status bar.")
        .appCaption()
        .foregroundStyle(.secondary)
      
      if !logService.filterSettings.searchText.isEmpty {
        Text("• Search applied")
          .appCaption()
          .foregroundStyle(Color.accentColor)
      }
      
      Spacer()
      
      if logService.isLoading {
        ProgressView()
          .scaleEffect(0.8)
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.sm)
  }
}

// MARK: - Empty State

private struct EmptyStateView: View {
  let isLoading: Bool
  
  var body: some View {
    VStack(spacing: 16) {
      if isLoading {
        ProgressView("Loading logs…")
          .progressViewStyle(CircularProgressViewStyle())
      } else {
        Image(systemName: "doc.text.magnifyingglass")
          .appFont(size: 48)
          .foregroundStyle(.secondary)
        
        Text("No Log Entries")
          .appHeadline()
          .foregroundStyle(.secondary)
        
        Text("Nothing matches the current filters. Change the filters or refresh to look again.")
          .appBody()
          .foregroundStyle(.tertiary)
          .multilineTextAlignment(.center)
      }
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - Log List

private struct LogListView: View {
  @Environment(\.catbirdTheme) private var theme
  let entries: [LogEntry]
  let isLoading: Bool
  @Binding var showingLogDetail: LogEntry?
  
  var body: some View {
    List {
      ForEach(entries) { entry in
        LogEntryRow(entry: entry) {
          showingLogDetail = entry
        }
        .listRowBackground(Color.clear)
      }
      
      if isLoading {
        HStack {
          Spacer()
          ProgressView()
            .padding()
          Spacer()
        }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .background(theme.surface(.canvas))
  }
}

// MARK: - Log Entry Row

private struct LogEntryRow: View {
  let entry: LogEntry
  let onTap: () -> Void
  
  var body: some View {
    Button(action: onTap) {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          // Log level indicator
          Image(systemName: entry.level.systemImage)
            .foregroundStyle(entry.level.color)
            .appFont(AppTextRole.caption)
          
          Text(entry.level.displayName)
            .appCaption()
            .foregroundStyle(entry.level.color)
          
          Spacer()
          
          Text(entry.formattedTimestamp)
            .appCaption()
            .foregroundStyle(.secondary)
        }
        
        Text(entry.message)
          .appBody()
          .lineLimit(3)
          .multilineTextAlignment(.leading)
        
        HStack {
          Text(entry.subsystem)
            .appCaption()
            .foregroundStyle(.secondary)
          
          Text(verbatim: "•")
            .appCaption()
            .foregroundStyle(.secondary)
          
          Text(entry.category)
            .appCaption()
            .foregroundStyle(.secondary)
        }
      }
      .padding(.vertical, 4)
    }
    .buttonStyle(PlainButtonStyle())
  }
}

// MARK: - Error View

private struct ErrorView: View {
  let error: Error
  let onRetry: () async -> Void
  
  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: "exclamationmark.triangle")
        .appFont(size: 48)
        .foregroundStyle(.orange)
      
      Text("Couldn’t Load Logs")
        .appHeadline()
      
      Text(
        UserFacingError.message(
          for: error,
          action: String(localized: "load system logs", comment: "Action phrase when loading system logs fails")
        ) ?? String(localized: "Couldn’t load system logs. Try again.", comment: "Fallback error when loading system logs fails")
      )
        .appBody()
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      
      Button("Retry") {
        Task {
          await onRetry()
        }
      }
      .buttonStyle(.catbird(.primary))
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - Loading View

private struct SystemLogLoadingView: View {
  var body: some View {
    VStack(spacing: 16) {
      ProgressView()
        .scaleEffect(1.2)
      
      Text("Loading logs…")
        .appBody()
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - Log Filter View

private struct LogFilterView: SettingsFormContent {
  @Environment(\.dismiss) private var dismiss
  @Bindable var logService: SystemLogService
  @State private var filterSettings: LogFilterSettings
  
  init(logService: SystemLogService) {
    self.logService = logService
    self._filterSettings = State(initialValue: logService.filterSettings)
  }
  
  var body: some View {
    NavigationStack {
      Form {
        Section("Log Levels") {
          ForEach(LogLevel.allCases, id: \.self) { level in
            Toggle(isOn: Binding(
              get: { filterSettings.logLevels.contains(level) },
              set: { isSelected in
                if isSelected {
                  filterSettings.logLevels.insert(level)
                } else {
                  filterSettings.logLevels.remove(level)
                }
              }
            )) {
              HStack {
                Image(systemName: level.systemImage)
                  .foregroundStyle(level.color)
                Text(level.displayName)
              }
            }
          }
        }
        
        Section("Time Range") {
          Picker("Time Range", selection: $filterSettings.timeRange) {
            ForEach(LogTimeRange.allCases, id: \.self) { range in
              Text(range.displayName).tag(range)
            }
          }
          .modifier(SystemLogWheelPickerModifier())
        }
        
        Section("Search") {
          TextField("Search message text", text: $filterSettings.searchText)
        }
        
        Section("Subsystems") {
          Toggle("Show only Catbird logs", isOn: Binding(
            get: { filterSettings.subsystems.contains(OSLog.subsystem) },
            set: { isSelected in
              if isSelected {
                filterSettings.subsystems = [OSLog.subsystem]
              } else {
                filterSettings.subsystems = []
              }
            }
          ))
        }
      }
      .navigationTitle("Log Filters")
      .modifier(SystemLogInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark") {
            dismiss()
          }
        }
        
        ToolbarItem(placement: .primaryAction) {
          Button("Apply") {
            Task {
              await logService.updateFilter(filterSettings)
              dismiss()
            }
          }
        }
      }
    }
  }
}

// MARK: - Log Detail View

private struct LogDetailView: View {
  @Environment(\.dismiss) private var dismiss
  let logEntry: LogEntry
  
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          // Header info
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Image(systemName: logEntry.level.systemImage)
                .foregroundStyle(logEntry.level.color)
              Text(logEntry.level.displayName)
                .appHeadline()
                .foregroundStyle(logEntry.level.color)
              Spacer()
            }
            
            Text(logEntry.fullTimestamp)
              .appBody()
              .foregroundStyle(.secondary)
          }
          
          // Message
          VStack(alignment: .leading, spacing: 4) {
            Text("Message")
              .appSubheadline()
              .fontWeight(.semibold)
            
            Text(logEntry.message)
              .appBody()
              .textSelection(.enabled)
          }
          
          // Metadata
          VStack(alignment: .leading, spacing: 8) {
            Text("Metadata")
              .appSubheadline()
              .fontWeight(.semibold)
            
            DetailRow(label: "Subsystem", value: logEntry.subsystem)
            DetailRow(label: "Category", value: logEntry.category)
            DetailRow(label: "Process", value: logEntry.process)
            DetailRow(label: "Thread", value: String(logEntry.thread))
          }
        }
        .padding()
      }
      .navigationTitle("Log Entry")
      .modifier(SystemLogInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button("Done") {
            dismiss()
          }
        }
      }
    }
  }
}

private struct DetailRow: View {
  let label: LocalizedStringKey
  let value: String
  
  var body: some View {
    HStack {
      Text(label)
        .appCaption()
        .foregroundStyle(.secondary)
        .frame(minWidth: 80, alignment: .leading)
      
      Text(value)
        .appCaption()
        .textSelection(.enabled)
      
      Spacer()
    }
  }
}

// MARK: - Log Export View

private struct LogExportView: View {
  @Environment(\.dismiss) private var dismiss
  let exportText: String
  
  var body: some View {
    NavigationStack {
      ScrollView {
        Text(exportText)
          .appFont(AppTextRole.caption.monospaced())
          .textSelection(.enabled)
          .padding()
      }
      .navigationTitle("Export Logs")
      .modifier(SystemLogInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") {
            dismiss()
          }
        }
        
        ToolbarItem(placement: .primaryAction) {
          ShareLink(item: exportText) {
            Image(systemName: "square.and.arrow.up")
          }
        }
      }
    }
  }
}

// MARK: - Helpers

private struct SystemLogInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

private struct SystemLogWheelPickerModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.pickerStyle(WheelPickerStyle())
    #else
    content
    #endif
  }
}

// MARK: - Preview

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    SystemLogView()
  }
}
#endif

