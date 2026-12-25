import CatbirdMLSCore
import SwiftUI

// MARK: - Screen 6: Advanced & Diagnostics

@MainActor
struct BackupAdvancedDiagnosticsView: View {
  @Bindable var viewModel: BackupHubViewModel
  var onOpenManualPairing: () -> Void

  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var catbirdTheme

  @State private var queueBreakdown: [(conversationId: String, title: String, count: Int)] = []
  @State private var showQueueBreakdown = false
  @State private var conversations: [BackupConversationOption] = []
  @State private var selectedConversationId: String = ""
  @State private var historyBackupSetting: (conversationId: String, enabled: Bool)?
  @State private var historyBackupLoadRevision = 0
  @State private var updatingConversationId: String?
  @State private var isRunningHistoryAction = false
  @State private var historyActionFeedback: String?
  @State private var historyActionError: String?
  @State private var restoreAllFeedback: String?
  @State private var syncFeedback: String?
  @State private var showManualConversationInput = false
  @State private var manualConversationId: String = ""
  @State private var copiedSupportDetails = false
  @State private var showFailureTechnicalDetails = false
  @State private var startFreshPrompt: StartFreshBackupPrompt?
  @State private var startFreshFeedback: String?

  private var activeConversationId: String {
    let manual = manualConversationId.trimmingCharacters(in: .whitespacesAndNewlines)
    if showManualConversationInput && !manual.isEmpty {
      return manual
    }
    return selectedConversationId
  }

  private var selectedHistoryBackupEnabled: Bool? {
    guard let setting = historyBackupSetting, setting.conversationId == selectedConversationId else {
      return nil
    }
    return setting.enabled
  }

  var body: some View {
    SettingsForm {
      syncAndQueueSection
      conversationHistorySection
      pairingFallbackSection
      startFreshSection
      supportDetailsSection
    }
    .navigationTitle(String(localized: "Advanced & Diagnostics"))
    .modifier(BackupInlineTitleModifier())
    .task {
      await loadDiagnosticsData()
    }
    .refreshable {
      await loadDiagnosticsData()
    }
    .task(id: selectedConversationId) {
      await loadHistoryBackupFlag(for: selectedConversationId)
    }
    .startFreshBackupConfirmation($startFreshPrompt) {
      startFreshFeedback = await viewModel.startFreshBackup(appState: appState)
      if startFreshFeedback != nil {
        await loadDiagnosticsData()
      }
    }
  }

  // MARK: - Sync & Outbox Queue

  private var syncAndQueueSection: some View {
    Section(String(localized: "Sync & Outbox Queue")) {
      if viewModel.isBackupUnsupportedOnServer {
        LabeledContent(String(localized: "Status")) {
          Text(String(localized: "Unavailable", comment: "Labyrinth encrypted backup status when the account's server does not support backups yet"))
            .appFont(AppTextRole.body)
            .foregroundStyle(catbirdTheme.semantic(.warning))
        }
        .accessibilityIdentifier("labyrinth-backup-status")
      } else if let status = viewModel.status {
        let statusText = LabyrinthSettingsAndRestoreView.backupStatusLabel(
          enabled: status.backupEnabled,
          established: status.archiveEstablished
        )
        LabeledContent(String(localized: "Status")) {
          Text(statusText)
            .appFont(AppTextRole.body)
            .foregroundStyle(
              status.backupEnabled && status.archiveEstablished
                ? catbirdTheme.semantic(.success)
                : catbirdTheme.text(.secondary)
            )
        }
        .accessibilityIdentifier("labyrinth-backup-status")
      }

      if viewModel.isBackupUnsupportedOnServer {
        CatbirdNotice(
          tone: .warning,
          message: Text(
            String(
              localized: "This account’s server doesn’t publish an encryption key (#atproto_kem) yet, so encrypted chat backups are paused. Your encrypted chats still work on this device."
            )
          )
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("labyrinth-backup-unsupported-notice")
      }

      LabeledContent(String(localized: "Last Backup")) {
        Text(viewModel.lastBackupAttemptLabel)
          .appFont(AppTextRole.body)
          .foregroundStyle(lastBackupAttemptColor)
      }
      .accessibilityIdentifier("labyrinth-last-backup-attempt")

      if let failure = viewModel.lastFlushOutcome?.failure {
        let formatted = BackupDiagnosticErrorFormatter.format(
          rawMessage: failure,
          establishedMailbox: viewModel.status?.archiveEstablished == true ? viewModel.status?.mailboxSpaceUri : nil,
          accountDID: viewModel.coordinator?.accountDid
        )
        VStack(alignment: .leading, spacing: Space.sm) {
          Text(formatted.summary)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.semantic(.danger))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("labyrinth-last-backup-failure")

          if let technicalDetail = formatted.technicalDetail {
            DisclosureGroup(
              String(localized: "Technical Details"),
              isExpanded: $showFailureTechnicalDetails
            ) {
              Text(verbatim: technicalDetail)
                .appFont(AppTextRole.caption2.monospaced())
                .foregroundStyle(catbirdTheme.text(.secondary))
                .textSelection(.enabled)
                .padding(.top, Space.xs)
                .accessibilityIdentifier("labyrinth-last-backup-failure-technical")
            }
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
          }
        }
      }

      LabeledContent(String(localized: "Pending Queue")) {
        Text(String(localized: "\(viewModel.pendingQueueCount) items"))
          .appFont(AppTextRole.body.monospacedDigits())
          .foregroundStyle(
            viewModel.pendingQueueCount > 0
              ? catbirdTheme.semantic(.warning)
              : catbirdTheme.text(.secondary)
          )
      }

      if !queueBreakdown.isEmpty {
        DisclosureGroup(
          String(localized: "View Per-Chat Breakdown"),
          isExpanded: $showQueueBreakdown
        ) {
          ForEach(queueBreakdown, id: \.conversationId) { item in
            LabeledContent(item.title) {
              Text(String(localized: "\(item.count) pending"))
                .appFont(AppTextRole.footnote.monospacedDigits())
                .foregroundStyle(catbirdTheme.text(.secondary))
            }
          }
        }
        .appFont(AppTextRole.footnote)
      }

      if let syncFeedback {
        CatbirdNotice(tone: .info, message: Text(syncFeedback))
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }

      Button {
        Task { @MainActor in
          syncFeedback = await viewModel.runBackUpNow(appState: appState)
          await loadQueueBreakdown()
        }
      } label: {
        Label(String(localized: "Back Up Now"), systemImage: "icloud.and.arrow.up")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(
        viewModel.isWorking
          || viewModel.isDeviceIdentityMismatch
          || viewModel.isBackupUnsupportedOnServer
          || viewModel.coordinator == nil
      )
      .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.md, bottom: Space.sm, trailing: Space.md))
      .listRowBackground(Color.clear)
    }
  }

  private var lastBackupAttemptColor: Color {
    guard let outcome = viewModel.lastFlushOutcome else {
      return catbirdTheme.text(.secondary)
    }
    return outcome.failure == nil
      ? catbirdTheme.semantic(.success)
      : catbirdTheme.semantic(.danger)
  }

  // MARK: - Conversation History

  private var conversationHistorySection: some View {
    Section {
      if !conversations.isEmpty {
        Picker(String(localized: "Conversation"), selection: $selectedConversationId) {
          ForEach(conversations) { option in
            Text(option.isArchived ? "\(option.title) (Archived)" : option.title)
              .tag(option.id)
          }
        }
        .appFont(AppTextRole.body)
        .disabled(updatingConversationId != nil)

        Toggle(
          String(localized: "Back up this conversation's history"),
          isOn: Binding(
            get: { selectedHistoryBackupEnabled ?? false },
            set: { newValue in
              updateHistoryBackupFlag(enabled: newValue)
            }
          )
        )
        .appFont(AppTextRole.body)
        .disabled(
          selectedHistoryBackupEnabled == nil
            || updatingConversationId != nil
            || viewModel.coordinator == nil
        )
      } else {
        Text("No conversations loaded yet.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }

      if let historyActionFeedback {
        CatbirdNotice(tone: .success, message: Text(historyActionFeedback))
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }

      if let historyActionError {
        CatbirdNotice(tone: .danger, message: Text(historyActionError))
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }

      Button {
        Task { @MainActor in await restoreSelectedConversationHistory() }
      } label: {
        Label(String(localized: "Restore History from Backup"), systemImage: "arrow.down.doc")
      }
      .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true, isLoading: isRunningHistoryAction))
      .disabled(isRunningHistoryAction || activeConversationId.isEmpty || viewModel.coordinator == nil)
      .listRowInsets(EdgeInsets(top: Space.xs, leading: Space.md, bottom: Space.xs, trailing: Space.md))
      .listRowBackground(Color.clear)

      Button {
        Task { @MainActor in await verifyAndReindexSelectedConversation() }
      } label: {
        Label(String(localized: "Verify & Re-Index History"), systemImage: "checkmark.arrow.trianglehead.counterclockwise")
      }
      .buttonStyle(.catbird(.outline, size: .md, fullWidth: true, isLoading: isRunningHistoryAction))
      .disabled(isRunningHistoryAction || activeConversationId.isEmpty || viewModel.coordinator == nil)
      .listRowInsets(EdgeInsets(top: Space.xs, leading: Space.md, bottom: Space.xs, trailing: Space.md))
      .listRowBackground(Color.clear)

      Button {
        Task { @MainActor in await restoreAllArchivedChats() }
      } label: {
        Label(String(localized: "Restore All Archived Chats"), systemImage: "tray.and.arrow.down.fill")
      }
      .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true, isLoading: isRunningHistoryAction))
      .disabled(isRunningHistoryAction || viewModel.coordinator == nil)
      .listRowInsets(EdgeInsets(top: Space.xs, leading: Space.md, bottom: Space.xs, trailing: Space.md))
      .listRowBackground(Color.clear)

      if let restoreAllFeedback {
        CatbirdNotice(tone: .success, message: Text(restoreAllFeedback))
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }

      DisclosureGroup(
        String(localized: "Enter Conversation ID manually"),
        isExpanded: $showManualConversationInput
      ) {
        VStack(alignment: .leading, spacing: Space.xs) {
          BackupCodeTextField(
            text: $manualConversationId,
            prompt: String(localized: "Conversation ID"),
            label: String(localized: "Conversation ID")
          )
          Text("Used by Restore History and Verify & Re-Index above.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.tertiary))
        }
        .padding(.top, Space.xs)
      }
      .appFont(AppTextRole.footnote.weight(.semibold))
      .foregroundStyle(catbirdTheme.text(.secondary))
    } header: {
      Text("Conversation History")
    } footer: {
      Text("Turning history backup on or off for a conversation notifies group members in that chat.")
        .appFont(AppTextRole.footnote)
    }
  }

  // MARK: - Manual Pairing Fallback

  private var pairingFallbackSection: some View {
    Section(String(localized: "Pairing Fallback")) {
      Button {
        onOpenManualPairing()
      } label: {
        HStack(spacing: Space.md) {
          Image(systemName: "qrcode")
            .catbirdSymbol(.row)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)
          Text("Open Manual Pairing (for older clients)")
            .appFont(AppTextRole.body)
            .foregroundStyle(catbirdTheme.text(.primary))
          Spacer(minLength: Space.sm)
          Image(systemName: "chevron.right")
            .catbirdSymbol(.compact)
            .foregroundStyle(catbirdTheme.text(.tertiary))
            .accessibilityHidden(true)
        }
        .frame(minHeight: ControlHeight.minHitTarget)
      }
    }
  }

  // MARK: - Start Fresh

  private var startFreshSection: some View {
    Section {
      if let startFreshFeedback {
        CatbirdNotice(tone: .success, message: Text(startFreshFeedback))
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }

      if let error = viewModel.errorMessage {
        CatbirdNotice(tone: .danger, message: Text(error))
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }

      Button {
        viewModel.errorMessage = nil
        startFreshFeedback = nil
        startFreshPrompt = StartFreshBackupPrompt(
          isPendingDeviceApproval: viewModel.isPendingDeviceApproval,
          approvalState: viewModel.approvalState
        )
      } label: {
        Label(String(localized: "Start Fresh Backup"), systemImage: "trash.slash")
      }
      .buttonStyle(.catbird(.destructive, size: .md, fullWidth: true, isLoading: viewModel.isWorking))
      .disabled(viewModel.isWorking || viewModel.isDeviceIdentityMismatch || viewModel.coordinator == nil)
      .listRowInsets(EdgeInsets(top: Space.xs, leading: Space.md, bottom: Space.xs, trailing: Space.md))
      .listRowBackground(Color.clear)
      .accessibilityIdentifier("labyrinth-advanced-start-fresh-button")
    } header: {
      Text("Reset Backup")
    } footer: {
      Text(
        "Permanently deletes your old encrypted chat backup and starts a brand-new empty backup on this device. Use this only if you’ve lost your passkey, recovery code, and linked devices."
      )
      .appFont(AppTextRole.footnote)
    }
  }

  // MARK: - Support Details (ONLY screen allowed to show internal protocol identifiers)

  private var supportDetailsSection: some View {
    let details = viewModel.supportDetailsText(appState: appState)
    return Section(String(localized: "Support Details")) {
      Text(verbatim: details)
        .appFont(AppTextRole.caption2.monospaced())
        .foregroundStyle(catbirdTheme.text(.secondary))
        .textSelection(.enabled)
        .accessibilityIdentifier("labyrinth-support-details")

      Button {
        BackupClipboard.copy(details)
        copiedSupportDetails = true
      } label: {
        Label(
          copiedSupportDetails
            ? String(localized: "Copied Support Details")
            : String(localized: "Copy Support Details"),
          systemImage: copiedSupportDetails ? "checkmark" : "doc.on.doc"
        )
      }
      .buttonStyle(.catbird(.outline, size: .md, fullWidth: true))
      .listRowInsets(EdgeInsets(top: Space.xs, leading: Space.md, bottom: Space.sm, trailing: Space.md))
      .listRowBackground(Color.clear)
    }
  }

  // MARK: - Data Loading & Actions

  private func loadDiagnosticsData() async {
    await loadConversations()
    await loadQueueBreakdown()
  }

  private func loadConversations() async {
    guard let coordinator = viewModel.coordinator else {
      if conversations.isEmpty {
        conversations = [
          BackupConversationOption(id: "preview-team-chat", title: "Team Chat", isArchived: false),
          BackupConversationOption(id: "preview-design-sync", title: "Design Sync", isArchived: true),
        ]
        selectedConversationId = "preview-team-chat"
      }
      return
    }

    var options: [BackupConversationOption] = []
    var seenIds: Set<String> = []

    if let activeConvos = try? await coordinator.listConversations(limit: 200) {
      for convo in activeConvos {
        guard seenIds.insert(convo.conversationId).inserted else { continue }
        var resolvedTitle = convo.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if resolvedTitle.isEmpty,
           let meta = try? await coordinator.getGroupMetadata(conversationId: convo.conversationId),
           let metaTitle = meta.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !metaTitle.isEmpty
        {
          resolvedTitle = metaTitle
        }
        if resolvedTitle.isEmpty {
          resolvedTitle = String(localized: "Chat \(String(convo.conversationId.prefix(8)))")
        }
        options.append(
          BackupConversationOption(
            id: convo.conversationId,
            title: resolvedTitle,
            isArchived: false
          )
        )
      }
    }

    if let archived = try? await coordinator.listArchivedThreads() {
      for thread in archived.threads where seenIds.insert(thread.conversationId).inserted {
        let title = String(localized: "Archived chat \(String(thread.conversationId.prefix(8)))")
        options.append(
          BackupConversationOption(
            id: thread.conversationId,
            title: title,
            isArchived: true
          )
        )
      }
    }

    conversations = options
    if options.contains(where: { $0.id == selectedConversationId }) {
      await loadHistoryBackupFlag(for: selectedConversationId)
    } else {
      historyBackupSetting = nil
      selectedConversationId = options.first?.id ?? ""
    }
  }

  private func loadQueueBreakdown() async {
    guard let coordinator = viewModel.coordinator else { return }
    guard let items = try? await coordinator.listPendingLabyrinthQueue(limit: 100) else { return }
    viewModel.pendingQueueCount = items.count

    // Aggregate per-conversation item counts ONLY — never render plaintext payloads.
    var countsByConversation: [String: Int] = [:]
    for item in items {
      countsByConversation[item.conversationId, default: 0] += 1
    }
    let titleLookup = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0.title) })
    queueBreakdown = countsByConversation
      .map { cid, count in
        (
          conversationId: cid,
          title: titleLookup[cid] ?? String(localized: "Chat \(String(cid.prefix(8)))"),
          count: count
        )
      }
      .sorted { $0.count > $1.count }
  }

  private func loadHistoryBackupFlag(for conversationId: String) async {
    guard let coordinator = viewModel.coordinator,
          !Task.isCancelled,
          !conversationId.isEmpty,
          selectedConversationId == conversationId,
          updatingConversationId != conversationId
    else {
      return
    }

    historyBackupLoadRevision &+= 1
    let revision = historyBackupLoadRevision
    historyBackupSetting = nil
    historyActionError = nil
    historyActionFeedback = nil

    let enabled = try? await coordinator.historyBackupEnabled(conversationId: conversationId)
    guard !Task.isCancelled,
          historyBackupLoadRevision == revision,
          selectedConversationId == conversationId
    else {
      return
    }
    if let enabled {
      historyBackupSetting = (conversationId, enabled)
    } else {
      historyActionError = String(
        localized: "Couldn’t load this conversation’s history backup setting. Refresh to try again."
      )
    }
  }

  private func updateHistoryBackupFlag(enabled: Bool) {
    guard let coordinator = viewModel.coordinator,
          let previous = selectedHistoryBackupEnabled,
          updatingConversationId == nil
    else {
      return
    }

    let targetConversationId = selectedConversationId
    updatingConversationId = targetConversationId
    historyBackupSetting = (targetConversationId, enabled)
    historyActionError = nil
    historyActionFeedback = nil

    Task { @MainActor in
      defer { self.updatingConversationId = nil }
      do {
        try await coordinator.setHistoryBackupEnabled(
          conversationId: targetConversationId,
          enabled: enabled
        )
        guard self.selectedConversationId == targetConversationId else { return }
        self.historyActionFeedback = enabled
          ? String(localized: "History backup turned on for this conversation.")
          : String(localized: "History backup turned off for this conversation.")
      } catch {
        guard self.selectedConversationId == targetConversationId else { return }
        self.historyBackupSetting = (targetConversationId, previous)
        self.historyActionError = BackupDiagnosticErrorFormatter.format(error: error).summary
      }
    }
  }

  private func restoreSelectedConversationHistory() async {
    guard let coordinator = viewModel.coordinator, !activeConversationId.isEmpty else { return }
    isRunningHistoryAction = true
    historyActionError = nil
    historyActionFeedback = nil
    defer { isRunningHistoryAction = false }

    do {
      let restored = try await coordinator.restoreConversationFromOwnerMailbox(
        conversationId: activeConversationId
      )
      historyActionFeedback = String(localized: "Restored \(Int(restored)) messages from backup.")
    } catch {
      historyActionError = BackupDiagnosticErrorFormatter.format(error: error).summary
    }
  }

  private func verifyAndReindexSelectedConversation() async {
    guard let coordinator = viewModel.coordinator, !activeConversationId.isEmpty else { return }
    isRunningHistoryAction = true
    historyActionError = nil
    historyActionFeedback = nil
    defer { isRunningHistoryAction = false }

    do {
      // Strictly call verifyAndReindexHistory without self-reimporting local listMessages.
      let verified = try await coordinator.verifyAndReindexHistory(
        conversationId: activeConversationId
      )
      historyActionFeedback = String(localized: "Verified \(Int(verified)) archived messages.")
    } catch {
      historyActionError = BackupDiagnosticErrorFormatter.format(error: error).summary
    }
  }

  private func restoreAllArchivedChats() async {
    guard let coordinator = viewModel.coordinator else { return }
    isRunningHistoryAction = true
    historyActionError = nil
    historyActionFeedback = nil
    restoreAllFeedback = nil
    defer { isRunningHistoryAction = false }

    do {
      let report = try await coordinator.restoreAllArchivedHistory()
      var parts: [String] = [
        String(
          localized: "Restored \(report.restoredMessages) messages across \(report.restoredConversations) chats."
        )
      ]
      if !report.failedConversations.isEmpty {
        parts.append(
          String(localized: "\(report.failedConversations.count) chat(s) couldn't be restored.")
        )
      }
      if !report.incompleteSequencerDids.isEmpty {
        parts.append(
          String(localized: "Some servers were unreachable and can be retried later.")
        )
      }
      restoreAllFeedback = parts.joined(separator: " ")
      await loadConversations()
    } catch {
      historyActionError = BackupDiagnosticErrorFormatter.format(error: error).summary
    }
  }
}
