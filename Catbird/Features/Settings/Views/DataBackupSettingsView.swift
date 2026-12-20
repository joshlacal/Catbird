import OSLog
import SwiftUI
import SwiftData

struct DataBackupSettingsView: View {
  private static let logger = Logger(subsystem: "blue.catbird", category: "DataBackupSettings")
  @Environment(AppState.self) private var appState
  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @State private var backupRecords: [BackupRecord] = []
  @State private var config: BackupConfiguration?
  @State private var isBackingUp = false
  @State private var showingRepositoryBrowser = false
  /// Advanced: reveals the developer-oriented repository browser. Off by default.
  @AppStorage("advancedRepositoryBrowserEnabled") private var advancedRepositoryBrowserEnabled = false
  @State private var errorMessage: String?
  @State private var showError = false

  var body: some View {
    List {
      latestBackupSection
      backupActionSection
      automaticBackupsSection
      backupHistorySection
      dataExplorerSection
    }
    .navigationTitle("Data & Backup")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .alert("Backup Error", isPresented: $showError) {
      Button("OK") {
        errorMessage = nil
      }
    } message: {
      Text(errorMessage ?? "An unknown error occurred.")
    }
    .sheet(isPresented: $showingRepositoryBrowser) {
      RepositoryBrowserView()
    }
    .onAppear {
      loadData()
    }
  }

  // MARK: - Latest Backup

  @ViewBuilder
  private var latestBackupSection: some View {
    if let latest = backupRecords.first {
      Section("Latest Backup") {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Image(systemName: latest.status.systemImage)
              .foregroundStyle(Color(latest.status.color))
            Text(latest.status.displayName)
              .appFont(AppTextRole.headline)

            Spacer()

            Text(latest.ageDescription)
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }

          HStack {
            Label(latest.formattedFileSize, systemImage: "doc.fill")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(.secondary)

            Spacer()

            if latest.isIntegrityValid {
              Label("Verified", systemImage: "checkmark.seal.fill")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.semantic(.success))
            }
          }

          if latest.status == .completed || latest.status == .verified {
            Button("Verify Integrity") {
              verifyBackup(latest)
            }
            .appFont(AppTextRole.subheadline)
          }
        }
        .padding(.vertical, 4)
      }
    }
  }

  // MARK: - Backup Action

  private var backupActionSection: some View {
    Section {
      if isBackingUp {
        VStack(spacing: Space.sm) {
          // Follows the backup manager progress, with a plain spinner until it reports any.
          if let manager = appState.backupManager, manager.backupProgress > 0 {
            ProgressView(value: manager.backupProgress)
          } else {
            ProgressView()
          }
          Text(backupStatusText)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        .padding(.vertical, Space.xs)
      } else {
        Button("Back Up Now") {
          startBackup()
        }
      }
    } header: {
      Text("Public Repository Backup")
    } footer: {
      Text("Saves a local .car archive of your public Bluesky repository (posts, follows, and profile). Encrypted Chat backups are managed separately under Account › Chat Backup & Recovery.")
    }
  }

  private var backupStatusText: String {
    let message = appState.backupManager?.backupStatusMessage ?? ""
    return message.isEmpty ? String(localized: "Backing up…", comment: "Status while a backup is running.") : message
  }

  // MARK: - Automatic Backups

  @ViewBuilder
  private var automaticBackupsSection: some View {
    if let config = config {
      Section {
        Toggle("Enable Automatic Backups", isOn: Binding(
          get: { config.autoBackupEnabled },
          set: { newValue in
            config.autoBackupEnabled = newValue
            saveConfig()
          }
        ))

        if config.autoBackupEnabled {
          Picker("Frequency", selection: Binding(
            get: { config.backupFrequencyHours },
            set: { newValue in
              config.backupFrequencyHours = newValue
              saveConfig()
            }
          )) {
            Text("Daily").tag(24)
            Text("Weekly").tag(168)
            Text("Monthly").tag(720)
          }

          Stepper(
            "Max Backups: \(config.maxBackupsToKeep)",
            value: Binding(
              get: { config.maxBackupsToKeep },
              set: { newValue in
                config.maxBackupsToKeep = newValue
                saveConfig()
              }
            ),
            in: 1...20
          )
        }
      } header: {
        Text("Automatic Backups")
      } footer: {
        Text("Backs up when you open Catbird and a backup is due.")
      }
    }
  }

  // MARK: - Backup History

  private var backupHistorySection: some View {
    Section("Backup History") {
      if backupRecords.isEmpty {
        Text("No backups yet")
          .foregroundStyle(.secondary)
      } else {
        ForEach(backupRecords, id: \.id) { record in
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: 6) {
                Image(systemName: record.status.systemImage)
                  .foregroundStyle(Color(record.status.color))
                  .appFont(AppTextRole.caption)
                Text(record.status.displayName)
                  .appFont(AppTextRole.subheadline)
              }

              Text(record.createdDate, format: .dateTime.month().day().year().hour().minute())
                .appFont(AppTextRole.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Text(record.formattedFileSize)
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }
          .padding(.vertical, 2)
        }
        .onDelete { indexSet in
          deleteBackups(at: indexSet)
        }
      }
    }
  }

  // MARK: - Data Explorer

  private var dataExplorerSection: some View {
    Section {
      Toggle("Show Repository Browser", isOn: $advancedRepositoryBrowserEnabled)
      if advancedRepositoryBrowserEnabled {
        Button("Browse Repository Data") {
          showingRepositoryBrowser = true
        }
      }
    } header: {
      Text("Advanced")
    } footer: {
      Text("A technical view of your repository data, intended for troubleshooting.")
    }
  }

  // MARK: - Data Loading

  private func loadData() {
    Task {
      do {
        let backupActor = BackupModelActor(modelContainer: modelContext.container)
        let records = try await backupActor.fetchAllBackupRecords()
        await MainActor.run {
          backupRecords = records.sorted { $0.createdDate > $1.createdDate }
        }
      } catch {
        Self.logger.error("Failed to load backups: \(error.localizedDescription, privacy: .public)")
        await MainActor.run {
          if let message = UserFacingError.message(
            for: error,
            action: String(localized: "load your backups", comment: "Action phrase when loading backup records fails")
          ) {
            errorMessage = message
            showError = true
          }
        }
      }
    }

    loadConfig()
  }

  private func loadConfig() {
    let userDID = appState.userDID
    let descriptor = FetchDescriptor<BackupConfiguration>(
      predicate: #Predicate { $0.userDID == userDID }
    )

    do {
      let configs = try modelContext.fetch(descriptor)
      if let existing = configs.first {
        config = existing
      } else {
        let newConfig = BackupConfiguration(userDID: userDID)
        modelContext.insert(newConfig)
        try modelContext.save()
        config = newConfig
      }
    } catch {
      Self.logger.error("Failed to load backup settings: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "load backup settings", comment: "Action phrase when loading backup settings fails")
      ) {
        errorMessage = message
        showError = true
      }
    }
  }

  private func saveConfig() {
    do {
      try modelContext.save()
    } catch {
      Self.logger.error("Failed to save backup settings: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "save backup settings", comment: "Action phrase when saving backup settings fails")
      ) {
        errorMessage = message
        showError = true
      }
    }
  }

  // MARK: - Actions

  private func startBackup() {
    guard let backupManager = appState.backupManager else {
      errorMessage = String(localized: "Backup manager not available", comment: "Error alert message when backup service is unavailable.")
      showError = true
      return
    }

    isBackingUp = true

    Task {
      do {
        let handle = appState.currentUserProfile?.handle.value ?? appState.userDID
        let record = try await backupManager.createManualBackup(userHandle: handle)
        await MainActor.run {
          isBackingUp = false
          loadData()
        }
      } catch {
        Self.logger.error("Manual backup failed: \(error.localizedDescription, privacy: .public)")
        await MainActor.run {
          isBackingUp = false
          if let message = UserFacingError.message(
            for: error,
            action: String(localized: "create this backup", comment: "Action phrase when creating a manual backup fails")
          ) {
            errorMessage = message
            showError = true
          }
        }
      }
    }
  }

  private func verifyBackup(_ record: BackupRecord) {
    guard let backupManager = appState.backupManager else { return }

    Task {
      do {
        try await backupManager.verifyBackupIntegrity(record)
        await MainActor.run {
          loadData()
        }
      } catch {
        Self.logger.error("Backup verification failed: \(error.localizedDescription, privacy: .public)")
        await MainActor.run {
          if let message = UserFacingError.message(
            for: error,
            action: String(localized: "verify this backup", comment: "Action phrase when verifying backup integrity fails")
          ) {
            errorMessage = message
            showError = true
          }
        }
      }
    }
  }

  private func deleteBackups(at offsets: IndexSet) {
    guard let backupManager = appState.backupManager else {
      errorMessage = String(localized: "Backup manager not available", comment: "Error alert message when backup service is unavailable.")
      showError = true
      return
    }

    let recordsToDelete = offsets.map { backupRecords[$0] }

    Task {
      do {
        for record in recordsToDelete {
          try await backupManager.deleteBackup(record)
        }
        await MainActor.run {
          backupRecords.remove(atOffsets: offsets)
        }
      } catch {
        Self.logger.error("Failed to delete backup: \(error.localizedDescription, privacy: .public)")
        await MainActor.run {
          if let message = UserFacingError.message(
            for: error,
            action: String(localized: "delete this backup", comment: "Action phrase when deleting a backup fails")
          ) {
            errorMessage = message
            showError = true
          }
        }
      }
    }
  }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    NavigationStack {
      DataBackupSettingsView()
    }
  }
}
#endif
