import AuthenticationServices
import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

/// New conversation screen. On iOS, "Message" picks a person and opens the chat screen for
/// them, where a visible switch picks an encrypted chat or a Bluesky DM before the first
/// message. On macOS the kind is picked on a second screen. The two kinds are separate
/// conversations; nothing is converted, and the kind never changes after the first message.
struct NewConversationView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  /// A person picked before the screen opened, for example from a profile.
  let preselectedRecipient: NewConversationRecipient?
  /// Optional prefill launching directly into Encrypted Group creation (from 1:1 DM, Circle, or List).
  let initialGroupPrefill: EncryptedGroupPrefill?

  init(
    preselectedRecipient: NewConversationRecipient? = nil,
    initialGroupPrefill: EncryptedGroupPrefill? = nil
  ) {
    self.preselectedRecipient = preselectedRecipient
    self.initialGroupPrefill = initialGroupPrefill
    if initialGroupPrefill != nil {
      self._mode = State(initialValue: .catbirdGroup)
    }
  }

  private struct InviteRoutingPayload: Identifiable {
    let id = UUID()
    let accountDID: String
    let conversationId: String
    let groupTitle: String
    let inviteLink: MLSInviteRoutingLink
    let directMembers: [MLSParticipantViewModel]
    let scopedMembers: [MLSParticipantViewModel]
    let excludedAllowIncomingNone: [MLSParticipantViewModel]
    let excludedBlocked: [MLSParticipantViewModel]
    let initialNote: String?
  }

  // MARK: - State

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var kindModel: NewConversationKindModel?
  @State private var didApplyPreselection = false
  @State private var showingIntroduction = false
  @State private var showingChatSettingsPointer = false
  @State private var showingChatSettings = false
  @State private var groupCapabilities: [String: MLSChatCapabilityStatus] = [:]
  @State private var smartSplit: MLSGroupSmartSplitResult = .empty
  @State private var isResolvingSmartSplit = false
  @State private var smartSplitTask: Task<Void, Never>?
  @State private var truncatedOverflowCount = 0
  @State private var inviteRoutingPayload: InviteRoutingPayload?
  @State private var pendingOpenAfterRouting: (accountDID: String, conversationId: String)?

  @State private var introductionText = ""
  @State private var invitationNotes: MLSGroupInvitationNotes?
  @State private var directDraft: MLSDirectComposeDraft?
  @State private var mode: ConversationMode = .bluesky
  @State private var step: Step = .selectContacts
  @State private var selectedDIDs: Set<String> = []
  @State private var selectionOrder: [String] = []
  @State private var selectedProfiles: [String: MLSParticipantViewModel] = [:]
  @State private var groupName = ""
  @State private var isCreating = false
  @State private var creationProgress = ""
  @State private var creationTask: Task<Void, Never>?
  @State private var showingError = false
  @State private var errorTitle = String(
    localized: "Couldn’t Start Conversation",
    comment: "Default alert title when starting a conversation fails"
  )
  @State private var errorMessage: String?
  @State private var isCheckingExisting = false
  @State private var pendingGroupCreation: PendingGroupCreationStatus?
  @State private var isMutatingPendingGroup = false

  private let logger = Logger(subsystem: "blue.catbird", category: "NewConversation")

  enum ConversationMode: String, CaseIterable {
    case bluesky = "Message"
    case blueskyGroup = "Bluesky Group"
    case catbirdGroup = "Encrypted Group"

    var title: LocalizedStringKey {
      switch self {
      case .bluesky:
        return "Message"
      case .blueskyGroup:
        return "Bluesky Group"
      case .catbirdGroup:
        return "Encrypted Group"
      }
    }
  }

  enum Step {
    case selectContacts
    case configureGroup
    case creating
  }

  /// Encrypted groups are offered only when encrypted chat is on, so a new user is not shown a
  /// dead end. A screen opened straight into encrypted group creation keeps its mode.
  private var availableModes: [ConversationMode] {
    ConversationMode.allCases.filter { $0 != .catbirdGroup || mlsEnabled || mode == .catbirdGroup }
  }

  private var mlsEnabled: Bool {
    appState.isMLSRuntimeAllowed
  }

  private var navigationTitle: String {
    switch (mode, step) {
    case (.bluesky, _):
      return kindModel == nil
        ? String(localized: "New Message", comment: "Navigation title when picking a contact for a new message")
        : String(localized: "Start a Conversation", comment: "Navigation title when choosing conversation type")
    case (.blueskyGroup, .selectContacts):
      return String(localized: "Add Participants", comment: "Navigation title when selecting group chat participants")
    case (.blueskyGroup, .configureGroup):
      return String(localized: "Group Details", comment: "Navigation title when naming and configuring a group chat")
    case (.blueskyGroup, .creating):
      return String(localized: "Creating Group", comment: "Navigation title while group creation is in progress")
    case (.catbirdGroup, .selectContacts):
      return mlsEnabled
        ? String(localized: "Add Participants", comment: "Navigation title when selecting group chat participants")
        : String(localized: "Encrypted Groups", comment: "Navigation title when encrypted chat opt-in gate is shown")
    case (.catbirdGroup, .configureGroup):
      return String(localized: "Group Details", comment: "Navigation title when naming and configuring a group chat")
    case (.catbirdGroup, .creating):
      return String(localized: "Creating Group", comment: "Navigation title while group creation is in progress")
    }
  }

  private var orderedSelectedParticipants: [MLSParticipantViewModel] {
    selectionOrder.compactMap { selectedProfiles[$0] }
  }

  // MARK: - Body

  var body: some View {
    NavigationStack {
      ZStack {
        if let invitationNotes {
          MLSGroupInvitationNotesView(batch: invitationNotes) {
            openEncryptedConversation(invitationNotes.conversationID)
          }
        } else {
          VStack(spacing: 0) {
            segmentedPicker
            if let pendingGroupCreation, mode == .catbirdGroup {
              MLSPendingGroupCreationBanner(
                status: pendingGroupCreation,
                isBusy: isMutatingPendingGroup || isCreating,
                onRetry: { Task { await retryPendingMLSGroup(pendingGroupCreation) } },
                onCancel: { Task { await cancelPendingMLSGroup(pendingGroupCreation) } }
              )
              .padding(.horizontal, 16)
              .padding(.vertical, 8)
            }
            mainContent
          }
        }

        if isCreating {
          creationOverlay
        }
      }
      .sheet(isPresented: $showingIntroduction) {
        MLSIntroSheet(
          onContinue: { respondToIntroduction(session: $0) },
          onNotNow: { respondToIntroduction(session: nil) }
        )
        .presentationDetents([.large])
      }
      .sheet(isPresented: $showingChatSettings) {
        ChatSettingsView()
          .applyAppStateEnvironment(appState)
      }
      .alert("Encrypted Chat Is Off", isPresented: $showingChatSettingsPointer) {
        Button("Open Chat Settings") { showingChatSettings = true }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Turn on encrypted chat in Settings > Messages to start an encrypted chat.")
      }
      .task {
        guard !didApplyPreselection else { return }
        didApplyPreselection = true
        if let prefill = initialGroupPrefill {
          applyGroupPrefill(prefill)
        } else if let preselectedRecipient {
          await pick(preselectedRecipient)
        }
      }
      .sheet(item: $directDraft) { draft in
        MLSDirectComposeView(draft: draft) { conversationID in
          openEncryptedConversation(conversationID)
        }
      }
      .sheet(item: $inviteRoutingPayload, onDismiss: finishInviteRouting) { payload in
        MLSInviteRoutingSheet(
          groupTitle: payload.groupTitle,
          inviteLink: payload.inviteLink,
          directMembers: payload.directMembers,
          recipients: payload.scopedMembers,
          excludedAllowIncomingNone: payload.excludedAllowIncomingNone,
          excludedBlocked: payload.excludedBlocked,
          initialNote: payload.initialNote,
          onOpenGroup: { inviteRoutingPayload = nil }
        )
        .applyAppStateEnvironment(appState)
      }
      .navigationTitle(
        invitationNotes == nil
          ? navigationTitle
          : String(localized: "Invitation Notes", comment: "Navigation title when sending individual encrypted group invitation notes")
      )
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          if invitationNotes != nil {
            EmptyView()
          } else if step == .configureGroup {
            Button("Back") {
              Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
                step = .selectContacts
              }
            }
          } else {
            Button("Cancel") {
              creationTask?.cancel()
              dismiss()
            }
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          if invitationNotes == nil { confirmationButton }
        }
      }
      .alert(errorTitle, isPresented: $showingError) {
        Button("OK", role: .cancel) {}
      } message: {
        if let errorMessage {
          Text(errorMessage)
        }
      }
      .onDisappear {
        creationTask?.cancel()
        smartSplitTask?.cancel()
      }
      .onChange(of: selectionOrder) { _, _ in
        if mode == .catbirdGroup {
          scheduleSmartSplitResolution()
        }
      }
      .onChange(of: mode) { _, _ in
        creationTask?.cancel()
        smartSplitTask?.cancel()
        kindModel = nil
        groupCapabilities = [:]
        smartSplit = .empty
        truncatedOverflowCount = 0
        step = .selectContacts
        selectedDIDs.removeAll()
        selectionOrder.removeAll()
        selectedProfiles.removeAll()
        groupName = ""
      }
      .onChange(of: appState.userDID) { _, _ in
        dismiss()
        invitationNotes = nil
        inviteRoutingPayload = nil
        pendingOpenAfterRouting = nil
        introductionText = ""
        directDraft = nil
        kindModel = nil
        groupCapabilities = [:]
        smartSplit = .empty
        truncatedOverflowCount = 0
        creationTask?.cancel()
        smartSplitTask?.cancel()
        step = .selectContacts
        selectedDIDs.removeAll()
        selectionOrder.removeAll()
        selectedProfiles.removeAll()
        groupName = ""
      }
    }
  }

  // MARK: - Segmented Picker

  @ViewBuilder
  private var segmentedPicker: some View {
    Picker("Type", selection: $mode) {
      ForEach(availableModes, id: \.self) { m in
        Text(m.title).tag(m)
      }
    }
    .pickerStyle(.segmented)
    .padding(.horizontal)
    .padding(.vertical, 8)
  }

  // MARK: - Main Content

  @ViewBuilder
  private var mainContent: some View {
    switch (mode, step) {
    case (.bluesky, _):
      if let kindModel {
        ConversationKindChooserView(
          model: kindModel,
          onChoose: { kind in
            creationTask = Task { await kindModel.choose(kind, handlers: kindHandlers) }
          },
          onChangePerson: { self.kindModel = nil }
        )
      } else {
        ContactSearchList(
          selectionMode: .single,
          showMLSStatus: false,
          requiresBlueskyMessageability: false,
          selectedDIDs: .constant([]),
          selectionOrder: .constant([]),
          selectedProfiles: .constant([:]),
          onSingleSelect: { profile in await pick(NewConversationRecipient(profile: profile)) }
        )
      }

    case (.blueskyGroup, .selectContacts):
      ContactSearchList(
        selectionMode: .multi,
        showMLSStatus: false,
        selectedDIDs: $selectedDIDs,
        selectionOrder: $selectionOrder,
        selectedProfiles: $selectedProfiles
      )
      .safeAreaInset(edge: .bottom) {
        selectionActionBar
      }

    case (.blueskyGroup, .configureGroup):
      GroupConfigView(
        groupName: $groupName,
        participants: orderedSelectedParticipants,
        kind: .bluesky,
        onEditSelection: {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            step = .selectContacts
          }
        }
      )

    case (.blueskyGroup, .creating):
      Color.clear

    case (.catbirdGroup, .selectContacts) where mlsEnabled:
      if let eligibility = appState.spacesEligibility, !eligibility.eligible {
        MLSSpacesRequiredGateView(
          eligibility: eligibility,
          onReauthorizeScopes: { present in
            await appState.reauthorizeSpacesForMLS(present: present)
          },
          onRefreshCheck: {
            try? await appState.initializeMLS()
          }
        )
      } else {
        ContactSearchList(
          selectionMode: .multi,
          showMLSStatus: true,
          allowSmartSplitSelection: true,
          selectedDIDs: $selectedDIDs,
          selectionOrder: $selectionOrder,
          selectedProfiles: $selectedProfiles,
          onMLSCapabilityChange: { did, status in groupCapabilities[did] = status }
        )
        .safeAreaInset(edge: .bottom) {
          selectionActionBar
        }
      }

    case (.catbirdGroup, .selectContacts):
      MLSOptInGateView(
        onStayInStandardDMs: {
          Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
            mode = .bluesky
          }
        }
      )
    case (.catbirdGroup, .configureGroup):
      GroupConfigView(
        groupName: $groupName,
        participants: orderedSelectedParticipants,
        kind: .mls,
        introduction: $introductionText,
        smartSplit: smartSplit,
        isResolvingSmartSplit: isResolvingSmartSplit,
        truncatedOverflowCount: truncatedOverflowCount,
        onEditSelection: {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            step = .selectContacts
          }
        }
      )

    case (.catbirdGroup, .creating):
      Color.clear
    }
  }

  // MARK: - Selection Action Bar

  private var canContinueSelection: Bool {
    if mode == .catbirdGroup {
      return true
    }
    return !selectedDIDs.isEmpty
  }

  @ViewBuilder
  private var encryptedGroupMembershipNotice: some View {
    if mode == .catbirdGroup, !selectedDIDs.isEmpty {
      if isResolvingSmartSplit {
        HStack(spacing: Space.xs) {
          ProgressView()
            .controlSize(.mini)
          Text("Checking encrypted chat and invite settings…", comment: "Progress notice while resolving viewer-aware Smart Split")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        HStack(spacing: Space.xs) {
          if !smartSplit.directNativeInvite.isEmpty {
            CatbirdBadge(
              Text("\(smartSplit.directNativeInvite.count) direct", comment: "Smart Split pill for directly invited contacts"),
              systemImage: "lock.fill",
              tone: .success
            )
          }
          if !smartSplit.scopedInviteLink.isEmpty {
            CatbirdBadge(
              Text("\(smartSplit.scopedInviteLink.count) via invite link", comment: "Smart Split pill for contacts routed to scoped invite link"),
              systemImage: "link",
              tone: .accent
            )
          }
          let excludedCount = smartSplit.excludedAllowIncomingNone.count + smartSplit.excludedBlocked.count
          if excludedCount > 0 {
            CatbirdBadge(
              Text("\(excludedCount) excluded", comment: "Smart Split pill for excluded contacts"),
              systemImage: "hand.raised",
              tone: .neutral
            )
          }
          Spacer(minLength: 0)
        }
        .accessibilityIdentifier("newConversation.smartSplitSummary")
      }
    }
  }

  @ViewBuilder
  private var selectionActionBar: some View {
    let isBlueskyGroup = mode == .blueskyGroup

    VStack(spacing: Space.sm) {
      encryptedGroupMembershipNotice
      HStack {
        if !selectedDIDs.isEmpty {
          Label {
            Text(
              "\(selectedDIDs.count) selected",
              comment: "Count of selected contacts in new group bar (%lld = selected count)"
            )
          } icon: {
            Image(systemName: "person.3")
          }
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
        } else if mode == .catbirdGroup {
          Label("Pick people now, or start empty and share an invite link", systemImage: "link.badge.plus")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        } else {
          Label("Select at least one person", systemImage: "person.badge.plus")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        Spacer()
      }

      Button {
        if !isBlueskyGroup && selectedDIDs.isEmpty {
          creationTask = Task { await createMLSGroup() }
        } else {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            step = .configureGroup
          }
          if !isBlueskyGroup {
            scheduleSmartSplitResolution()
          }
        }
      } label: {
        Group {
          if !isBlueskyGroup && selectedDIDs.isEmpty {
            Text("Create Empty Group & Get Link", comment: "Primary CTA for 0-member solo encrypted group creation")
          } else if selectedDIDs.isEmpty {
            Text("Continue")
          } else {
            Text(
              "Continue (\(selectedDIDs.count))",
              comment: "Continue button showing selected contact count (%lld = selected count)"
            )
          }
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.primary, fullWidth: true, isLoading: isCheckingExisting || isCreating))
      .disabled(!canContinueSelection || isCheckingExisting || isCreating)
      .accessibilityIdentifier(
        !isBlueskyGroup && selectedDIDs.isEmpty
          ? "newConversation.createEmptyGroup"
          : "newConversation.continueSelection"
      )
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .catbirdGlass(.regular, in: Rectangle())
    .overlay(alignment: .top) { CatbirdHairline() }
  }

  // MARK: - Confirmation Button

  @ViewBuilder
  private var confirmationButton: some View {
    switch (mode, step) {
    // Contact selection steps expose a dedicated bottom action bar (`selectionActionBar`),
    // so omit a duplicate top-right "Next" button to avoid competing CTAs.
    case (.blueskyGroup, .configureGroup):
      Button("Create") {
        Task { await createBlueskyGroup() }
      }
      .disabled(isCreating || groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      .appFont(AppTextRole.body.weight(.semibold))
    case (.catbirdGroup, .configureGroup):
      Button("Create") {
        creationTask = Task { await createMLSGroup() }
      }
      .disabled(isCreating || pendingGroupCreation != nil)
      .appFont(AppTextRole.body.weight(.semibold))
    default:
      EmptyView()
    }
  }

  // MARK: - Creation Overlay

  @ViewBuilder
  private var creationOverlay: some View {
    let isBlueskyGroup = mode == .blueskyGroup

    ZStack {
      Color.black.opacity(0.4)
        .ignoresSafeArea()

      VStack(spacing: Space.lg) {
        ZStack {
          Circle()
            .fill((isBlueskyGroup ? Color.accentColor : Color.green).opacity(0.2))
            .frame(width: 80, height: 80)
          Image(systemName: isBlueskyGroup ? "person.3.fill" : "lock.shield.fill")
            .font(.system(size: 36))
            .foregroundColor(isBlueskyGroup ? .accentColor : .green)
            .catbirdSymbolPulse()
        }

        VStack(spacing: Space.sm) {
          Group {
            if isBlueskyGroup {
              Text("Creating Group Chat")
            } else {
              Text("Creating Secure Group")
            }
          }
          .appFont(AppTextRole.title3)
          .fontWeight(.semibold)
          .foregroundColor(.white)
          Text(creationProgress)
            .appFont(AppTextRole.callout)
            .foregroundColor(.white.opacity(0.8))
            .multilineTextAlignment(.center)
        }

        ProgressView()
          .tint(.white)
          .scaleEffect(1.2)
      }
      .padding(32)
      .catbirdGlass(.clear, in: Radius.md.shape)
      .catbirdForcedDarkTheme()
      .shadow(radius: 20)
    }
  }

  // MARK: - Bluesky Group Creation

  @MainActor
  private func createBlueskyGroup() async {
    errorTitle = String(localized: "Couldn’t Create Group", comment: "Alert title when creating a group chat fails")
    guard !selectedDIDs.isEmpty else {
      errorMessage = String(localized: "Select at least one person.", comment: "Validation error when no group members are selected")
      showingError = true
      return
    }

    let trimmedName = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else {
      errorMessage = String(localized: "Enter a name for the group.", comment: "Validation error when group name is blank")
      showingError = true
      return
    }

    isCreating = true
    step = .creating
    creationProgress = String(localized: "Creating group chat…", comment: "Progress message while creating a Bluesky group chat")

    if let convoId = await appState.chatManager.startGroupConversation(
      memberDIDs: Array(selectedDIDs),
      name: trimmedName
    ) {
      logger.info("Successfully created Bluesky group conversation")
      isCreating = false
      openBlueskyConversation(convoId)
    } else {
      logger.error("Failed to create Bluesky group conversation")
      // Show the specific reason here; the sheet hides the Messages tab's alert
      errorMessage =
        appState.chatManager.errorState.flatMap {
          UserFacingError.message(
            for: $0,
            action: String(
              localized: "create the group chat", comment: "Action phrase when creating a Bluesky group chat fails")
          )
        }
        ?? String(
          localized: "Couldn’t create the group chat. Please try again.",
          comment: "Fallback error when creating a Bluesky group chat fails"
        )
      appState.chatManager.errorState = nil
      showingError = true
      step = .configureGroup
      isCreating = false
    }
  }

  // MARK: - Bluesky DM Creation

  // MARK: - Conversation Kind

  @MainActor
  private func selectChatTab() {
    #if os(iOS)
    let navigation = sceneContext.navigationManager
    navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
    navigation.tabSelection?(AppNavigationManager.chatTabIndex)
    #endif
  }

  @MainActor
  private func openBlueskyConversation(_ conversationID: String) {
    dismiss()
    selectChatTab()
    #if os(iOS)
    sceneContext.navigationManager.navigate(
      to: .conversation(conversationID), in: AppNavigationManager.chatTabIndex)
    #else
    sceneContext.navigationManager.targetConversationId = conversationID
    #endif
  }

  @MainActor
  private func openEncryptedConversation(_ conversationID: String) {
    dismiss()
    selectChatTab()
    sceneContext.navigationManager.targetMLSConversationId = conversationID
  }

  @MainActor
  private func pick(_ recipient: NewConversationRecipient) async {
    #if os(iOS)
    // Straight to the chat screen for this person: the kind is a visible switch there,
    // and their existing conversation opens from it. Nothing waits here.
    MLSDirectDraftRoute.rememberRecipient(recipient, accountDID: appState.userDID)
    dismiss()
    selectChatTab()
    sceneContext.navigationManager.targetMLSConversationId =
      MLSDirectDraftRoute.selectionID(recipientDID: recipient.did)
    #else
    let model = NewConversationKindModel(
      recipient: recipient,
      checkCapability: { did, force in
        await MLSChatCapabilityResolver.shared.capability(for: did, forceRefresh: force)
      },
      selfReadiness: { [appState] in
        EncryptedChatSelfReadiness.evaluate(
          runtimeAllowed: appState.isMLSRuntimeAllowed,
          userTurnedOff: ExperimentalSettings.shared.isMLSUserDisabled(for: appState.userDID),
          eligibilityProblem: appState.spacesEligibility.flatMap { $0.eligible ? nil : $0.userMessage }
        )
      }
    )
    kindModel = model
    await model.load()
    #endif
  }

  private var kindHandlers: NewConversationKindHandlers {
    NewConversationKindHandlers(
      startEncrypted: { recipient in
        selectedProfiles[recipient.did] = recipient.participant
        await handleDirectMLSMessage(participantDid: recipient.did)
      },
      startBluesky: { recipient in await startBlueskyConversation(did: recipient.did) },
      presentIntroduction: { showingIntroduction = true },
      presentChatSettingsPointer: { showingChatSettingsPointer = true },
      presentAccountNotEligible: { message in
        errorTitle = String(localized: "Encrypted Chat Unavailable", comment: "Alert title when account is not eligible for encrypted chat")
        errorMessage = message
        showingError = true
      }
    )
  }

  /// The introduction from the encrypted chat option. Continue turns encrypted chat on; the
  /// user then picks the kind again. Not now records the opt-out. Neither starts a chat.
  private func respondToIntroduction(session: WebAuthenticationSession?) {
    showingIntroduction = false
    let accountDID = appState.userDID
    Task { @MainActor in
      guard appState.userDID == accountDID else { return }
      if let session {
        do {
          try await appState.optInToMLSChat(using: session)
        } catch {
          logger.error("Encrypted chat setup from the new conversation screen failed")
        }
      } else {
        do {
          try await appState.optOutOfMLSChat()
        } catch {
          logger.error(
            "Encrypted chat opt-out from the new conversation screen failed: \(error.localizedDescription, privacy: .public)"
          )
          errorTitle = String(
            localized: "Couldn’t Disable Encrypted Chat", comment: "Alert title when opting out of encrypted chat fails"
          )
          errorMessage =
            UserFacingError.message(
              for: error,
              action: String(
                localized: "turn off encrypted chat", comment: "Action phrase when opting out of encrypted chat fails")
            )
            ?? String(
              localized: "Couldn’t turn off encrypted chat. Try again.",
              comment: "Fallback error when opting out of encrypted chat fails")
          showingError = true
        }
      }
    }
  }

  @MainActor
  private func startBlueskyConversation(did: String) async {
    logger.debug("Starting Bluesky conversation")
    let accountDID = appState.userDID
    if let existing = await appState.chatManager.existingProfileConversation(
      with: did, expectedViewerDID: accountDID) {
      guard !Task.isCancelled, appState.userDID == accountDID else { return }
      openBlueskyConversation(existing.id)
      return
    }
    let canMessage = await appState.chatManager.canMessage(members: [accountDID, did])
    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    guard canMessage == true else {
      errorTitle = String(localized: "Bluesky DM Unavailable", comment: "Alert title when recipient cannot receive Bluesky DMs")
      errorMessage = canMessage == false
        ? String(
            localized: "This person isn’t accepting new Bluesky DMs.",
            comment: "Error message when recipient's privacy settings disallow Bluesky DMs"
          )
        : String(
            localized: "Couldn’t check whether this person accepts Bluesky DMs. Try again.",
            comment: "Error message when checking Bluesky DM availability fails"
          )
      showingError = true
      return
    }
    if let convoId = await appState.chatManager.startConversationWith(
      userDID: did
    ) {
      guard !Task.isCancelled, appState.userDID == accountDID else { return }
      openBlueskyConversation(convoId)
    } else {
      // Show the specific reason here; the sheet hides the Messages tab's alert
      errorTitle = String(
        localized: "Couldn’t Start Conversation", comment: "Alert title when starting a conversation fails")
      errorMessage =
        appState.chatManager.errorState.flatMap {
          UserFacingError.message(
            for: $0,
            action: String(
              localized: "start this conversation", comment: "Action phrase when starting a Bluesky conversation fails")
          )
        }
        ?? String(
          localized: "Couldn’t start this conversation. Please try again.",
          comment: "Fallback error when starting a Bluesky conversation fails"
        )
      appState.chatManager.errorState = nil
      showingError = true
    }
  }

  // MARK: - MLS Direct Message (1:1)

  @MainActor
  private func handleDirectMLSMessage(participantDid: String) async {
    let accountDID = appState.userDID
    errorTitle = String(localized: "Couldn’t Start Conversation", comment: "Alert title when starting a conversation fails")

    isCheckingExisting = true
    defer { isCheckingExisting = false }

    guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
      guard !Task.isCancelled else { return }
      errorMessage = appState.spacesEligibility.flatMap { $0.eligible ? nil : $0.userMessage }
        ?? String(
          localized: "Encrypted chat isn’t ready on this device yet. Try again in a moment.",
          comment: "Error when encrypted chat engine is not initialized yet"
        )
      showingError = true
      return
    }

    if let existing = await ExistingConversationFinder.encryptedDirect(with: participantDid, appState: appState) {
      guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
      ExistingConversationFinder.revealIfHidden(existing.id, accountDID: accountDID)
      openEncryptedConversation(existing.id)
      return
    }

    // Say so before they write anything: the delivery service refuses every new chat from a
    // device that another of the account's devices has not approved yet.
    if await MLSDirectChatStart.isAwaitingApproval(coordinator) {
      guard !Task.isCancelled, appState.userDID == accountDID else { return }
      errorTitle = String(localized: "Encrypted Chat Unavailable", comment: "Alert title when account is not eligible for encrypted chat")
      errorMessage = ChatFailureMessage.pendingDeviceText
      showingError = true
      return
    }

    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    var draft = MLSDirectComposeDraftStore.open(
      accountDID: accountDID,
      recipientDID: participantDid
    )
    // Carry the profile they just picked, so the conversation opens with a name and avatar.
    if let profile = selectedProfiles[participantDid], !draft.submitted {
      draft.recipientHandle = profile.handle
      draft.recipientDisplayName = profile.displayName
      draft.recipientAvatarURL = profile.avatarURL
      MLSDirectComposeDraftStore.save(draft)
    }
    #if os(iOS)
    // Open the conversation itself; the chat is created when the first message is sent.
    dismiss()
    selectChatTab()
    sceneContext.navigationManager.targetMLSConversationId =
      MLSDirectDraftRoute.selectionID(recipientDID: participantDid)
    #else
    directDraft = draft
    #endif
  }

  // MARK: - Smart Split & Prefill

  @MainActor
  private func applyGroupPrefill(_ prefill: EncryptedGroupPrefill) {
    mode = .catbirdGroup
    groupName = prefill.initialTitle
    truncatedOverflowCount = prefill.truncatedCount
    selectedDIDs.removeAll()
    selectionOrder.removeAll()
    selectedProfiles.removeAll()
    for participant in prefill.participants where participant.id != appState.userDID {
      if selectedDIDs.insert(participant.id).inserted {
        selectionOrder.append(participant.id)
        selectedProfiles[participant.id] = participant
      }
    }
    if mlsEnabled {
      step = prefill.participants.isEmpty ? .selectContacts : .configureGroup
      scheduleSmartSplitResolution()
    }
  }

  @MainActor
  private func scheduleSmartSplitResolution() {
    smartSplitTask?.cancel()
    let didsSnapshot = selectionOrder
    let viewerDID = appState.userDID
    guard !didsSnapshot.isEmpty else {
      smartSplit = .empty
      isResolvingSmartSplit = false
      return
    }
    isResolvingSmartSplit = true
    smartSplitTask = Task { @MainActor in
      let resolved = await MLSGroupInviteEligibilityResolver.resolve(
        dids: didsSnapshot,
        viewerDID: viewerDID,
        client: appState.atProtoClient
      )
      guard !Task.isCancelled, selectionOrder == didsSnapshot, appState.userDID == viewerDID else {
        return
      }
      smartSplit = resolved
      isResolvingSmartSplit = false
    }
  }

  // MARK: - MLS Group Creation

  @MainActor
  private func finishInviteRouting() {
    guard let pending = pendingOpenAfterRouting else { return }
    pendingOpenAfterRouting = nil
    inviteRoutingPayload = nil
    guard AppStateManager.shared.lifecycle.userDID == pending.accountDID else { return }
    openEncryptedConversation(pending.conversationId)
  }

  @MainActor
  private func createMLSGroup() async {
    guard !isCreating, pendingGroupCreation == nil, inviteRoutingPayload == nil else { return }
    isCreating = true
    defer { isCreating = false }
    let accountDID = appState.userDID
    let selectedOrderSnapshot = selectionOrder
    let profilesSnapshot = selectedProfiles
    let rawNameSnapshot = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
    let noteSnapshot = introductionText
    errorTitle = String(localized: "Couldn’t Create Group", comment: "Alert title when creating a group chat fails")

    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
      guard !Task.isCancelled else { return }
      errorMessage = appState.spacesEligibility.flatMap { $0.eligible ? nil : $0.userMessage }
        ?? String(
          localized: "Encrypted chat isn’t ready on this device yet. Try again in a moment.",
          comment: "Error when encrypted chat engine is not initialized yet"
        )
      showingError = true
      return
    }

    if await MLSDirectChatStart.isAwaitingApproval(mlsCoordinator) {
      guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
      errorMessage = ChatFailureMessage.pendingDeviceText
      showingError = true
      return
    }

    guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
    step = .creating

    creationProgress = String(localized: "Checking invite eligibility…", comment: "Progress message while running Smart Split before group creation")
    let resolvedSplit = await MLSGroupInviteEligibilityResolver.resolve(
      dids: selectedOrderSnapshot,
      viewerDID: accountDID,
      client: appState.atProtoClient
    )
    smartSplit = resolvedSplit

    guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }

    // If contacts were selected but every single one was excluded (blocked or allowIncoming == none),
    // explain clearly rather than silently creating an empty group.
    if !selectedOrderSnapshot.isEmpty && resolvedSplit.totalEligibleCount == 0 {
      errorMessage = String(
        localized: "None of the selected people can be invited to an encrypted group right now based on their privacy or block settings.",
        comment: "Error shown when every selected member was excluded by Smart Split"
      )
      showingError = true
      step = .configureGroup
      return
    }

    let eligibleParticipants = (resolvedSplit.directNativeInvite + resolvedSplit.scopedInviteLink)
      .compactMap { profilesSnapshot[$0] }
    let effectiveTitle = MLSGroupTitleHelper.effectiveTitle(
      customTitle: rawNameSnapshot,
      participants: eligibleParticipants
    )
    let inviterHandle = appState.currentUserProfile?.handle.description

    let conversationID = UUID().uuidString.lowercased()
    do {
      creationProgress = String(localized: "Setting up secure group…", comment: "Progress message while creating an encrypted group")
      let created: CatbirdMLSCore.ConversationRow
      do {
        created = try await mlsCoordinator.createGroup(
          conversationId: conversationID,
          sequencerDid: appState.defaultMLSSequencerDID,
          memberDids: resolvedSplit.directNativeInvite,
          title: effectiveTitle,
          description: nil
        )
      } catch {
        let hasPending = (try? await mlsCoordinator.pendingGroupCreationStatus(conversationId: conversationID)) != nil
        if !hasPending,
           AppState.isDeviceNotRegisteredError(error),
           await appState.attemptUnregisteredMLSDeviceReenrollment(using: mlsCoordinator, force: true) == .reenrolled
        {
          guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
          creationProgress = String(
            localized: "Reconnected device. Setting up secure group…",
            comment: "Progress message when retrying group creation after automatic device reconnection"
          )
          created = try await mlsCoordinator.createGroup(
            conversationId: conversationID,
            sequencerDid: appState.defaultMLSSequencerDID,
            memberDids: resolvedSplit.directNativeInvite,
            title: effectiveTitle,
            description: nil
          )
        } else {
          throw error
        }
      }
      guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
      pendingGroupCreation = nil

      // Solo creation (0 contacts): mint default open link and show inline "Invite People" hero banner.
      if selectedOrderSnapshot.isEmpty {
        creationProgress = String(localized: "Creating invite link…", comment: "Progress message while minting open invite link for solo encrypted group")
        let link: InviteLinkInfo?
        do {
          link = try await mlsCoordinator.createInviteLink(
            CreateInviteLinkInput(
              conversationId: created.conversationId,
              mode: .open,
              allowedDids: nil,
              maxUses: nil,
              expiresAt: nil,
              replaceInviteLinkId: nil,
              previewTitle: effectiveTitle,
              previewDescription: nil,
              inviterHandle: inviterHandle
            )
          )
        } catch {
          logger.error("Failed to create solo invite link for \(created.conversationId, privacy: .public): \(String(describing: error), privacy: .public)")
          link = nil
        }
        await appState.loadMLSConversations()
        guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
        if let link, link.inviteUrl != nil {
          MLSSoloGroupInviteBannerStore.shared.store(link, for: created.conversationId)
        } else {
          appState.toastManager.show(ToastItem(message: MLSInviteLinkDefaults.linkUnavailableAfterCreation))
        }
        openEncryptedConversation(created.conversationId)
        return
      }

      // Mixed / Private Invite Link branch: mint allowedDids-scoped link and launch MLSInviteRoutingSheet.
      if !resolvedSplit.scopedInviteLink.isEmpty {
        creationProgress = String(localized: "Creating private invite link…", comment: "Progress message while minting private invite link for selected contacts")
        let sortedScoped = resolvedSplit.scopedInviteLink.sorted()
        let scopedLink: InviteLinkInfo?
        do {
          scopedLink = try await mlsCoordinator.createInviteLink(
            CreateInviteLinkInput(
              conversationId: created.conversationId,
              mode: .open,
              allowedDids: sortedScoped,
              maxUses: UInt32(sortedScoped.count),
              expiresAt: MLSInviteLinkDefaults.defaultScopedLinkExpiry(),
              replaceInviteLinkId: nil,
              previewTitle: effectiveTitle,
              previewDescription: nil,
              inviterHandle: inviterHandle
            )
          )
        } catch {
          logger.error("Failed to create scoped invite link for \(created.conversationId, privacy: .public): \(String(describing: error), privacy: .public)")
          scopedLink = nil
        }
        await appState.loadMLSConversations()
        guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
        if let scopedLink, let inviteLink = MLSInviteRoutingLink(scopedLink) {
          if resolvedSplit.directNativeInvite.isEmpty {
            // Keep the link accessible in the thread banner until someone joins so
            // opening the empty group still gives 1-tap copy/share/DM access.
            MLSSoloGroupInviteBannerStore.shared.store(scopedLink, for: created.conversationId)
          }
          let resolveProfile: (String) -> MLSParticipantViewModel = { did in
            profilesSnapshot[did] ?? MLSParticipantViewModel(id: did, handle: did, displayName: nil, avatarURL: nil)
          }
          pendingOpenAfterRouting = (accountDID: accountDID, conversationId: created.conversationId)
          inviteRoutingPayload = InviteRoutingPayload(
            accountDID: accountDID,
            conversationId: created.conversationId,
            groupTitle: effectiveTitle,
            inviteLink: inviteLink,
            directMembers: resolvedSplit.directNativeInvite.map(resolveProfile),
            scopedMembers: resolvedSplit.scopedInviteLink.map(resolveProfile),
            excludedAllowIncomingNone: resolvedSplit.excludedAllowIncomingNone.map(resolveProfile),
            excludedBlocked: resolvedSplit.excludedBlocked.map(resolveProfile),
            initialNote: noteSnapshot
          )
          return
        }
        appState.toastManager.show(ToastItem(message: MLSInviteLinkDefaults.linkUnavailableAfterCreation))
        openEncryptedConversation(created.conversationId)
        return
      }

      // All direct native invite branch: optionally show legacy invitation notes or open directly.
      if !noteSnapshot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        let notes = MLSGroupInvitationNotes(
          accountDID: accountDID,
          conversationID: created.conversationId,
          recipients: resolvedSplit.directNativeInvite.sorted(),
          text: noteSnapshot
        )
        invitationNotes = notes
        MLSGroupInvitationNotesStore.save(notes)
        return
      }

      creationProgress = String(localized: "Finalizing…", comment: "Progress message while finalizing encrypted group creation")
      await appState.loadMLSConversations()

      guard !Task.isCancelled, AppStateManager.shared.lifecycle.userDID == accountDID else { return }
      logger.info("Successfully created MLS conversation \(created.conversationId)")
      openEncryptedConversation(created.conversationId)
    } catch {
      guard !Task.isCancelled, !(error is CancellationError), AppStateManager.shared.lifecycle.userDID == accountDID else { return }
      logger.error("Failed to create MLS conversation: \(String(describing: error), privacy: .public)")
      let pending = try? await mlsCoordinator.pendingGroupCreationStatus(conversationId: conversationID)
      if let pending {
        pendingGroupCreation = pending
      }
      errorMessage = ChatFailureMessage.text(
        for: error,
        context: .createEncryptedGroup,
        pendingStatus: pending
      )
      showingError = true
      step = selectedOrderSnapshot.isEmpty ? .selectContacts : .configureGroup
    }
  }

  @MainActor
  private func retryPendingMLSGroup(_ pending: PendingGroupCreationStatus) async {
    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return }
    isMutatingPendingGroup = true
    defer { isMutatingPendingGroup = false }
    if pending.lastErrorCode == "DeviceNotRegistered"
      || ChatFailureMessage.serverRefusalCode(in: pending.lastServerRefusal) == "DeviceNotRegistered"
    {
      _ = await appState.attemptUnregisteredMLSDeviceReenrollment(using: mlsCoordinator, force: true)
    }
    do {
      if let created = try await mlsCoordinator.retryPendingGroupCreation(conversationId: pending.conversationId) {
        pendingGroupCreation = nil
        await appState.loadMLSConversations()
        logger.info("Recovered pending MLS group creation \(created.conversationId)")
        dismiss()
      } else {
        pendingGroupCreation = try? await mlsCoordinator.pendingGroupCreationStatus(conversationId: pending.conversationId)
      }
    } catch {
      let updatedPending = try? await mlsCoordinator.pendingGroupCreationStatus(conversationId: pending.conversationId)
      pendingGroupCreation = updatedPending
      errorMessage = ChatFailureMessage.text(
        for: error,
        context: .retryEncryptedGroup,
        pendingStatus: updatedPending
      )
      showingError = true
    }
  }

  @MainActor
  private func cancelPendingMLSGroup(_ pending: PendingGroupCreationStatus) async {
    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return }
    isMutatingPendingGroup = true
    defer { isMutatingPendingGroup = false }
    do {
      _ = try await mlsCoordinator.cancelPendingGroupCreation(conversationId: pending.conversationId)
      pendingGroupCreation = nil
    } catch {
      errorMessage = ChatFailureMessage.text(
        for: error,
        context: .cancelEncryptedGroup,
        pendingStatus: pending
      )
      showingError = true
    }
  }
}
