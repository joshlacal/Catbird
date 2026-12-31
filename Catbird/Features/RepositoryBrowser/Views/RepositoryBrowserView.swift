import OSLog
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

private let repositoryBrowserLogger = Logger(subsystem: "blue.catbird", category: "RepositoryBrowserView")

// MARK: - Repository Browser

/// Main interface for browsing parsed repository data
struct RepositoryBrowserView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.modelContext) private var modelContext
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @State private var viewModel: RepositoryBrowserViewModel?
    @State private var showingExportSheet = false
    @State private var showingFilterSheet = false
    @State private var exportedFileURL: URL?
    @State private var selectedRepositoryForDetail: RepositoryData?

    init() {
        // ViewModel will be initialized in onAppear with proper ModelContext
    }

    var body: some View {
        navigationContent
            .onAppear {
                if viewModel == nil {
                    initializeViewModel()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BackupCreated"))) { notification in
                // Refresh when a new backup is created
                // Add a small delay to ensure SwiftData has fully synced the changes
                Task {
                    try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 seconds
                    viewModel?.refresh()

                    // Log the notification details
                    if let userInfo = notification.userInfo,
                       let backupID = userInfo["backupID"] as? UUID,
                       let userDID = userInfo["userDID"] as? String {
                        print("RepositoryBrowserView: Refreshing after backup created - ID: \(backupID), UserDID: \(userDID)")
                    }
                }
            }
            .alert("Repository Browser Error", isPresented: errorBinding) {
                Button("OK") {
                    viewModel?.errorMessage = nil
                }
            } message: {
                Text(viewModel?.errorMessage ?? "")
            }
    }

    private var navigationContent: some View {
        NavigationStack {
            mainViewContent
                .navigationTitle("Repository Browser")
                .modifier(RepositoryLargeTitleDisplayModeModifier())
                .toolbar {
                    toolbarItems
                }
                .searchable(text: searchTextBinding, prompt: "Search repositories...")
                .sheet(isPresented: $showingFilterSheet) {
                    filterSheetContent
                }
                .sheet(isPresented: $showingExportSheet) {
                    exportSheetContent
                }
                .sheet(item: $selectedRepositoryForDetail) { repositoryData in
                    RepositoryDetailView(repositoryID: repositoryData.id)
                }
                .fileExporter(
                    isPresented: fileExporterBinding,
                    document: exportedFileURL.map { ExportDocument(url: $0) },
                    contentType: .data,
                    defaultFilename: "catbird_repository_export"
                ) { result in
                    handleExportResult(result)
                }
        }
    }

    private var mainViewContent: some View {
        Group {
            if let viewModel = viewModel {
                contentView(for: viewModel)
            } else {
        ProgressView("Loading…")
                    .onAppear {
                        initializeViewModel()
                    }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Button("Done") {
                dismiss()
            }
        }

        ToolbarItem(placement: .automatic) {
            Menu {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    viewModel?.refresh()
                }

                Button("Filter", systemImage: "line.3.horizontal.decrease.circle") {
                    showingFilterSheet = true
                }

                Button("Clear Filters", systemImage: "trash") {
                    viewModel?.clearFilters()
                }
                .disabled(clearFiltersDisabled)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    @ViewBuilder
    private var filterSheetContent: some View {
        if let viewModel = viewModel {
            FilterSheetView(viewModel: viewModel)
        }
    }

    @ViewBuilder
    private var exportSheetContent: some View {
        if let viewModel = viewModel, let repository = viewModel.selectedRepository {
            ExportSheetView(repository: repository, viewModel: viewModel) { url in
                exportedFileURL = url
            }
        }
    }

    private var searchTextBinding: Binding<String> {
        Binding(
            get: { viewModel?.searchQuery ?? "" },
            set: { viewModel?.searchQuery = $0 }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel?.errorMessage != nil },
            set: { if !$0 { viewModel?.errorMessage = nil } }
        )
    }

    private var fileExporterBinding: Binding<Bool> {
        Binding(
            get: { exportedFileURL != nil },
            set: { if !$0 { exportedFileURL = nil } }
        )
    }

    private var clearFiltersDisabled: Bool {
        let isEmpty = viewModel?.searchQuery.isEmpty ?? true
        let noStartDate = viewModel?.dateFilterStart == nil
        let noEndDate = viewModel?.dateFilterEnd == nil
        return isEmpty && noStartDate && noEndDate
    }

    private func handleExportResult(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            print("Exported to: \(url)")
        case .failure(let error):
            print("Export failed: \(error)")
        }
        exportedFileURL = nil
    }

    // MARK: - ViewModel Initialization

    private func initializeViewModel() {
        // Force ModelContext to process any pending changes before initializing
        modelContext.processPendingChanges()
        viewModel = RepositoryBrowserViewModel(modelContext: modelContext)

        // Also immediately refresh to ensure we have the latest data
        viewModel?.refresh()
    }

    @ViewBuilder
    private func contentView(for viewModel: RepositoryBrowserViewModel) -> some View {
        let hasData = !viewModel.repositoryData.isEmpty || !viewModel.backupData.isEmpty
        let isLoading = viewModel.isLoading

        if !hasData && !isLoading {
            emptyStateView
        } else {
            repositoryListView
        }
    }

    private func triggerBackupParsing(_ backup: BackupData) async {
        // Trigger actual repository parsing using RepositoryParsingService
        do {
            // Find the actual BackupRecord from SwiftData
            let backupID = backup.id
            let descriptor = FetchDescriptor<BackupRecord>(
                predicate: #Predicate<BackupRecord> { record in
                    record.id == backupID
                }
            )

            guard let backupRecord = try modelContext.fetch(descriptor).first else {
                await MainActor.run {
                    viewModel?.errorMessage = String(
                        localized: "Backup record not found",
                        comment: "Error when the selected CAR backup record cannot be found in storage."
                    )
                }
                return
            }

            guard let parsingService = appState.repositoryParsingService else { return }

            // Start parsing
            await MainActor.run {
                viewModel?.isLoading = true
            }

            let repositoryRecord = try await parsingService.startRepositoryParsing(for: backupRecord)

            await MainActor.run {
                viewModel?.isLoading = false
                viewModel?.refresh() // Refresh the view to show the new repository
                print("Repository parsing completed: \(repositoryRecord.userHandle)")
            }

        } catch {
      repositoryBrowserLogger.error("Repository CAR parsing failed: \(error.localizedDescription)")
            await MainActor.run {
                viewModel?.isLoading = false
        viewModel?.errorMessage = UserFacingError.message(
          for: error,
          action: String(
            localized: "parse repository backup",
            comment: "Action phrase for error when repository CAR parsing fails."
          )
                )
            }
        }
    }

    // MARK: - Repository List View

    private var repositoryListView: some View {
        List {
            // Parsed repository records
            if let viewModel = viewModel, !viewModel.filteredRepositories.isEmpty {
                Section("Parsed Repositories (\(viewModel.filteredRepositories.count))") {
                    ForEach(viewModel.filteredRepositories, id: \.id) { repository in
                        RepositoryRowView(repository: repository) {
                            viewModel.selectRepository(repository)
                            selectedRepositoryForDetail = repository
                        }
                    }
                }
            }

            // Unparsed backup records
            if let viewModel = viewModel, !viewModel.filteredBackupRecords.isEmpty {
                Section("Backup Records (Not Parsed) (\(viewModel.filteredBackupRecords.count))") {
                    ForEach(viewModel.filteredBackupRecords, id: \.id) { backup in
                        BackupRowView(backup: backup) {
                            // Trigger parsing of backup record
                            Task {
                                await triggerBackupParsing(backup)
                            }
                        }
                    }
                }
            }

            if viewModel?.isLoading == true {
                Section {
                    HStack(spacing: Space.sm) {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                        Text("Loading repositories…")
                            .appFont(AppTextRole.body)
                            .foregroundStyle(theme.text(.secondary))
                    }
                    .padding(Space.lg)
                }
            }
        }
        .refreshable {
            viewModel?.refresh()
        }
    }

    // MARK: - Empty State View

    private var emptyStateView: some View {
        VStack(spacing: Space.xl) {
            Image(systemName: "archivebox")
                .appFont(AppTextRole.title1)
                .foregroundStyle(theme.text(.tertiary))

            Text("No Repository Data")
                .appFont(AppTextRole.title2.weight(.semibold))
                .foregroundStyle(theme.text(.primary))

            Text("No repository data found. Create backup CAR files from your account in Settings, or parse existing backup files to explore your data.")
                .appFont(AppTextRole.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(theme.text(.secondary))

            if let docsURL = URL(string: "https://atproto.com/guides/data-repos") {
                Link("Learn About Repositories", destination: docsURL)
                    .buttonStyle(.catbird(.tonal))
            }
        }
        .padding(Space.screenMargin)
        .catbirdMeasure(.prose)
    }
}

// MARK: - Repository Row View

private struct RepositoryRowView: View {
    let repository: RepositoryData
    let onTap: () -> Void
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(verbatim: repository.userHandle)
                            .appFont(AppTextRole.headline)
                            .foregroundStyle(theme.text(.primary))

                        Text(verbatim: repository.userDID)
                            .appFont(AppTextRole.caption.monospaced())
                            .foregroundStyle(theme.text(.secondary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: Space.xs) {
                        RepositoryStatusBadge(status: repository.parsingStatus)

                        Text(repository.parsingAgeDescription)
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(theme.text(.secondary))
                    }
                }

                // Statistics row
                HStack(spacing: Space.lg) {
                    StatisticView(label: "Posts", value: repository.postCount.formatted(.number))
                    StatisticView(label: "Success Rate", value: repository.successRate)
                    StatisticView(label: "Confidence", value: repository.parsingConfidenceScore.formatted(.percent.precision(.fractionLength(1))))

                    Spacer()

                    if repository.hasMediaReferences {
                        Image(systemName: "photo")
                            .foregroundStyle(theme.accentChrome)
                    }
                }
                .appFont(AppTextRole.caption)
            }
            .padding(.vertical, Space.xs)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Backup Row View

private struct BackupRowView: View {
    let backup: BackupData
    let onTap: () -> Void
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(verbatim: backup.userHandle)
                            .appFont(AppTextRole.headline)
                            .foregroundStyle(theme.text(.primary))

                        Text(verbatim: backup.userDID)
                            .appFont(AppTextRole.caption.monospaced())
                            .foregroundStyle(theme.text(.secondary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: Space.xs) {
                        RepositoryStatusBadge(status: .notStarted)

                        Text(formatBackupAge(backup.createdDate))
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(theme.text(.secondary))
                    }
                }

                // Backup info row
                HStack(spacing: Space.lg) {
                    StatisticView(label: "Size", value: ByteCountFormatter.string(fromByteCount: backup.fileSize, countStyle: .file))
                    StatisticView(label: "Status", value: backup.status?.rawValue.capitalized ?? String(localized: "Unknown", comment: "Fallback backup status label when status is unknown."))

                    Spacer()

                    Image(systemName: "archivebox")
                        .foregroundStyle(theme.semantic(.warning))
                }
                .appFont(AppTextRole.caption)
            }
            .padding(.vertical, Space.xs)
        }
        .buttonStyle(.plain)
    }

    private func formatBackupAge(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Supporting Views

private struct StatisticView: View {
    let label: LocalizedStringResource
    let value: String
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Space.hairline) {
            Text(verbatim: value)
                .appFont(AppTextRole.caption.weight(.semibold).monospacedDigits())
                .foregroundStyle(theme.text(.primary))
            Text(label)
                .appFont(AppTextRole.caption2)
                .foregroundStyle(theme.text(.secondary))
        }
    }
}

// MARK: - Filter Sheet

private struct FilterSheetView: View {
    @Bindable var viewModel: RepositoryBrowserViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Date Range") {
                    DatePicker("Start Date", selection: Binding(
                        get: { viewModel.dateFilterStart ?? Date.distantPast },
                        set: { viewModel.dateFilterStart = $0 }
                    ), displayedComponents: .date)

                    DatePicker("End Date", selection: Binding(
                        get: { viewModel.dateFilterEnd ?? Date() },
                        set: { viewModel.dateFilterEnd = $0 }
                    ), displayedComponents: .date)
                }

                Section("Data Type") {
                    Picker("Filter by", selection: $viewModel.dataTypeFilter) {
                        ForEach(DataTypeFilter.allCases, id: \.self) { filter in
                            Text(filter.displayName).tag(filter)
                        }
                    }
                }

                Section("Sort Order") {
                    Picker("Sort by", selection: $viewModel.sortOrder) {
                        ForEach(SortOrder.allCases, id: \.self) { order in
                            Label(order.displayName, systemImage: order.systemImage).tag(order)
                        }
                    }
                }
            }
            .navigationTitle("Filter Options")
            .modifier(RepositoryInlineTitleDisplayModeModifier())
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button("Reset") {
                        viewModel.clearFilters()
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

// MARK: - Export Sheet

private struct ExportSheetView: View {
    let repository: RepositoryData
    @Bindable var viewModel: RepositoryBrowserViewModel
    let onExport: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.catbirdTheme) private var theme
    @State private var selectedFormat: ExportFormat = .json
    @State private var isExporting = false

    var body: some View {
        NavigationStack {
            exportFormContent
                .navigationTitle("Export Data")
                .modifier(RepositoryInlineTitleDisplayModeModifier())
                .toolbar {
                    exportToolbarItems
                }
        }
    }

    @ViewBuilder
    private var exportFormContent: some View {
        Form {
            repositoryInfoSection
            exportFormatSection
            exportProgressSection
        }
    }

    @ViewBuilder
    private var repositoryInfoSection: some View {
        Section("Repository") {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(verbatim: repository.userHandle)
                    .appFont(AppTextRole.headline)
                repositoryStatsText
            }
        }
    }

    private var repositoryStatsText: some View {
        Text(
            "\(repository.postCount) posts, \(repository.connectionCount) connections",
            comment: "Summary of repository contents in export sheet. First placeholder is post count, second is connection count."
        )
            .appFont(AppTextRole.caption.monospacedDigits())
            .foregroundStyle(theme.text(.secondary))
    }

    @ViewBuilder
    private var exportFormatSection: some View {
        Section("Export Format") {
            ForEach(ExportFormat.allCases, id: \.self) { format in
                exportFormatRow(for: format)
            }
        }
    }

    @ViewBuilder
    private func exportFormatRow(for format: ExportFormat) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(verbatim: format.rawValue)
                    .appFont(AppTextRole.body.weight(.medium))
                    .foregroundStyle(theme.text(.primary))
                Text(format.description)
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(theme.text(.secondary))
            }

            Spacer()

            if selectedFormat == format {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.accentChrome)
            }
        }
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
        .onTapGesture {
            selectedFormat = format
        }
    }

    @ViewBuilder
    private var exportProgressSection: some View {
        if viewModel.isExporting {
            Section("Export Progress") {
                VStack(spacing: Space.sm) {
                    ProgressView(value: viewModel.exportProgress)
                    Text("Exporting data…")
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(theme.text(.secondary))
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var exportToolbarItems: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Button("Cancel") {
                dismiss()
            }
            .disabled(viewModel.isExporting)
        }

        ToolbarItem(placement: .automatic) {
            Button("Export") {
                handleExportAction()
            }
            .disabled(viewModel.isExporting)
        }
    }

    private func handleExportAction() {
        Task {
            do {
                let url = try await viewModel.exportRepositoryData(repository, format: selectedFormat)
                await MainActor.run {
                    onExport(url)
                    dismiss()
                }
            } catch {
                print("Export failed: \(error)")
            }
        }
    }
}

// MARK: - Export Document

private struct ExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }

    let url: URL

    init(url: URL) {
        self.url = url
    }

    init(configuration: ReadConfiguration) throws {
        fatalError("Reading not supported")
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        return try FileWrapper(url: url)
    }
}

#if DEBUG
#Preview {
    RepositoryBrowserView()
        .modelContainer(for: RepositoryRecord.self, inMemory: true)
}
#endif
