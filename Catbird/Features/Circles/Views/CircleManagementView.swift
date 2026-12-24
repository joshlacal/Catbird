import OSLog
import SwiftUI
import Petrel
import PetrelCatbird

/// View for managing an existing Circle's settings, mute preference, and members.
/// Owner-only controls (member list, add/remove member, delete Circle) are strictly hidden from non-owner members.
struct CircleManagementView: View {
  let circle: CircleSummary

  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession

  @State private var viewModel: CircleManagementViewModel?
  @State private var ownerHandle: String?
  @State private var membersToAdd: [AppBskyActorDefs.ProfileViewBasic] = []
  /// Hydrated profiles for the member roster, keyed by DID string.
  @State private var memberProfiles: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
  @State private var showingAddMemberSheet = false
  @State private var memberToRemove: DID?
  @State private var showingDeleteConfirmation = false
  @State private var showingRemoveConfirmation = false
  @State private var isAuthorizingActivation = false
  @State private var showingRotateConfirmation = false
  @State private var showingUpgradeSheet = false
  @State private var showingBackupSetup = false
  /// People waiting for the owner's yes before they join an encrypted Circle.
  @State private var pendingAdd: CirclePendingAdd?
  @State private var showingConfirmMembers = false
  @State private var ineligibleAddMessages: [String] = []
  @State private var encryptedGroupPrefill: EncryptedGroupPrefill?
  @State private var pendingOverflowPrefill: EncryptedGroupPrefill?

  private var activeViewModel: CircleManagementViewModel? {
    guard let model = viewModel, model.userDID == appState.userDID else { return nil }
    return model
  }

  var body: some View {
    NavigationStack {
      Form {
        circleInfoSection

        if let vm = activeViewModel, vm.canManageMembers {
          CircleMemberListNotices(
            viewModel: vm, profiles: memberProfiles,
            onCheckList: { showingConfirmMembers = true },
            onReload: { Task { await reloadMemberList(for: vm) } },
            onReplaceKey: { changeMembers(for: vm) { await $0.replaceKeyNow() } },
            onAdd: { pendingAdd = CirclePendingAdd(dids: [$0]) },
            onRemoveFromServerList: { did in changeMembers(for: vm) { await $0.removeFromServerList(did: did) } },
            onRestore: { did in changeMembers(for: vm) { await $0.restoreMember(did: did) } },
            onRemove: { did in
              memberToRemove = did
              showingRemoveConfirmation = true
            }
          )
          encryptionSection(vm: vm)
          membersSection(vm: vm)
          disclosuresSection(vm: vm)
          deleteSection
        }

        if let vm = activeViewModel {
          operationStateSection(vm: vm)
        }
      }
      .disabled(isAuthorizingActivation)
      .scrollContentBackground(.hidden)
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle("Circle Settings")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") {
            dismiss()
          }
          .accessibilityLabel("Done managing circle")
        }
      }
      .task(id: appState.userDID) {
        let currentDID = appState.userDID
        if viewModel?.userDID != currentDID {
          viewModel = nil
          ownerHandle = nil
          membersToAdd = []
          memberProfiles = [:]
          memberToRemove = nil
          ineligibleAddMessages = []
          encryptedGroupPrefill = nil
          pendingOverflowPrefill = nil
          pendingAdd = nil
          showingConfirmMembers = false
        }
        guard !currentDID.isEmpty else { return }
        if viewModel == nil {
          let vm = CircleManagementViewModel(
            circle: circle,
            service: appState.circleService,
            userDID: currentDID
          )
          self.viewModel = vm
          await vm.loadMembers()
          guard vm.userDID == appState.userDID else { return }
          await vm.loadEncryptionState()
          guard vm.userDID == appState.userDID else { return }
          vm.reconcileOnAppear()
          await hydrateMemberProfiles()
          showingConfirmMembers = vm.rosterToConfirm != nil
        }
        await resolveOwnerHandle()
      }
      .sheet(isPresented: $showingAddMemberSheet, onDismiss: confirmPendingMembers) {
        CircleMemberPickerView(
          selection: $membersToAdd,
          excludedDIDs: Set((activeViewModel?.members ?? []).map { $0.didString() }),
          disclosure: addMemberDisclosure(vm: activeViewModel)
        )
      }
      .sheet(
        item: $pendingAdd, onDismiss: { membersToAdd = [] },
        content: { pending in
          if let model = activeViewModel {
            CircleAddMembersSheet(
              dids: pending.dids, profiles: memberProfiles, seesEarlierPosts: model.historyForNewMembers,
              includesRemovedMember: pending.dids.contains(where: model.wasRemoved),
              onCancel: { pendingAdd = nil },
              onAdd: { includeMissedPosts in
                pendingAdd = nil
                addMembers(pending.dids, includeMissedPosts: includeMissedPosts)
              }
            )
          }
        }
      )
      .sheet(isPresented: $showingConfirmMembers) {
        if let model = activeViewModel, let roster = model.rosterToConfirm {
          CircleConfirmMembersSheet(
            circleName: model.circle.name, roster: roster, profiles: memberProfiles,
            onCancel: { showingConfirmMembers = false },
            onConfirm: { included, newMembersSeeHistory in
              showingConfirmMembers = false
              changeMembers(for: model) {
                await $0.confirmMembers(including: included, newMembersSeeHistory: newMembersSeeHistory)
              }
            }
          )
        }
      }
      .sheet(isPresented: $showingUpgradeSheet) {
        if let vm = activeViewModel {
          upgradeSheet(vm: vm)
        }
      }
      .sheet(isPresented: $showingBackupSetup, onDismiss: {
          Task { await activeViewModel?.loadEncryptionState() }
      }) {
        NavigationStack {
          LabyrinthSettingsAndRestoreView(
            coordinator: appState.mlsCoordinator,
            currentDeviceId: appState.resolvedMLSDeviceID()
          )
          .id(appState.mlsCoordinator?.accountDidHash)
          .task {
            if appState.mlsCoordinator == nil, appState.isMLSRuntimeAllowed {
              _ = await appState.getOrOpenMLSCoordinator()
            }
          }
          .catbirdSheetToolbar(cancelTitle: "Done", onCancel: {
            showingBackupSetup = false
          })
        }
        .environment(appState)
        .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      }
      .sheet(item: $encryptedGroupPrefill) { prefill in
        NewConversationView(initialGroupPrefill: prefill)
          .platformAgeProtected(.groupMessaging)
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
      }
      .alert(
        "Group Member Limit",
        isPresented: Binding(
          get: { pendingOverflowPrefill != nil },
          set: { if !$0 { pendingOverflowPrefill = nil } }
        )
      ) {
        Button("Cancel", role: .cancel) { pendingOverflowPrefill = nil }
        Button("Continue with 99 Members") {
          if let prefill = pendingOverflowPrefill {
            pendingOverflowPrefill = nil
            encryptedGroupPrefill = prefill
          }
        }
      } message: {
        if let overflow = pendingOverflowPrefill?.truncatedCount {
          Text(
            "Encrypted groups support up to 99 other members. The first 99 members from \(circle.name) will be selected (\(overflow) omitted).",
            comment: "Alert when starting an encrypted group from CircleManagementView with more than 99 members"
          )
        }
      }
      .alert(CircleManagementCopy.rotateKeyNow, isPresented: $showingRotateConfirmation) {
        Button(CircleManagementCopy.rotateKeyNow) {
          Task {
            guard let model = activeViewModel, await authorizeEncryption(for: model) else { return }
            await model.rotateKeyNow()
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(CircleManagementCopy.rotateKeyConfirmation)
      }
      .confirmationDialog(
        "Remove Member",
        isPresented: $showingRemoveConfirmation,
        presenting: memberToRemove
      ) { did in
        Button("Remove Member", role: .destructive) {
          Task {
            guard let model = activeViewModel else { return }
            if model.circle.isEncrypted, !(await authorizeEncryption(for: model)) { return }
            _ = try? await model.removeMember(did: did)
            await noteAttention(for: model)
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text(CircleManagementCopy.removeMemberDisclosure)
      }
      .confirmationDialog(
        "Delete Circle",
        isPresented: $showingDeleteConfirmation
      ) {
        Button("Delete Circle", role: .destructive) {
          Task {
            do {
              try await viewModel?.deleteCircle()
              dismiss()
            } catch {
              // Errors are surfaced in viewModel.state -> operationStateSection
            }
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Are you sure you want to delete this Circle? All posts and memberships in this Space will be permanently removed.")
      }
    }
  }

  // MARK: - Sections

  private var ownerSubtitleText: String {
    let isOwner = circle.owner.didString() == appState.userDID
    let handle = ownerHandle ?? (isOwner ? appState.currentUserProfile?.handle.description : nil)
    if isOwner {
      if let handle, !handle.isEmpty {
        return String(
          localized: "Owned by you (@\(handle))",
          comment: "Circle settings owner label when the signed-in user owns the Circle — %1$@ is their handle."
        )
      }
      return String(localized: "Owned by you", comment: "Circle settings owner label when the signed-in user owns the Circle.")
    }
    if let handle, !handle.isEmpty {
      return String(
        localized: "Owner: @\(handle)",
        comment: "Circle settings owner label — %1$@ is the owner's handle."
      )
    }
    return String(localized: "Private Circle", comment: "Fallback Circle owner label while handle resolves.")
  }

  @MainActor
  private func resolveOwnerHandle() async {
    if circle.owner.didString() == appState.userDID,
       let handle = appState.currentUserProfile?.handle.description, !handle.isEmpty {
      ownerHandle = handle
      return
    }
    if let resolved = await appState.circleOwnerHandleResolver(circle.owner), !resolved.isEmpty {
      ownerHandle = resolved
    }
  }

  @ViewBuilder
  private var circleInfoSection: some View {
    Section("Circle") {
      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          Text(circle.name)
            .appFont(AppTextRole.headline)
          if circle.isEncrypted {
            CatbirdBadge("End-to-end encrypted", systemImage: "lock.fill", tone: .success)
          }
        }
        Text(ownerSubtitleText)
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }

      if let vm = activeViewModel {
        Toggle(isOn: Binding(
          get: { vm.isMuted },
          set: { newValue in
            Task { try? await vm.setMuted(newValue) }
          }
        )) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Mute Circle")
            Text("Hides posts from unified feed and silences notifications. You can still open this Circle directly.")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(.secondary)
          }
        }
        .accessibilityLabel("Mute Circle")
        .accessibilityHint("Toggles muting of this Circle from unified feeds and notifications")
      }
    }
  }

  @ViewBuilder
  private func membersSection(vm: CircleManagementViewModel) -> some View {
    Section {
      if vm.members.isEmpty {
        Text("No additional members yet.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
      } else {
        ForEach(vm.members, id: \.self) { did in
          let memberDisplay = memberProfiles[did.didString()].map { $0.displayName ?? "@\($0.handle)" } ?? did.didString()
          HStack(spacing: 12) {
            if let profile = memberProfiles[did.didString()] {
              AsyncProfileImage(
                url: URL(string: profile.avatar?.uriString() ?? ""),
                displayName: profile.displayName,
                handle: profile.handle.description,
                size: 36,
                did: profile.did.didString(),
                labels: profile.labels
              )
              VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: profile.displayName ?? "@\(profile.handle)")
                  .appFont(AppTextRole.subheadline).fontWeight(.medium)
                  .lineLimit(1)
                Text(verbatim: "@\(profile.handle)")
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            } else {
              AsyncProfileImage(url: nil, size: 36)
              Text(verbatim: did.didString())
                .appFont(AppTextRole.subheadline)
                .lineLimit(1)
                .truncationMode(.middle)
            }
            Spacer()
            if let badge = vm.pendingBadge(for: did) {
              Text(badge)
                .appFont(AppTextRole.caption)
                .foregroundStyle(.orange)
                .accessibilityLabel(badge)
            }
            if let permissions = vm.memberPermissions.first(where: { $0.did == did }),
               !permissions.read || !permissions.write {
              Group {
                if permissions.read {
                  Text("Read only", comment: "Member permission badge indicating read-only access in a Circle.")
                } else if permissions.write {
                  Text("Write only", comment: "Member permission badge indicating write-only access in a Circle.")
                } else {
                  Text("No access", comment: "Member permission badge indicating no access in a Circle.")
                }
              }
                .appFont(AppTextRole.caption)
                .foregroundStyle(.secondary)
            }
            CatbirdIconButton(
              systemImage: "minus",
              label: Text(
                "Remove member \(memberDisplay)",
                comment: "Accessibility label for button to remove a member from a Circle — %1$@ is the member's name, @handle, or DID."
              ),
              kind: .destructive,
              size: .sm
            ) {
              memberToRemove = did
              showingRemoveConfirmation = true
            }
            .disabled(!vm.canChangeMembers)
            .accessibilityHint("Removes member from this Circle")
          }
        }
      }

      Button {
        membersToAdd = []
        showingAddMemberSheet = true
      } label: {
        Label("Add Members", systemImage: "person.badge.plus")
      }
      .disabled(vm.members.count >= 150 || !vm.canChangeMembers)
      .accessibilityLabel("Add Members")
      .accessibilityHint("Search for people to add to this Circle")

      Button {
        startEncryptedGroupFromMembers(vm.members)
      } label: {
        Label("Start Encrypted Group", systemImage: "lock.shield.fill")
      }
      .accessibilityIdentifier("circleManagement.startEncryptedGroup")

      ForEach(ineligibleAddMessages, id: \.self) { message in
        Label(message, systemImage: "lock.slash")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }

      if vm.circle.isEncrypted && vm.hasOpenChanges {
        Button(CircleManagementCopy.retryNow) {
          Task {
            guard await authorizeEncryption(for: vm) else { return }
            await vm.retryPendingNow()
          }
        }
        .disabled(vm.state == .submitting)
        .accessibilityLabel(CircleManagementCopy.retryNow)
      }
    } header: {
      Text(
        "Members (\(vm.members.count)/150)",
        comment: "Section header showing current Circle member count out of maximum 150 — %1$lld is the current member count."
      )
    }
  }

  /// Encrypted: the history toggle and manual rotation. Plaintext: the D17
  /// upgrade row (or its resume row after an interrupted upgrade).
  @ViewBuilder
  private func encryptionSection(vm: CircleManagementViewModel) -> some View {
    if vm.circle.isEncrypted {
      Section {
        Toggle(isOn: Binding(
          get: { vm.historyForNewMembers },
          set: { newValue in
            Task { await vm.setHistoryForNewMembers(newValue) }
          }
        )) {
          VStack(alignment: .leading, spacing: 2) {
            Text(CircleManagementCopy.historyToggleLabel)
            Text(addMemberDisclosure(vm: vm))
              .appFont(AppTextRole.caption2)
              .foregroundStyle(.secondary)
          }
        }
        .disabled(vm.isWritingHistorySetting || vm.verifiedRoster == nil)
        .accessibilityLabel(CircleManagementCopy.historyToggleLabel)

        Button(CircleManagementCopy.rotateKeyNow) {
          showingRotateConfirmation = true
        }
        .disabled(!vm.canRotateKeyNow)
        .accessibilityLabel(CircleManagementCopy.rotateKeyNow)
      }
    } else if let availability = vm.encryptionAvailability, !vm.encryptionAvailable {
      Section {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text(CircleManagementCopy.availabilityHint(for: availability, flow: .upgrade))
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))

          if availability == .notEnrolled {
            Button(CircleManagementCopy.setupEncryptedBackupsCTA) {
              showingBackupSetup = true
            }
            .buttonStyle(.catbird(.tonal, size: .sm))
            .accessibilityIdentifier("circleManagement.setupEncryptedBackups")
          }
        }
      }
    } else if vm.hasIncompleteUpgrade {
      Section {
        Button(CircleManagementCopy.upgradeIncomplete) {
          runUpgrade(vm: vm)
        }
        .disabled(vm.state == .submitting || isAuthorizingActivation)
        .accessibilityLabel(CircleManagementCopy.upgradeIncomplete)
      }
    } else {
      Section {
        Button {
          Task {
            guard await authorizeEncryption(for: vm) else { return }
            await vm.prepareUpgrade()
            guard activeViewModel === vm else { return }
            showingUpgradeSheet = true
          }
        } label: {
          Label(CircleManagementCopy.upgradeToEncrypted, systemImage: "lock")
        }
        .disabled(vm.state == .submitting || isAuthorizingActivation || !vm.encryptionAvailable)
        .accessibilityLabel(CircleManagementCopy.upgradeToEncrypted)
      }
    }
  }

  /// Lists the members a dry-run wrap could not carry over before the owner
  /// confirms the upgrade.
  private func upgradeSheet(vm: CircleManagementViewModel) -> some View {
    NavigationStack {
      List {
        if let blocked = vm.upgradeBlockedReason {
          Label(blocked, systemImage: "exclamationmark.triangle.fill")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.orange)
        }
        ForEach(vm.upgradeIneligible, id: \.did) { entry in
          Label(vm.ineligibleMessage(for: entry.did), systemImage: "lock.slash")
            .appFont(AppTextRole.subheadline)
        }
      }
      .navigationTitle(CircleManagementCopy.upgradeToEncrypted)
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            showingUpgradeSheet = false
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(CircleManagementCopy.upgradeToEncrypted) {
            showingUpgradeSheet = false
            runUpgrade(vm: vm)
          }
          .fontWeight(.semibold)
          .disabled(!vm.canConfirmUpgrade)
        }
      }
    }
  }

  private func addMemberDisclosure(vm: CircleManagementViewModel?) -> String {
    guard let vm, vm.circle.isEncrypted, !vm.historyForNewMembers else {
      return CircleManagementCopy.addMemberDisclosure
    }
    return CircleManagementCopy.historyOffAddConfirmation
  }

  @ViewBuilder
  private func disclosuresSection(vm: CircleManagementViewModel) -> some View {
    Section("Privacy & Data Disclosures") {
      VStack(alignment: .leading, spacing: 8) {
        Label {
          Text(addMemberDisclosure(vm: vm))
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
        } icon: {
          Image(systemName: "clock.arrow.circlepath")
            .foregroundStyle(Color.accentColor)
        }

        Label {
          Text(CircleManagementCopy.removeMemberDisclosure)
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
        } icon: {
          Image(systemName: "exclamationmark.shield")
            .foregroundStyle(.orange)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("Circle privacy and membership disclosures")
    }
  }

  @ViewBuilder
  private var deleteSection: some View {
    Section {
      Button(role: .destructive) {
        showingDeleteConfirmation = true
      } label: {
        HStack {
          Spacer()
          Text("Delete Circle")
            .fontWeight(.semibold)
          Spacer()
        }
      }
      .accessibilityLabel("Delete Circle")
      .accessibilityHint("Permanently deletes this Circle Space")
    }
  }

  @ViewBuilder
  private func operationStateSection(vm: CircleManagementViewModel) -> some View {
    switch vm.state {
    case .submitting:
      Section {
        HStack {
          ProgressView()
            .padding(.trailing, 8)
          Text("Updating Circle...")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
        }
      }
    case .failed(let message):
      Section {
        Label(message, systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(.red)
          .appFont(AppTextRole.subheadline)
      }
    case .upgradeIncomplete(let message):
      Section {
        Button {
          runUpgrade(vm: vm)
        } label: {
          Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .appFont(AppTextRole.subheadline)
        }
        .disabled(isAuthorizingActivation)
      }
    case .activationFailed(let message):
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Label {
            Text(
              "AppView activation failed: \(message)",
              comment: "Error message when Circle AppView activation fails — %1$@ is the failure reason."
            )
          } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
          }
            .foregroundStyle(.orange)
            .appFont(AppTextRole.subheadline)
          Button("Retry Activation") {
            guard !isAuthorizingActivation else { return }
            isAuthorizingActivation = true
            Task {
              defer { isAuthorizingActivation = false }
              var startedRetry = false
              do {
                let currentDID = appState.userDID
                guard currentDID == vm.userDID,
                      appStateManager.lifecycle.userDID == currentDID,
                      let did = try? DID(didString: currentDID) else {
                  throw GatewayPermissionError.stateChanged
                }
                try await ensurePermission(for: vm, encrypted: vm.circle.isEncrypted)
                try await CircleAppViewAuthCoordinator.shared.ensureAuthorization(
                  did: did, using: webAuthenticationSession
                )
                guard appStateManager.lifecycle.userDID == currentDID else {
                  throw GatewayPermissionError.stateChanged
                }
                startedRetry = true
                try await vm.retryActivation()
              } catch is CancellationError, GatewayPermissionError.cancelled, GatewayPermissionError.stateChanged {
                // Keep the existing Space available for another authorization attempt.
              } catch {
                if !startedRetry {
                  Logger(subsystem: "blue.catbird", category: "CircleManagement")
                    .error("Failed to authorize Circle activation retry: \(error.localizedDescription, privacy: .public)")
                  if let message = (error as? CircleError)?.userFacingMessage(
                    action: String(localized: "activate this Circle", comment: "Action phrase when retrying Circle activation fails")
                  ) ?? UserFacingError.message(
                    for: error,
                    action: String(localized: "activate this Circle", comment: "Action phrase when retrying Circle activation fails")
                  ) {
                    vm.state = .activationFailed(message: message)
                  }
                }
              }
            }
          }
          .buttonStyle(.catbird(.tonal, size: .md))
          .disabled(isAuthorizingActivation)
          .accessibilityLabel("Retry Circle activation")
        }
      }
    case .complete, .idle:
      EmptyView()
    }
  }

  private func ensurePermission(for model: CircleManagementViewModel, encrypted: Bool) async throws {
    try await CircleEnablement.ensurePermission(
      encrypted: encrypted, accountDID: model.userDID, appState: appState,
      manager: appStateManager, using: webAuthenticationSession
    )
  }

  /// The member check itself needs mailbox access, before the Space is changed.
  private func authorizeEncryption(for model: CircleManagementViewModel) async -> Bool {
    guard activeViewModel === model, !isAuthorizingActivation else { return false }
    isAuthorizingActivation = true
    defer { isAuthorizingActivation = false }
    do {
      try await ensurePermission(for: model, encrypted: true)
      return activeViewModel === model
    } catch is CancellationError, GatewayPermissionError.cancelled, GatewayPermissionError.stateChanged {
      return false
    } catch {
      if let message = UserFacingError.message(for: error, action: String(localized: "authorize Circles")) {
        model.state = .failed(message: message)
      }
      return false
    }
  }

  // MARK: - Add Members

  /// Encrypted: says first what the people picked will see. Plaintext: adds
  /// them straight away.
  private func confirmPendingMembers() {
    guard let vm = viewModel, !membersToAdd.isEmpty else { return }
    for profile in membersToAdd {
      vm.knownHandles[profile.did.didString()] = "\(profile.handle)"
    }
    let dids = membersToAdd.map(\.did)
    membersToAdd = []
    guard vm.circle.isEncrypted else {
      addMembers(dids, includeMissedPosts: false)
      return
    }
    Task {
      await hydrateProfiles(of: dids)
      guard activeViewModel === vm else { return }
      pendingAdd = CirclePendingAdd(dids: dids)
    }
  }

  /// Adds everyone in `dids`. Failures surface through `viewModel.state` in
  /// `operationStateSection`. On an encrypted Circle, people without keys to
  /// wrap to are listed and skipped.
  private func addMembers(_ dids: [DID], includeMissedPosts: Bool) {
    guard let model = viewModel, !dids.isEmpty else { return }
    ineligibleAddMessages = []
    Task {
      guard activeViewModel === model else { return }
      if model.circle.isEncrypted, !(await authorizeEncryption(for: model)) { return }
      var skipped: [String] = []
      for did in dids {
        guard activeViewModel === model, appStateManager.lifecycle.userDID == model.userDID else { return }
        do {
          try await model.addMember(did: did, includeMissedPosts: includeMissedPosts)
        } catch CircleError.ineligibleMember(let reason) {
          skipped.append(reason)
          continue
        } catch {
          // State already carries the failure; remaining adds would repeat it.
          break
        }
      }
      ineligibleAddMessages = skipped
      await reloadMemberList(for: model)
    }
  }

  // MARK: - Member list

  /// One owner decision about the member list, after the mailbox permission.
  private func changeMembers(
    for model: CircleManagementViewModel, _ change: @escaping (CircleManagementViewModel) async -> Void
  ) {
    Task {
      guard await authorizeEncryption(for: model) else { return }
      await change(model)
      await noteAttention(for: model)
    }
  }

  private func reloadMemberList(for model: CircleManagementViewModel) async {
    await model.loadMembers()
    await noteAttention(for: model)
  }

  /// Keeps the Circle's row badge in step with what this screen shows.
  private func noteAttention(for model: CircleManagementViewModel) async {
    guard activeViewModel === model else { return }
    if let roster = model.verifiedRoster ?? model.rosterToConfirm {
      appState.noteCircleAttention(CircleAttention(circle: model.circle, roster: roster))
    }
    await hydrateMemberProfiles()
  }

  // MARK: - Upgrade

  /// Runs (or resumes) the D17 upgrade after the encrypted-Space scope and
  /// AppView consent are in place. Failures surface through `viewModel.state`.
  private func runUpgrade(vm: CircleManagementViewModel) {
    guard !isAuthorizingActivation else { return }
    isAuthorizingActivation = true
    Task {
      defer { isAuthorizingActivation = false }
      var started = false
      do {
        let currentDID = appState.userDID
        guard currentDID == vm.userDID,
              appStateManager.lifecycle.userDID == currentDID,
              let did = try? DID(didString: currentDID) else {
          throw GatewayPermissionError.stateChanged
        }
        try await ensurePermission(for: vm, encrypted: true)
        try await CircleAppViewAuthCoordinator.shared.ensureAuthorization(
          did: did, using: webAuthenticationSession
        )
        guard appStateManager.lifecycle.userDID == currentDID else {
          throw GatewayPermissionError.stateChanged
        }
        started = true
        try await vm.upgradeToEncrypted()
        await hydrateMemberProfiles()
      } catch is CancellationError, GatewayPermissionError.cancelled {
        // The owner dismissed a consent sheet; nothing was created.
      } catch {
        // Once started, the view model's state already reports the failure
        // (.failed / .upgradeIncomplete); consent failures are reported here.
        if !started {
          Logger(subsystem: "blue.catbird", category: "CircleManagement")
            .error("Failed to authorize Circle encryption upgrade: \(error.localizedDescription, privacy: .public)")
          if let message = (error as? CircleError)?.userFacingMessage(
            action: String(localized: "upgrade this Circle", comment: "Action phrase when authorizing Circle encryption upgrade fails")
          ) ?? UserFacingError.message(
            for: error,
            action: String(localized: "upgrade this Circle", comment: "Action phrase when authorizing Circle encryption upgrade fails")
          ) {
            vm.state = .failed(message: message)
          }
        }
      }
    }
  }

  // MARK: - Profile Hydration

  private func startEncryptedGroupFromMembers(_ memberDIDs: [DID]) {
    let nonSelf = memberDIDs.map { $0.didString() }.filter { $0 != appState.userDID }
    let participants = nonSelf.map { did -> MLSParticipantViewModel in
      if let profile = memberProfiles[did] {
        return MLSParticipantViewModel(
          id: did,
          handle: profile.handle.description,
          displayName: profile.displayName,
          avatarURL: profile.avatar.flatMap { URL(string: $0.uriString()) }
        )
      }
      return MLSParticipantViewModel(id: did, handle: did, displayName: nil, avatarURL: nil)
    }
    let prefill = EncryptedGroupPrefill(initialTitle: circle.name, participants: participants)
    if prefill.truncatedCount > 0 {
      pendingOverflowPrefill = prefill
    } else {
      encryptedGroupPrefill = prefill
    }
  }

  /// Resolves the roster's DIDs to profiles via batched `getProfiles` calls
  /// (25 per request, the endpoint's cap). Unresolvable DIDs keep their raw
  /// DID row; a failed batch never clears profiles already loaded.
  private func hydrateMemberProfiles() async {
    guard let vm = viewModel else { return }
    await hydrateProfiles(of: vm.displayedDIDs)
  }

  private func hydrateProfiles(of dids: [DID]) async {
    guard let vm = viewModel, let client = appState.atProtoClient else { return }
    let missing = dids.filter { memberProfiles[$0.didString()] == nil }
    guard !missing.isEmpty else { return }

    for chunkStart in stride(from: 0, to: missing.count, by: 25) {
      let chunk = Array(missing[chunkStart..<min(chunkStart + 25, missing.count)])
      do {
        let actors = try chunk.map { try ATIdentifier(string: $0.didString()) }
        let (code, response) = try await client.app.bsky.actor.getProfiles(
          input: AppBskyActorGetProfiles.Parameters(actors: actors)
        )
        guard (200..<300).contains(code), let profiles = response?.profiles else { continue }
        for profile in profiles {
          memberProfiles[profile.did.didString()] = profile
          vm.knownHandles[profile.did.didString()] = "\(profile.handle)"
        }
      } catch {
        // Leave this chunk's rows as raw DIDs; the next appearance retries.
        continue
      }
    }
  }
}
