import AuthenticationServices
import CatbirdMLSCore
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// Bluesky chat declaration privacy options
enum ChatPrivacyOption: String, CaseIterable, Identifiable, Sendable {
  case all = "all"
  case following = "following"
  case none = "none"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all:
      return String(localized: "Everyone", comment: "Chat privacy option allowing messages from anyone")
    case .following:
      return String(localized: "People I Follow", comment: "Chat privacy option allowing messages only from followed accounts")
    case .none:
      return String(localized: "No One", comment: "Chat privacy option blocking incoming messages from everyone")
    }
  }
}

/// Settings view for chat-related options and actions
private struct ChatPrivacySettingsRecord {
  var allowIncoming: String
  var allowGroupInvites: String?
  var cid: CIDString?
}

/// The account's `blue.catbird.chat.declaration/self`, whose `allowIncoming` the delivery service enforces.
/// A nil declaration means enrollment hasn't published one yet; this screen never creates it.
private struct EncryptedChatDeclarationRecord {
  var declaration: BlueCatbirdChatDeclaration?
  var cid: CIDString?
}

/// Opt-in and the account grant are separate. The containing screen owns consent.
struct EncryptedChatAccessSection: View {
  @Binding var isOptedIn: Bool
  let busy: Bool
  let missingGrant: Bool
  let allowAccess: () -> Void

  var body: some View {
    Section {
      Toggle(isOn: $isOptedIn) {
        HStack {
          Text("Encrypted Chat")
          if busy {
            ProgressView()
              .controlSize(.small)
          }
        }
      }
      .disabled(busy)
      .settingsControl(.init(rawValue: "messages.encryptedChat"))

      if isOptedIn && missingGrant {
        Button("Allow Encrypted Chat Access") {
          allowAccess()
        }
        .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
        .disabled(busy)
        .accessibilityIdentifier("messages.encryptedChat.allowAccess")
      }
    } header: {
      Text("Encrypted Chat")
    } footer: {
      Text(
        "Encrypted chat is on by default. When it’s off, this account can’t send or receive encrypted messages or get alerts for them. Bluesky direct messages aren’t affected."
      )
    }
  }
}

struct ChatSettingsView: View {
  enum Presentation { case modal, navigation }
  let initialFocus: SettingsControlID?
  let presentation: Presentation

  init(initialFocus: SettingsControlID? = nil, presentation: Presentation = .modal) {
    self.initialFocus = initialFocus
    self.presentation = presentation
  }
  @Environment(AppState.self) private var appState
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @Environment(\.dismiss) private var dismiss
  
  @State private var showingExportData = false
  @State private var showingDeleteAccountAlert = false
  @State private var showingMarkAllReadAlert = false
  @State private var isExporting = false
  @State private var isDeleting = false
  @State private var isMarkingAllRead = false
  @State private var exportedFileURL: URL?
  @State private var errorMessage: String?
  @State private var showingDeletedConfirmation = false
  @State private var privacyEditor: AccountSettingsEditSession<ChatPrivacySettingsRecord>?
  @State private var encryptedPrivacyEditor: AccountSettingsEditSession<EncryptedChatDeclarationRecord>?
  @State private var isOptedIn = false
  @State private var isLoadingOptInStatus = true  // Start as true to prevent onChange during init
  @State private var isTogglingOptIn = false
  @State private var hasLoadedInitialState = false  // Track if we've completed initial load
  @State private var showingTurnOffConfirmation = false
  private let logger = Logger(subsystem: "blue.catbird", category: "ChatSettingsView")
  
  private var requestedFocus: SettingsControlID? {
    guard let initialFocus else { return nil }
    switch privacyEditor?.state {
    case .loadFailed: return .init(rawValue: "privacy.chatRetryLoad")
    case .saveFailed: return .init(rawValue: "privacy.chatRetrySave")
    default: return initialFocus
    }
  }

  private var isFocusReady: Bool {
    switch privacyEditor?.state {
    case .ready, .loadFailed, .saveFailed: true
    default: false
    }
  }

  var body: some View {
    Group {
      if presentation == .modal {
        NavigationStack {
          settingsContent
            .navigationDestination(for: SettingsTarget.self) { target in
              SettingsDestinationView(target: target)
            }
        }
      } else {
        settingsContent
      }
    }
  }

  private var settingsContent: some View {
    SettingsFocusedForm(initialFocus: requestedFocus, isReady: isFocusReady) {
      SettingsScopeSection()
      SettingsPersistenceStatusSection(settings: appState.appSettings)
      encryptedChatSection
      encryptedChatSafetySection
      privacySection
      encryptedChatLinksSection
      if isOptedIn && !isLoadingOptInStatus {
        EncryptedChatSmartReplySection()
      }

        Section {
          Button {
            showingMarkAllReadAlert = true
          } label: {
            HStack {
              Text("Mark All Conversations as Read")
              Spacer()
              if isMarkingAllRead {
                ProgressView()
              }
            }
          }
          .disabled(isMarkingAllRead)
        }

        Section {
          Button {
            exportChatData()
          } label: {
            HStack {
              Text("Export Bluesky Direct Messages")
              Spacer()
              if isExporting {
                ProgressView()
              }
            }
          }
          .disabled(isExporting)

          // chat.bsky.moderation.* requires chat-service admin auth no user session has;
          // the entry point exists for internal debug builds only.
          #if DEBUG
            NavigationLink {
              ChatModerationView()
            } label: {
              Text("Moderation Tools")
            }
          #endif
        } footer: {
          Text("Download a copy of your Bluesky direct messages. Encrypted chats aren’t included.")
        }

        Section {
          Button(role: .destructive) {
            showingDeleteAccountAlert = true
          } label: {
            HStack {
              Text("Delete Bluesky Chat Data")
              Spacer()
              if isDeleting {
                ProgressView()
              }
            }
          }
          .disabled(isDeleting)
        } header: {
          Text("Bluesky Direct Messages")
        } footer: {
          Text("Permanently deletes your Bluesky direct message conversations and messages from Bluesky’s servers and this device. Encrypted chats aren’t affected. This can’t be undone.")
        }
      }
      .navigationTitle("Messages")
      .modifier(ChatSettingsTitleStyle())
      .toolbar {
        if presentation == .modal {
          ToolbarItem(placement: .primaryAction) {
            Button("Done") { dismiss() }
          }
        }
      }
      .alert("Mark All as Read?", isPresented: $showingMarkAllReadAlert) {
        Button("Cancel", role: .cancel) { }
        Button("Mark All as Read") {
          markAllConversationsAsRead()
        }
      } message: {
        Text("All of your conversations will be marked as read.")
      }
      .alert("Delete Bluesky Chat Data?", isPresented: $showingDeleteAccountAlert) {
        Button("Cancel", role: .cancel) { }
        Button("Delete Bluesky Chat Data", role: .destructive) {
          deleteChatAccount()
        }
      } message: {
        Text("This permanently deletes your Bluesky direct message conversations and messages. Encrypted chats aren’t affected. This can’t be undone.")
      }
      .alert("Bluesky Chat Data Deleted", isPresented: $showingDeletedConfirmation) {
        Button("OK", role: .cancel) { dismiss() }
      } message: {
        Text("Your Bluesky direct messages have been deleted.")
      }
      .confirmationDialog(
        "Turn Off Encrypted Chat?",
        isPresented: $showingTurnOffConfirmation,
        titleVisibility: .visible
      ) {
        Button("Turn Off Encrypted Chat", role: .destructive) {
          toggleOptInStatus(false)
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("You won’t send or receive encrypted messages, or get alerts for them, until you turn it back on. Bluesky direct messages aren’t affected.")
      }
      .sheet(isPresented: $showingExportData, onDismiss: {
        cleanupExportedFile()
      }) {
        if let exportedFileURL {
          ChatDataExportView(fileURL: exportedFileURL)
        }
      }
      .alert("Something Went Wrong", isPresented: Binding(
        get: { errorMessage != nil },
        set: { if !$0 { errorMessage = nil } }
      )) {
        Button("OK", role: .cancel) {
          errorMessage = nil
        }
      } message: {
        Text(errorMessage ?? "")
      }
      .task(id: appState.userDID) {
        loadOptInStatus()
      async let coordinatorOpen: Void = checkAccessIfOptedIn()
        async let blueskyLoad: Void = loadPrivacyEditor()
        async let encryptedLoad: Void = loadEncryptedPrivacyEditorIfOptedIn()
        _ = await (coordinatorOpen, blueskyLoad, encryptedLoad)
      }
      .onAppear {
        if hasLoadedInitialState {
          let currentStatus = appState.isMLSRuntimeAllowed
          if currentStatus != isOptedIn {
            isOptedIn = currentStatus
            if currentStatus {
              Task { await loadEncryptedPrivacyEditorIfOptedIn() }
            }
          }
        }
      }
      .onDisappear {
        privacyEditor?.invalidate()
        encryptedPrivacyEditor?.invalidate()
        cleanupExportedFile()
      }
  }

  private var optInBinding: Binding<Bool> {
    Binding(
      get: { isOptedIn },
      set: { newValue in
        // Only process once the stored state has loaded and the value actually changed.
        guard hasLoadedInitialState, newValue != isOptedIn else { return }
        if newValue {
          toggleOptInStatus(true)
        } else {
          // Turning it off stops encrypted chat on this account, so confirm first.
          showingTurnOffConfirmation = true
        }
      }
    )
  }

  private var encryptedChatSection: some View {
    let missingGrant: Bool
    if case .missingOAuthScopes? = appState.spacesEligibility?.reason {
      missingGrant = true
    } else {
      missingGrant = false
    }
    return EncryptedChatAccessSection(
      isOptedIn: optInBinding, busy: isLoadingOptInStatus || isTogglingOptIn, missingGrant: missingGrant
    ) { toggleOptInStatus(true) }
  }

  @ViewBuilder
  private var encryptedChatSafetySection: some View {
    if isOptedIn && !isLoadingOptInStatus {
      Section {
        Toggle(
          "Scan Encrypted Chat Images",
          isOn: Binding(
            get: { appState.appSettings.sensitiveContentScanningEnabled },
            set: { appState.appSettings.sensitiveContentScanningEnabled = $0 }
          )
        )
        .disabled(!appState.appSettings.canEditPersistedSettings)
        .settingsControl(.init(rawValue: "messages.sensitiveContentScanning"))
      } header: {
        Text("Encrypted Chat Safety")
      } footer: {
        Text(
          "Scans decrypted chat images on this device and blurs potentially sensitive photos before you view them. Photos never leave your device."
        )
      }
    }
  }

  @ViewBuilder
  private var encryptedChatLinksSection: some View {
    if isOptedIn && !isLoadingOptInStatus {
      Section {
        NavigationLink {
          ChatCheckupView()
        } label: {
          Label("Chat Checkup", systemImage: "stethoscope")
        }
        .settingsControl(.init(rawValue: "messages.chatCheckup"))

        SettingsLink(
          screen: .accountSecurity,
          summary: "Manage Devices and Chat Backup & Recovery",
          systemImage: "person.fill",
          family: .account,
          control: .init(rawValue: "account.mlsDevices")
        )
      } footer: {
        Text("Chat Checkup finds and fixes problems with encrypted chat on this device. Manage authorized devices and Chat Backup & Recovery in Account.")
      }
    }
  }

  @MainActor
  private func checkAccessIfOptedIn() async {
    guard isOptedIn else { return }
    await appState.recheckChatAccessInSettings()
  }

  /// Reads the per-account MLS opt-in flag stored locally.
  private func loadOptInStatus() {
    isLoadingOptInStatus = true
    isOptedIn = appState.isMLSRuntimeAllowed
    isLoadingOptInStatus = false
    hasLoadedInitialState = true
  }

  @ViewBuilder
  private var privacySection: some View {
    Section {
      if let editor = privacyEditor {
        switch editor.state {
        case .unavailable:
          Text("This account is no longer active. Open Settings for the current account.")
        case .loading:
          ProgressView("Loading chat privacy settings…")
        case .loadFailed:
          Text("Chat privacy settings couldn’t be loaded.")
          Group {
            if let message = editor.errorMessage {
              Text(message)
            } else {
              Text("Try again.")
            }
          }
          .appFont(AppTextRole.footnote)
          .foregroundStyle(.secondary)
          Button("Try Again") { Task { await editor.load() } }
              .settingsControl(.init(rawValue: "privacy.chatRetryLoad"))
        case .ready, .saving, .saveFailed:
          privacyPicker("Bluesky Messages From", groupInvites: false, editor: editor)
            .settingsControl(.init(rawValue: "privacy.messages"))
          privacyPicker("Group Chat Invitations From", groupInvites: true, editor: editor)
            .settingsControl(.init(rawValue: "privacy.groupInvitations"))
          if editor.displayedValue?.allowGroupInvites == nil {
            Text("Group invitations follow your message rule until you save a separate invitation rule.")
              .appFont(AppTextRole.footnote).foregroundStyle(.secondary)
          }
          if editor.state == .saving {
            ProgressView("Saving chat privacy settings…")
          } else if editor.state == .saveFailed {
            Text("This change couldn’t be confirmed. The last loaded rules are shown.")
            Group {
              if let message = editor.errorMessage {
                Text(message)
              } else {
                Text("Try the change again or reload the saved rules.")
              }
            }
            .appFont(AppTextRole.footnote)
            .foregroundStyle(.secondary)
            Button("Try This Change Again") { editor.retrySave() }
                .settingsControl(.init(rawValue: "privacy.chatRetrySave"))
            Button("Reload Saved Rules") { Task { await editor.load() } }
          }
        }
      } else {
        ProgressView("Loading chat privacy settings…")
      }

      if isOptedIn && !isLoadingOptInStatus {
        encryptedPrivacyContent
      }
    } header: {
      Text("Who Can Message You")
    } footer: {
      Text("Choose who can send you Bluesky direct messages, group invitations, and encrypted chat requests. Changes apply to this account.")
    }
    .settingsControl(.init(rawValue: "privacy.chatPrivacy"))
  }

  @ViewBuilder
  private var encryptedPrivacyContent: some View {
    if let editor = encryptedPrivacyEditor {
      switch editor.state {
      case .unavailable:
        Text("This account is no longer active. Open Settings for the current account.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(.secondary)
      case .loading:
        ProgressView("Loading encrypted chat rule…")
      case .loadFailed:
        Text("Couldn’t load who can send encrypted messages.")
        Text(editor.errorMessage ?? "Try again.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(.secondary)
        Button("Try Again") { Task { await editor.load() } }
      case .ready, .saving, .saveFailed:
        if editor.displayedValue?.declaration == nil {
          Text("Encrypted chat hasn’t finished setting up on this account. Open Messages, then come back to choose who can send encrypted requests.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(.secondary)
          Button("Try Again") { Task { await editor.load() } }
        } else {
          encryptedPrivacyPicker(editor: editor)
            .settingsControl(.init(rawValue: "privacy.encryptedMessages"))
        }
        if editor.state == .saving {
          ProgressView("Saving encrypted chat rule…")
        } else if editor.state == .saveFailed {
          Text("This encrypted chat rule change couldn’t be confirmed. The last loaded rule is shown.")
          Text(editor.errorMessage ?? "Try the change again or reload the saved rule.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(.secondary)
          Button("Try This Change Again") { editor.retrySave() }
          Button("Reload Saved Rule") { Task { await editor.load() } }
        }
      }
    } else {
      ProgressView("Loading encrypted chat rule…")
    }
  }

  private func encryptedPrivacyPicker(
    editor: AccountSettingsEditSession<EncryptedChatDeclarationRecord>
  ) -> some View {
    let raw = editor.displayedValue?.declaration?.allowIncoming ?? ""
    return Picker("Encrypted Messages From", selection: Binding(
      get: { raw },
      set: { selection in
        guard editor.canEdit, var value = editor.confirmedValue,
              let current = value.declaration, selection != raw else { return }
        value.declaration = BlueCatbirdChatDeclaration(
          allowIncoming: selection,
          deliveryService: current.deliveryService,
          protocolVersion: current.protocolVersion,
          createdAt: current.createdAt,
          extraFields: current.extraFields
        )
        editor.submit(value)
      }
    )) {
      if ChatPrivacyOption(rawValue: raw) == nil {
        Text("Unsupported Saved Rule").tag(raw)
      }
      ForEach(ChatPrivacyOption.allCases) { Text($0.title).tag($0.rawValue) }
    }
    .disabled(!editor.canEdit)
  }

  @MainActor
  private func loadEncryptedPrivacyEditorIfOptedIn() async {
    guard isOptedIn else {
      encryptedPrivacyEditor?.invalidate()
      encryptedPrivacyEditor = nil
      return
    }
    encryptedPrivacyEditor?.invalidate()
    let state = appState
    let account = state.userDID
    let contextRevision = AppStateManager.shared.settingsAccountContextRevision
    let client = state.atProtoClient
    let editor = AccountSettingsEditSession<EncryptedChatDeclarationRecord>(
      accountDID: account,
      allowEditingAfterSaveFailure: false,
      isCurrentAccount: {
        AppStateManager.shared.lifecycle.userDID == account
          && AppStateManager.shared.settingsAccountContextRevision == contextRevision
          && !state.isTransitioningAccounts
          && state.atProtoClient === client
      },
      load: {
        return try await state.performSettingsAccountOperation {
          guard let client else { throw EncryptedChatSettingsError.notAuthenticated }
          do {
            let (code, output) = try await client.com.atproto.repo.getRecord(input: .init(
              repo: try ATIdentifier(string: account),
              collection: try NSID(nsidString: BlueCatbirdChatDeclaration.typeIdentifier),
              rkey: RecordKey.selfKey
            ))
            guard code == 200, let output,
                  let record = output.value.decoded(BlueCatbirdChatDeclaration.self) else {
              throw EncryptedChatSettingsError.response(code)
            }
            return EncryptedChatDeclarationRecord(declaration: record, cid: output.cid)
          } catch let error as ATProtoError<ComAtprotoRepoGetRecord.Error> where error.error == .recordNotFound {
            return EncryptedChatDeclarationRecord(declaration: nil, cid: nil)
          } catch let error as ATProtoXRPCError where error.error == "RecordNotFound" {
            return EncryptedChatDeclarationRecord(declaration: nil, cid: nil)
          }
        }
      },
      save: { value in
        return try await state.performSettingsAccountOperation {
          guard let client, AppStateManager.shared.lifecycle.userDID == account,
                AppStateManager.shared.settingsAccountContextRevision == contextRevision,
                !state.isTransitioningAccounts, state.atProtoClient === client else {
            throw EncryptedChatSettingsError.accountChanged
          }
          guard let declaration = value.declaration, let cid = value.cid else {
            throw EncryptedChatSettingsError.notSetUp
          }
          let (code, output) = try await client.com.atproto.repo.putRecord(input: .init(
            repo: try ATIdentifier(string: account),
            collection: try NSID(nsidString: BlueCatbirdChatDeclaration.typeIdentifier),
            rkey: RecordKey.selfKey,
            record: .record(declaration),
            swapRecord: .value(cid)
          ))
          guard code == 200, let output else { throw EncryptedChatSettingsError.response(code) }
          return EncryptedChatDeclarationRecord(declaration: declaration, cid: output.cid)
        }
      }
    )
    encryptedPrivacyEditor = editor
    await editor.load()
  }

  private func privacyPicker(
    _ title: LocalizedStringKey, groupInvites: Bool,
    editor: AccountSettingsEditSession<ChatPrivacySettingsRecord>
  ) -> some View {
    let raw = groupInvites
      ? (editor.displayedValue?.allowGroupInvites ?? editor.displayedValue?.allowIncoming ?? "")
      : (editor.displayedValue?.allowIncoming ?? "")
    return Picker(title, selection: Binding(
      get: { raw },
      set: { selection in
        guard editor.canEdit, var value = editor.confirmedValue, selection != raw else { return }
        if groupInvites { value.allowGroupInvites = selection } else { value.allowIncoming = selection }
        editor.submit(value)
      }
    )) {
      if ChatPrivacyOption(rawValue: raw) == nil {
        Text("Unsupported Saved Rule").tag(raw)
      }
      ForEach(ChatPrivacyOption.allCases) { Text($0.title).tag($0.rawValue) }
    }
    .disabled(!editor.canEdit)
  }

  @MainActor
  private func loadPrivacyEditor() async {
    privacyEditor?.invalidate()
    let state = appState
    let account = state.userDID
    let contextRevision = AppStateManager.shared.settingsAccountContextRevision
    let client = state.atProtoClient
    let editor = AccountSettingsEditSession<ChatPrivacySettingsRecord>(
      accountDID: account,
      allowEditingAfterSaveFailure: false,
      isCurrentAccount: {
        AppStateManager.shared.lifecycle.userDID == account
          && AppStateManager.shared.settingsAccountContextRevision == contextRevision
          && !state.isTransitioningAccounts
          && state.atProtoClient === client
      },
      load: {
        return try await state.performSettingsAccountOperation {
          guard let client else { throw ChatPrivacySettingsError.notAuthenticated }
          do {
            let (code, output) = try await client.com.atproto.repo.getRecord(input: .init(
              repo: try ATIdentifier(string: account),
              collection: ChatBskyActorDeclaration.typeNSID,
              rkey: RecordKey.selfKey
            ))
            guard code == 200, let output,
                  let record = output.value.decoded(ChatBskyActorDeclaration.self) else {
              throw ChatPrivacySettingsError.response(code)
            }
            return ChatPrivacySettingsRecord(allowIncoming: record.allowIncoming,
              allowGroupInvites: record.allowGroupInvites, cid: output.cid)
          } catch let error as ATProtoError<ComAtprotoRepoGetRecord.Error> where error.error == .recordNotFound {
            return ChatPrivacySettingsRecord(allowIncoming: "following", allowGroupInvites: "following", cid: nil)
          } catch let error as ATProtoXRPCError where error.error == "RecordNotFound" {
            return ChatPrivacySettingsRecord(allowIncoming: "following", allowGroupInvites: "following", cid: nil)
          }
        }
      },
      save: { value in
        return try await state.performSettingsAccountOperation {
          guard let client, AppStateManager.shared.lifecycle.userDID == account,
                AppStateManager.shared.settingsAccountContextRevision == contextRevision,
                !state.isTransitioningAccounts, state.atProtoClient === client else {
            throw ChatPrivacySettingsError.accountChanged
          }
          let (code, output) = try await client.com.atproto.repo.putRecord(input: .init(
            repo: try ATIdentifier(string: account),
            collection: ChatBskyActorDeclaration.typeNSID,
            rkey: RecordKey.selfKey,
            record: .record(ChatBskyActorDeclaration(allowIncoming: value.allowIncoming,
              allowGroupInvites: value.allowGroupInvites)),
            swapRecord: value.cid.map { .value($0) }
          ))
          guard code == 200, let output else { throw ChatPrivacySettingsError.response(code) }
          return ChatPrivacySettingsRecord(allowIncoming: value.allowIncoming,
            allowGroupInvites: value.allowGroupInvites, cid: output.cid)
        }
      }
    )
    privacyEditor = editor
    await editor.load()
  }

  private func toggleOptInStatus(_ optIn: Bool) {
    guard !isTogglingOptIn else {
      logger.debug("Ignoring toggle - already in progress")
      return
    }

    Task {
      let userDID = appState.userDID

      await MainActor.run {
        isTogglingOptIn = true
      }

      do {
        if optIn {
          logger.info("Initializing MLS via unified SDK (Spaces eligibility + PQ device enrollment)...")
          // Turning it on is the user's choice and stays on: a failure or an ineligible account
          // is reported, never stored as an opt-out.
          try await appState.optInToMLSChat(using: webAuthenticationSession)
          if let eligibility = appState.spacesEligibility, !eligibility.eligible {
            throw ChatSettingsOptInError.ineligible(eligibility.userMessage)
          }
          logger.info("Successfully enabled MLS chat for account: \(userDID.prefix(20))...")
        } else {
          try await appState.optOutOfMLSChat()
          logger.info("Disabled MLS chat for account: \(userDID.prefix(20))...")
        }
        await MainActor.run {
          isOptedIn = optIn
          isTogglingOptIn = false
        }
        await loadEncryptedPrivacyEditorIfOptedIn()
      } catch is CancellationError {
        isTogglingOptIn = false
        isOptedIn = appState.isMLSRuntimeAllowed
      } catch {
        isOptedIn = appState.isMLSRuntimeAllowed
        logger.error("Failed to toggle opt-in status: \(error.localizedDescription)")
        await MainActor.run {
          isTogglingOptIn = false
          errorMessage =
            optIn
            ? (UserFacingError.message(for: error, action: "turn on encrypted chat")
              ?? String(localized: "Couldn’t turn on encrypted chat. Please try again.", comment: "Error when turning encrypted chat on fails"))
            : (UserFacingError.message(for: error, action: "turn off encrypted chat")
              ?? String(localized: "Couldn’t turn off encrypted chat. Please try again.", comment: "Error when turning encrypted chat off fails"))
        }
      }
    }
  }

  private func markAllConversationsAsRead() {
    Task {
      isMarkingAllRead = true
      let bskySuccess = await appState.chatManager.markAllConversationsAsRead()
      let mlsSuccess = await appState.markAllMLSConversationsAsRead()
      let success = bskySuccess && mlsSuccess
      isMarkingAllRead = false
      if success {
        appState.toastManager.show(
          ToastItem(
            message: String(
              localized: "All conversations marked as read",
              comment: "Toast confirmation after marking all chat conversations as read"
            )
          )
        )
      } else {
        appState.chatManager.errorState = nil
        errorMessage = String(
          localized: "Couldn’t mark your conversations as read. Try again.",
          comment: "Error message when marking all conversations as read fails"
        )
      }
    }
  }

  private func exportChatData() {
    Task {
      isExporting = true
      let data = await appState.chatManager.exportChatAccountData()
      isExporting = false
      guard let data else {
        appState.chatManager.errorState = nil
        errorMessage = String(
          localized: "Couldn’t export your Bluesky direct messages. Try again.",
          comment: "Error message when exporting Bluesky chat data fails"
        )
        return
      }
      cleanupExportedFile()
      let stamp = Date().formatted(.iso8601.year().month().day())
      do {
        let fileURL = try SensitiveTempFileStore.shared.writeProtectedData(
          data,
          prefix: "bluesky-chat-export-\(stamp)",
          fileExtension: "jsonl"
        )
        exportedFileURL = fileURL
        showingExportData = true
      } catch {
        logger.error("Failed to write chat export: \(error.localizedDescription)")
        errorMessage = String(
          localized: "Couldn’t save your exported messages. Try again.",
          comment: "Error message when writing exported chat data file fails"
        )
      }
    }
  }

  private func cleanupExportedFile() {
    guard let url = exportedFileURL else { return }
    exportedFileURL = nil
    SensitiveTempFileStore.shared.removeFile(at: url)
  }

  private func deleteChatAccount() {
    Task {
      isDeleting = true
      let success = await appState.chatManager.deleteChatAccount()
      isDeleting = false
      if success {
        showingDeletedConfirmation = true
      } else {
        appState.chatManager.errorState = nil
        errorMessage = String(
          localized: "Couldn’t delete your Bluesky chat data. Try again.",
          comment: "Error message when deleting Bluesky chat account fails"
        )
      }
    }
  }
}

private enum ChatPrivacySettingsError: LocalizedError {
  case notAuthenticated, accountChanged, response(Int)
  var errorDescription: String? {
    switch self {
    case .notAuthenticated:
      String(localized: "Sign in to load chat privacy settings.", comment: "Error when loading chat privacy settings while signed out")
    case .accountChanged:
      String(localized: "The account changed. Open these settings again.", comment: "Error when active account switches while editing chat privacy settings")
    case .response:
      String(localized: "Chat privacy settings couldn’t be confirmed. Try again.", comment: "Error when chat privacy settings request fails")
    }
  }
}

private enum EncryptedChatSettingsError: LocalizedError {
  case notAuthenticated, accountChanged, notSetUp, response(Int)
  var errorDescription: String? {
    switch self {
    case .notAuthenticated:
      String(localized: "Sign in to load your encrypted chat rule.", comment: "Error when loading encrypted chat privacy rule while signed out")
    case .accountChanged:
      String(localized: "The account changed. Open these settings again.", comment: "Error when active account switches while editing encrypted chat privacy rule")
    case .notSetUp:
      String(localized: "Encrypted chat hasn’t finished setting up on this account.", comment: "Error when saving encrypted chat rule before enrollment completes")
    case .response:
      String(localized: "Your encrypted chat rule couldn’t be confirmed. Try again.", comment: "Error when saving encrypted chat privacy rule fails")
    }
  }
}

private struct ChatSettingsTitleStyle: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

/// View for sharing or saving an exported chat data file
struct ChatDataExportView: View {
  let fileURL: URL
  @Environment(\.dismiss) private var dismiss

  private var fileSize: Int64? {
    (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: Space.xl) {
        Image(systemName: "square.and.arrow.up.circle")
          .appFont(size: 64)
          .foregroundStyle(.tint)
          .accessibilityHidden(true)

        Text("Chat Data Exported")
          .appFont(AppTextRole.title2)
          .fontWeight(.semibold)

        Text("Your chat data is ready. Share it or save it to Files.")
          .multilineTextAlignment(.center)
          .foregroundStyle(.secondary)

        VStack(spacing: Space.md) {
          if let fileSize {
            Text("File size: \(fileSize.formatted(.byteCount(style: .file)))", comment: "Exported chat data file size label (%@ = formatted byte count)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }

          ShareLink(item: fileURL) {
            Label("Share Export File", systemImage: "square.and.arrow.up")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.catbird(.primary, fullWidth: true))
        }

        Spacer()
      }
      .padding()
      .navigationTitle("Export Complete")
      .modifier(ChatSettingsTitleStyle())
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

private enum ChatSettingsOptInError: UserFacingLocalizedError {
  case ineligible(String)

  var errorDescription: String? {
    switch self {
    case .ineligible(let message):
      return message
    }
  }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    ChatSettingsView()
        .environment(AppStateManager.shared)
  }
}
#endif
