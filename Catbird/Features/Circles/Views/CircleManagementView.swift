import AuthenticationServices
import Petrel
import PetrelCatbird
import SwiftUI

/// View for managing an existing Circle's settings, mute preference, and members.
/// Owner-only controls (member list, add/remove member, delete Circle) are strictly hidden from non-owner members.
struct CircleManagementView: View {
  let circle: CircleSummary

  @Environment(AppState.self) var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss
  @Environment(AppStateManager.self) var appStateManager
  @Environment(\.webAuthenticationSession) var webAuthenticationSession

  @State var viewModel: CircleManagementViewModel?
  @State var ownerHandle: String?
  @State var membersToAdd: [AppBskyActorDefs.ProfileViewBasic] = []
  /// Hydrated profiles for the member roster, keyed by DID string.
  @State var memberProfiles: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
  @State var showingAddMemberSheet = false
  @State var memberToRemove: DID?
  @State var showingDeleteConfirmation = false
  @State var showingRemoveConfirmation = false
  @State var isAuthorizingActivation = false
  @State var showingRotateConfirmation = false
  @State var showingUpgradeSheet = false
  @State var showingBackupSetup = false
  /// People waiting for the owner's yes before they join an encrypted Circle.
  @State var pendingAdd: CirclePendingAdd?
  @State var showingConfirmMembers = false
  @State var ineligibleAddMessages: [String] = []
  @State var encryptedGroupPrefill: EncryptedGroupPrefill?
  @State var pendingOverflowPrefill: EncryptedGroupPrefill?

  var activeViewModel: CircleManagementViewModel? {
    guard let model = viewModel, model.userDID == appState.userDID else { return nil }
    return model
  }

  var body: some View {
    NavigationStack {
      Form {
        circleInfoSection

        if let model = activeViewModel, model.canManageMembers {
          CircleMemberListNotices(
            viewModel: model, profiles: memberProfiles,
            onCheckList: { showingConfirmMembers = true },
            onReload: { Task { await reloadMemberList(for: model) } },
            onReplaceKey: { changeMembers(for: model) { await $0.replaceKeyNow() } },
            onAdd: { pendingAdd = CirclePendingAdd(dids: [$0]) },
            onRemoveFromServerList: { did in changeMembers(for: model) { await $0.removeFromServerList(did: did) } },
            onRestore: { did in changeMembers(for: model) { await $0.restoreMember(did: did) } },
            onRemove: { did in
              memberToRemove = did
              showingRemoveConfirmation = true
            }
          )
          membersSection(model: model)
          CircleManagementOperationStateSection(
            state: model.state,
            isAuthorizingActivation: isAuthorizingActivation,
            onResumeUpgrade: { runUpgrade(for: model) },
            onRetryActivation: { retryActivation(for: model) }
          )
          CircleManagementEncryptionSection(
            model: model,
            addMemberDisclosureText: addMemberDisclosure(model: model),
            isAuthorizingActivation: isAuthorizingActivation,
            onRotateKey: { showingRotateConfirmation = true },
            onSetupBackups: { showingBackupSetup = true },
            onRunUpgrade: { runUpgrade(for: model) },
            onPrepareUpgrade: {
              Task {
                guard await authorizeEncryption(for: model) else { return }
                await model.prepareUpgrade()
                guard activeViewModel === model else { return }
                showingUpgradeSheet = true
              }
            }
          )
          CircleManagementDisclosuresSection(addMemberDisclosureText: addMemberDisclosure(model: model))
          deleteSection
        } else if let model = activeViewModel {
          CircleManagementOperationStateSection(
            state: model.state,
            isAuthorizingActivation: isAuthorizingActivation,
            onResumeUpgrade: { runUpgrade(for: model) },
            onRetryActivation: { retryActivation(for: model) }
          )
        }
      }
      .disabled(isAuthorizingActivation)
      .scrollContentBackground(.hidden)
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle("Circle Settings")
      .platformInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") {
            dismiss()
          }
          .accessibilityLabel("Done managing circle")
        }
      }
      .task(id: appState.userDID) {
        await loadInitialState()
      }
      .sheet(isPresented: $showingAddMemberSheet, onDismiss: confirmPendingMembers) {
        CircleMemberPickerView(
          selection: $membersToAdd,
          excludedDIDs: Set((activeViewModel?.members ?? []).map { $0.didString() }),
          disclosure: addMemberDisclosure(model: activeViewModel)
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
        if let model = activeViewModel {
          CircleUpgradeEncryptionSheet(
            viewModel: model,
            profiles: memberProfiles,
            isAuthorizing: isAuthorizingActivation,
            onCancel: { showingUpgradeSheet = false },
            onConfirm: { runUpgrade(for: model) },
            onRetryCheck: {
              guard await authorizeEncryption(for: model) else { return }
              await model.prepareUpgrade()
            },
            onRetryActivation: { retryActivation(for: model) }
          )
        }
      }
      .circleBackupSetupSheet(isPresented: $showingBackupSetup) {
        Task { await activeViewModel?.loadEncryptionState() }
      }
      .circleEncryptedGroupSheet(
        circleName: circle.name,
        prefill: $encryptedGroupPrefill,
        pendingOverflow: $pendingOverflowPrefill
      )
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
              // Errors are surfaced in viewModel.state -> CircleManagementOperationStateSection
            }
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Are you sure you want to delete this Circle? All posts and memberships in this Space will be permanently removed.")
      }
    }
  }
}

// MARK: - Sections

extension CircleManagementView {
  private var ownerSubtitleText: String {
    CircleOwnerSubtitleHelper.subtitle(
      for: circle,
      appState: appState,
      ownerHandle: ownerHandle
    )
  }

  private func loadInitialState() async {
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
      let model = CircleManagementViewModel(
        circle: circle,
        service: appState.circleService,
        userDID: currentDID
      )
      self.viewModel = model
      await model.loadMembers()
      guard model.userDID == appState.userDID else { return }
      await model.loadEncryptionState()
      guard model.userDID == appState.userDID else { return }
      model.reconcileOnAppear()
      await hydrateMemberProfiles()
      showingConfirmMembers = model.rosterToConfirm != nil
    }
    await resolveOwnerHandle()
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

      if let model = activeViewModel {
        Toggle(
          isOn: Binding(
            get: { model.isMuted },
            set: { newValue in
              Task { try? await model.setMuted(newValue) }
            }
          )
        ) {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text("Mute Circle")
            Text("Hides posts from unified feed and silences notifications. You can still open this Circle directly.")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
        }
        .accessibilityLabel("Mute Circle")
        .accessibilityHint("Toggles muting of this Circle from unified feeds and notifications")
      }
    }
  }

  @ViewBuilder
  private func membersSection(model: CircleManagementViewModel) -> some View {
    Section {
      if model.members.isEmpty {
        CircleNoMembersRow(viewModel: model)
      } else {
        ForEach(model.members, id: \.self) { did in
          CircleManagementMemberRow(
            did: did,
            profile: memberProfiles[did.didString()],
            pendingBadge: model.pendingBadge(for: did),
            permissions: model.memberPermissions.first(where: { $0.did == did }),
            canChangeMembers: model.canChangeMembers,
            onRemove: {
              memberToRemove = did
              showingRemoveConfirmation = true
            }
          )
        }
      }

      membersActionRows(model: model)
    } header: {
      CircleMembersHeader(viewModel: model)
        .monospacedDigit()
    }
  }

  @ViewBuilder
  private func membersActionRows(model: CircleManagementViewModel) -> some View {
    Button {
      membersToAdd = []
      showingAddMemberSheet = true
    } label: {
      Label("Add Members", systemImage: "person.badge.plus")
    }
    .disabled(model.members.count >= 150 || !model.canChangeMembers)
    .accessibilityLabel("Add Members")
    .accessibilityHint("Search for people to add to this Circle")

    Button {
      startEncryptedGroupFromMembers(model.members)
    } label: {
      Label("Start Encrypted Group", systemImage: "lock.shield.fill")
    }
    .accessibilityIdentifier("circleManagement.startEncryptedGroup")

    ForEach(ineligibleAddMessages, id: \.self) { message in
      Label(message, systemImage: "lock.slash")
        .appFont(AppTextRole.caption)
        .foregroundStyle(catbirdTheme.text(.secondary))
    }

    if model.circle.isEncrypted && model.hasOpenChanges {
      Button(CircleManagementCopy.retryNow) {
        Task {
          guard await authorizeEncryption(for: model) else { return }
          await model.retryPendingNow()
        }
      }
      .disabled(model.state == .submitting)
      .accessibilityLabel(CircleManagementCopy.retryNow)
    }
  }

  private func addMemberDisclosure(model: CircleManagementViewModel?) -> String {
    guard let model, model.circle.isEncrypted, !model.historyForNewMembers else {
      return CircleManagementCopy.addMemberDisclosure
    }
    return CircleManagementCopy.historyOffAddConfirmation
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
            .appFont(AppTextRole.body.weight(.semibold))
          Spacer()
        }
      }
      .accessibilityLabel("Delete Circle")
      .accessibilityHint("Permanently deletes this Circle Space")
    }
  }
}
