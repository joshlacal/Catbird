#if os(iOS)
  import Petrel
  import UIKit

  // MARK: - Toolbar Menus

  extension ProfileViewController {
    func makeCurrentUserMenu() -> UIMenu {
      let descriptor = ProfileScreenCoordinator.currentUserMenuDescriptor(
        profile: self.loadedProfile,
        appState: self.appState,
        isSignOutBusy: self.signOutPreflight.isBusy
      )
      return descriptor.makeUIMenu(appState: self.appState) { [weak self] actionID in
        self?.handleProfileMenuAction(actionID, profile: self?.loadedProfile)
      }
    }

    func makeOtherUserMenu(for profile: AppBskyActorDefs.ProfileViewDetailed) -> UIMenu {
      let descriptor = ProfileScreenCoordinator.otherUserMenuDescriptor(
        input: ProfileScreenCoordinator.OtherUserMenuInput(
          profile: profile,
          viewModel: self.viewModel,
          appState: self.appState,
          hasGermAction: self.germAction(for: profile) != nil,
          verificationAction: nil,
          isMuting: self.isMuting,
          muteRemainingDescription: self.muteRemainingDescription,
          isBlocking: self.isBlocking
        )
      )
      return descriptor.makeUIMenu(
        appState: self.appState,
        deferredVerificationProvider: { [weak self] in
          guard let self, let current = self.loadedProfile, current.did == profile.did else {
            return nil
          }
          return ProfileVerificationAction.available(for: current, in: self.appState)
        },
        onAction: { [weak self] actionID in
          self?.handleProfileMenuAction(actionID, profile: profile)
        }
      )
    }

    func swiftUIMenuDescriptor() -> ProfileMenuDescriptor? {
      guard let profile = self.loadedProfile else { return nil }
      if self.viewModel.isCurrentUser {
        return ProfileScreenCoordinator.currentUserMenuDescriptor(
          profile: profile,
          appState: self.appState,
          isSignOutBusy: self.signOutPreflight.isBusy
        )
      }
      return ProfileScreenCoordinator.otherUserMenuDescriptor(
        input: ProfileScreenCoordinator.OtherUserMenuInput(
          profile: profile,
          viewModel: self.viewModel,
          appState: self.appState,
          hasGermAction: self.germAction(for: profile) != nil,
          verificationAction: ProfileVerificationAction.available(for: profile, in: self.appState),
          isMuting: self.isMuting,
          muteRemainingDescription: self.muteRemainingDescription,
          isBlocking: self.isBlocking
        )
      )
    }

    func handleProfileMenuAction(
      _ actionID: ProfileMenuActionID,
      profile: AppBskyActorDefs.ProfileViewDetailed?
    ) {
      if self.handleDeveloperMenuAction(actionID) {
        return
      }
      if self.handleAccountMenuAction(actionID) {
        return
      }
      guard let profile else { return }
      if self.handleSocialMenuAction(actionID, profile: profile) {
        return
      }
      self.handleModerationMenuAction(actionID, profile: profile)
    }

    private func handleDeveloperMenuAction(_ actionID: ProfileMenuActionID) -> Bool {
      switch actionID {
      case .inspectRecord(let atURI):
        if let uri = try? ATProtocolURI(uriString: atURI) {
          self.sceneContext.presentRecordInspector(.record(uri: uri))
        }
      case .copyATURI(let atURI):
        ATProtoDeveloperClipboard.copyATURI(atURI, toastManager: self.appState.toastManager)
      case .copyAuthorDID(let did):
        ATProtoDeveloperClipboard.copyAuthorDID(did, toastManager: self.appState.toastManager)
      default:
        return false
      }
      return true
    }

    private func handleAccountMenuAction(_ actionID: ProfileMenuActionID) -> Bool {
      switch actionID {
      case .shareProfile(let url):
        self.presentShareProfileSheet(url: url)
      case .editOrGoLive:
        Task { @MainActor [weak self] in
          guard let self else { return }
          await self.appState.liveStatusManager.fetchCurrentStatus()
          self.presentLiveStatusEditor()
        }
      case .labelsOnAccount:
        self.presentLabelsOnMe()
      case .switchAccount:
        self.sceneContext.presentAccountSwitcher()
      case .signOut:
        self.signOutPreflight.beginSignOut(using: self.appState)
      case .verification(let action):
        self.presentHostedSheet(ProfileVerificationSheet(action: action))
      case .toggleLabelerSubscription(let wasSubscribed):
        self.toggleLabelerSubscription(wasSubscribed: wasSubscribed)
      default:
        return false
      }
      return true
    }

    private func handleSocialMenuAction(
      _ actionID: ProfileMenuActionID,
      profile: AppBskyActorDefs.ProfileViewDetailed
    ) -> Bool {
      switch actionID {
      case .germDM:
        if let germ = self.germAction(for: profile) {
          self.presentGermConfirmation(action: germ, handle: profile.handle.description)
        }
      case .previewLoggedOut:
        self.presentLoggedOutPreview(for: profile)
      case .askCatbird:
        self.presentProfileCopilot(for: profile)
      case .addToList:
        self.presentAddToList(for: profile)
      case .addToStarterPacks:
        self.presentHostedSheet(StarterPackMembershipSheet(profile: profile))
      case .searchProfile:
        self.searchPostsForProfile(profile)
      case .toggleMutedReposts(let currentlyMuted):
        self.toggleMutedReposts(
          for: profile.did.didString(),
          handle: profile.handle.description,
          currentlyMuted: currentlyMuted
        )
      default:
        return false
      }
      return true
    }

    private func handleModerationMenuAction(
      _ actionID: ProfileMenuActionID,
      profile: AppBskyActorDefs.ProfileViewDetailed
    ) {
      switch actionID {
      case .reportProfile:
        self.presentReportProfile(profile)
      case .unmuteUser:
        self.toggleMute()
      case .muteUser(let duration):
        self.requestMute(duration)
      case .toggleBlock:
        Task { @MainActor [weak self] in
          await self?.prepareBlockConfirmation()
        }
      default:
        break
      }
    }

    private func presentShareProfileSheet(url: URL) {
      let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      activity.popoverPresentationController?.barButtonItem = self.shellNavigationItem.rightBarButtonItems?.first
      self.present(activity, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }
  }
#endif
