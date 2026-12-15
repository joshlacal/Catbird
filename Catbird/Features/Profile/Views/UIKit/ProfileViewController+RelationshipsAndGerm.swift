#if os(iOS)
  import Petrel
  import UIKit

  // MARK: - Block / Mute / Germ Helpers

  extension ProfileViewController {
    var muteRemainingDescription: String? {
      guard let did = self.loadedProfile?.did.didString() else { return nil }
      return self.appState.timedMuteManager.remainingDescription(for: .account, subject: did)
    }

    func applyRelationshipState(from profile: AppBskyActorDefs.ProfileViewDetailed) async {
      let did = profile.did.didString()
      if let viewer = profile.viewer {
        self.isBlocking = viewer.blocking != nil
        self.isMuting = await UnifiedProfileView.directMuteState(
          muted: viewer.muted,
          isListMuted: viewer.mutedByList != nil
        ) {
          await self.appState.isMuting(did: did)
        }
      } else {
        self.isBlocking = await self.appState.isBlocking(did: did)
        self.isMuting = await self.appState.isMuting(did: did)
      }
    }

    func requestMute(_ duration: TimedMuteDuration) {
      if DestructiveActionConfirmation.shouldConfirm(isEnabled: self.appState.appSettings.confirmBeforeActions) {
        let handle = self.loadedProfile?.handle.description ?? ""
        let alert = UIAlertController(
          title: String(localized: "Mute User", comment: "Alert title confirming account mute."),
          message: duration.accountMuteConfirmation(handle: handle),
          preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(
          UIAlertAction(
            title: String(localized: "Mute", comment: "Destructive confirmation button verb to mute a user."),
            style: .destructive
          ) { [weak self] _ in
            self?.toggleMute(duration: duration)
          }
        )
        self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
      } else {
        self.toggleMute(duration: duration)
      }
    }

    func toggleMute(duration: TimedMuteDuration = .indefinite) {
      guard let profile = self.loadedProfile, !self.viewModel.isCurrentUser else { return }
      let did = profile.did.didString()
      Task { @MainActor [weak self] in
        guard let self else { return }
        let previous = self.isMuting
        self.isMuting.toggle()
        do {
          let success =
            previous
            ? try await self.appState.unmute(did: did)
            : try await self.appState.mute(did: did, for: duration)
          if success {
            await self.reloadRelationshipState()
          } else {
            self.isMuting = previous
          }
        } catch {
          self.isMuting = previous
          self.profileLogger.error("Failed to toggle mute: \(error.localizedDescription)")
          self.appState.toastManager.show(
            ToastItem(
              message: String(
                localized: "Couldn’t update mute settings. Try again.",
                comment: "Toast shown when muting or unmuting an account fails."
              ),
              icon: "exclamationmark.triangle.fill"
            )
          )
        }
      }
    }

    func prepareBlockConfirmation() async {
      if self.isBlocking {
        self.presentUnblockConfirmation()
      } else if let profile = self.loadedProfile {
        let affectedCount: Int
        if let coord = self.appState.mlsBlockCoordinator {
          affectedCount = await coord.affectedConversations(for: profile.did.didString()).count
        } else {
          affectedCount = 0
        }
        let basic = AppBskyActorDefs.ProfileViewBasic(
          did: profile.did,
          handle: profile.handle,
          displayName: profile.displayName,
          pronouns: profile.pronouns,
          avatar: profile.avatar,
          associated: profile.associated,
          viewer: profile.viewer,
          labels: profile.labels,
          createdAt: profile.createdAt,
          verification: profile.verification,
          status: profile.status,
          debug: nil
        )
        self.presentHostedSheet(
          BlockAccountView(
            profile: basic,
            mlsAffectedConvoCount: affectedCount,
            onConfirmBlock: { [weak self] in
              guard let self else { return false }
              return await self.performBlockMutation(blocking: true)
            }
          )
        )
      }
    }

    func presentUnblockConfirmation() {
      guard let profile = self.loadedProfile else { return }
      let alert = UIAlertController(
        title: String(localized: "Unblock User", comment: "Alert title confirming unblock."),
        message: BlockConfirmation.unblockMessage(handle: profile.handle.description),
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      alert.addAction(
        UIAlertAction(title: String(localized: "Unblock"), style: .destructive) { [weak self] _ in
          guard let self else { return }
          Task { @MainActor in
            await self.performUnblock()
          }
        }
      )
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    func confirmBlockAction(did: String, confirmWhenBlocking: Bool) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          let state = try await self.appState.graphManager.freshRelationshipState(did: did)
          self.isBlocking = state.blocking
          if state.blocking == confirmWhenBlocking {
            await self.prepareBlockConfirmation()
          }
        } catch {
          self.appState.toastManager.show(
            ToastItem(
              message: String(
                localized: "Couldn’t check whether this account is blocked. Try again.",
                comment: "Toast shown when checking an account's block state fails."
              ),
              icon: "exclamationmark.triangle.fill"
            )
          )
        }
      }
    }

    private func performUnblock() async {
      guard await self.performBlockMutation(blocking: false) else {
        self.appState.toastManager.show(
          ToastItem(
            message: String(
              localized: "Couldn’t unblock this account. Try again.",
              comment: "Toast shown when unblocking an account fails."
            ),
            icon: "exclamationmark.triangle.fill"
          )
        )
        return
      }
    }

    private func performBlockMutation(blocking: Bool) async -> Bool {
      guard let profile = self.loadedProfile, !self.viewModel.isCurrentUser else { return false }
      let did = profile.did.didString()
      let previous = self.isBlocking
      self.isBlocking = blocking
      do {
        let success: Bool
        if let coord = self.appState.mlsBlockCoordinator {
          if blocking {
            try await coord.block(did: did)
          } else {
            try await coord.unblock(did: did)
          }
          success = true
        } else {
          success = blocking ? try await self.appState.block(did: did) : try await self.appState.unblock(did: did)
        }
        if success {
          await self.reloadRelationshipState()
        } else {
          self.isBlocking = previous
        }
        return success
      } catch {
        self.isBlocking = previous
        self.profileLogger.error("Failed to \(blocking ? "block" : "unblock") user: \(error.localizedDescription)")
        return false
      }
    }

    private func reloadRelationshipState() async {
      await self.viewModel.loadProfile()
      if let profile = self.loadedProfile, profile.viewer != nil {
        await self.applyRelationshipState(from: profile)
      }
      switch self.viewModel.selectedProfileTab {
      case .replies:
        async let postsLoad: Void = self.viewModel.loadPosts()
        async let repliesLoad: Void = self.viewModel.loadReplies()
        _ = await (postsLoad, repliesLoad)
      case .media:
        async let postsLoad: Void = self.viewModel.loadPosts()
        async let mediaLoad: Void = self.viewModel.loadMediaPosts()
        _ = await (postsLoad, mediaLoad)
      default:
        await self.viewModel.loadPosts()
      }
      self.syncPostListFromViewModel()
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    func germAction(for profile: AppBskyActorDefs.ProfileViewDetailed) -> GermProfileAction? {
      guard !self.sceneContext.isInvalidated,
        self.sceneContext.accountDID == self.appState.userDID,
        AppStateManager.shared.lifecycle.appState === self.appState,
        !AppStateManager.shared.authentication.isSwitchingAccount,
        self.viewModel.currentUserDID == self.appState.userDID
      else { return nil }
      return GermProfileAction.make(
        metadata: profile.associated?.germ,
        profileDID: profile.did.didString(),
        viewerDID: self.appState.userDID,
        loadedForViewerDID: self.viewModel.currentUserDID,
        profileFollowsViewer: profile.viewer?.followedBy != nil,
        isBlocked: profile.viewer?.blocking != nil
          || profile.viewer?.blockedBy == true
          || profile.viewer?.blockingByList != nil,
        platform: "iOS"
      )
    }

    func clearGermAction() {
      self.pendingGermAction = nil
      self.germLaunchAttemptID = nil
    }

    func presentGermConfirmation(action: GermProfileAction, handle: String) {
      let revision = AppStateManager.shared.settingsAccountContextRevision
      self.pendingGermAction = (action, revision)
      let destination = action.url.host() ?? "Germ"
      let message: String
      if !handle.isEmpty {
        message = String(
          localized: "Continue to \(destination) to message @\(handle). No message is sent by Catbird.",
          comment: "Alert message confirming external Germ DM handoff."
        )
      } else {
        message = String(
          localized: "Continue to \(destination) to compose a message. No message is sent by Catbird.",
          comment: "Alert message confirming external Germ DM handoff when handle is unavailable."
        )
      }
      let alert = UIAlertController(
        title: String(localized: "Open Germ DM?", comment: "Alert title confirming external Germ DM handoff."),
        message: message,
        preferredStyle: .alert
      )
      alert.addAction(
        UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
          self?.clearGermAction()
        }
      )
      alert.addAction(
        UIAlertAction(title: String(localized: "Open Germ DM"), style: .default) { [weak self] _ in
          self?.openGerm(action: action, revision: revision)
        }
      )
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func openGerm(action: GermProfileAction, revision: UInt64) {
      self.clearGermAction()
      guard let profile = self.loadedProfile,
        SettingsAccountBoundary.isCurrent(action.viewerDID, revision: revision),
        action == self.germAction(for: profile),
        self.appState.userDID == action.viewerDID
      else { return }

      let attemptID = UUID()
      self.germLaunchAttemptID = attemptID
      UIApplication.shared.open(action.url, options: [:]) { [weak self] success in
        Task { @MainActor [weak self] in
          guard let self,
            self.germLaunchAttemptID == attemptID,
            let currentProfile = self.loadedProfile,
            SettingsAccountBoundary.isCurrent(action.viewerDID, revision: revision),
            action == self.germAction(for: currentProfile)
          else { return }
          self.germLaunchAttemptID = nil
          if !success {
            let errAlert = UIAlertController(
              title: String(localized: "Could Not Open Germ"),
              message: String(
                localized:
                  "Please try again. The Germ link opens the app when installed, or its website otherwise."
              ),
              preferredStyle: .alert
            )
            errAlert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
            self.present(errAlert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
          }
        }
      }
    }
  }
#endif
