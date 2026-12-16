#if os(iOS)
  import Petrel
  import UIKit

  // MARK: - Toolbar Menus

  extension ProfileViewController {
    func makeCurrentUserMenu() -> UIMenu {
      var sections: [UIMenuElement] = []

      if let shareAction = self.makeShareProfileAction() {
        sections.append(UIMenu(options: .displayInline, children: [shareAction]))
      }

      var accountItems: [UIMenuElement] = []
      if CatbirdFeatures.live {
        let liveTitle =
          self.appState.liveStatusManager.hasActiveLiveStatus
          ? String(localized: "Edit Live", comment: "Profile menu action to edit active live status.")
          : String(localized: "Go Live", comment: "Profile menu action to start live status.")
        accountItems.append(
          UIAction(
            title: liveTitle,
            image: UIImage(systemName: "antenna.radiowaves.left.and.right")
          ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
              await self.appState.liveStatusManager.fetchCurrentStatus()
              self.presentLiveStatusEditor()
            }
          }
        )
      }

      accountItems.append(
        UIAction(
          title: String(localized: "Labels on Your Account", comment: "Profile menu action to view labels."),
          image: UIImage(systemName: "tag")
        ) { [weak self] _ in
          self?.presentLabelsOnMe()
        }
      )

      accountItems.append(
        UIAction(
          title: String(localized: "Switch Account", comment: "Profile menu action to switch accounts."),
          image: UIImage(systemName: "person.crop.circle.badge.plus")
        ) { [weak self] _ in
          self?.sceneContext.presentAccountSwitcher()
        }
      )

      let signOutAction = UIAction(
        title: String(localized: "Sign Out", comment: "Profile menu action to sign out."),
        image: UIImage(systemName: "rectangle.portrait.and.arrow.right"),
        attributes: self.signOutPreflight.isBusy ? [.destructive, .disabled] : [.destructive]
      ) { [weak self] _ in
        guard let self else { return }
        self.signOutPreflight.beginSignOut(using: self.appState)
      }
      accountItems.append(signOutAction)

      sections.append(UIMenu(options: .displayInline, children: accountItems))
      return UIMenu(children: sections)
    }

    func makeOtherUserMenu(for profile: AppBskyActorDefs.ProfileViewDetailed) -> UIMenu {
      var sections: [UIMenuElement] = []
      if let topSection = self.makeOtherUserTopSection(for: profile) {
        sections.append(topSection)
      }
      // The account profile may still be loading when the toolbar is built.
      sections.append(
        UIDeferredMenuElement.uncached { [weak self] complete in
          guard let self, let current = self.loadedProfile, current.did == profile.did,
            let action = ProfileVerificationAction.available(for: current, in: self.appState)
          else {
            complete([])
            return
          }
          complete([
            UIAction(
              title: action.title,
              image: UIImage(systemName: action.symbol),
              attributes: action.isRemoval ? [.destructive] : []
            ) { [weak self] _ in
              self?.presentHostedSheet(ProfileVerificationSheet(action: action))
            }
          ])
        })
      sections.append(contentsOf: self.makeOtherUserAccountSections(for: profile))
      sections.append(self.makeOtherUserFeedSection(for: profile))
      sections.append(self.makeOtherUserModerationSection(for: profile))
      return UIMenu(children: sections)
    }

    private func makeOtherUserTopSection(for profile: AppBskyActorDefs.ProfileViewDetailed) -> UIMenu? {
      var topItems: [UIMenuElement] = []
      if let shareAction = self.makeShareProfileAction() {
        topItems.append(shareAction)
      }
      if let germ = self.germAction(for: profile) {
        let germAction = UIAction(
          title: String(localized: "Germ DM", comment: "Profile menu action to open Germ DM."),
          image: UIImage(named: "GermLogo")
        ) { [weak self] _ in
          self?.presentGermConfirmation(action: germ, handle: profile.handle.description)
        }
        topItems.append(germAction)
      }
      guard !topItems.isEmpty else { return nil }
      return UIMenu(options: .displayInline, children: topItems)
    }

    private func makeOtherUserAccountSections(
      for profile: AppBskyActorDefs.ProfileViewDetailed
    ) -> [UIMenuElement] {
      if self.viewModel.isLabeler {
        let isSubscribed = self.viewModel.isSubscribedToLabeler
        let labelerAction = UIAction(
          title: isSubscribed
            ? String(localized: "Unsubscribe from Labeler", comment: "Profile menu action to unsubscribe from labeler.")
            : String(localized: "Subscribe to Labeler", comment: "Profile menu action to subscribe to labeler."),
          image: UIImage(systemName: isSubscribed ? "checkmark.circle.fill" : "checkmark.circle")
        ) { [weak self] _ in
          self?.toggleLabelerSubscription(wasSubscribed: isSubscribed)
        }
        return [UIMenu(options: .displayInline, children: [labelerAction])]
      }

      var sections: [UIMenuElement] = []
      if CopilotAvailability.isAvailable {
        let askAction = UIAction(
          title: String(localized: "Ask Catbird", comment: "Profile menu action to open Ask Catbird."),
          image: UIImage(systemName: "sparkles")
        ) { [weak self] _ in
          self?.presentProfileCopilot(for: profile)
        }
        sections.append(UIMenu(options: .displayInline, children: [askAction]))
      }

      let addToListAction = UIAction(
        title: String(localized: "Add to List", comment: "Profile menu action to add account to a list."),
        image: UIImage(systemName: "list.bullet.rectangle")
      ) { [weak self] _ in
        self?.presentAddToList(for: profile)
      }
      let packAction = UIAction(
        title: String(localized: "Add to Starter Packs"),
        image: UIImage(systemName: "person.3")
      ) { [weak self] _ in
        self?.presentHostedSheet(StarterPackMembershipSheet(profile: profile))
      }
      sections.append(UIMenu(options: .displayInline, children: [addToListAction, packAction]))
      return sections
    }

    private func makeOtherUserFeedSection(for profile: AppBskyActorDefs.ProfileViewDetailed) -> UIMenu {
      let did = profile.did.didString()
      let handle = profile.handle.description
      let repostsMuted = self.appState.feedFilterSettings.isRepostMuted(for: did)
      var feedItems: [UIMenuElement] = [
        UIAction(
          title: String(localized: "Search This Profile", comment: "Profile menu action to search profile posts."),
          image: UIImage(systemName: "magnifyingglass")
        ) { [weak self] _ in
          self?.searchPostsForProfile(profile)
        },
        UIAction(
          title: repostsMuted
            ? String(localized: "Show Reposts", comment: "Profile menu action to show reposts from user.")
            : String(localized: "Hide Reposts", comment: "Profile menu action to hide reposts from user."),
          image: UIImage(systemName: "arrow.2.squarepath")
        ) { [weak self] _ in
          self?.toggleMutedReposts(for: did, handle: handle, currentlyMuted: repostsMuted)
        }
      ]
      feedItems.append(
        contentsOf: TimelineAuthorChoices.menuElements(did: did, handle: handle, appState: self.appState)
      )
      return UIMenu(options: .displayInline, children: feedItems)
    }

    private func makeOtherUserModerationSection(
      for profile: AppBskyActorDefs.ProfileViewDetailed
    ) -> UIMenu {
      let reportAction = UIAction(
        title: self.viewModel.isLabeler
          ? String(localized: "Report Labeler", comment: "Profile menu action to report labeler.")
          : String(localized: "Report User", comment: "Profile menu action to report user."),
        image: UIImage(systemName: "flag")
      ) { [weak self] _ in
        self?.presentReportProfile(profile)
      }
      let muteElement = self.makeMuteMenuElement()
      let blockAction = UIAction(
        title: self.isBlocking
          ? String(localized: "Unblock User", comment: "Profile menu action to unblock user.")
          : String(localized: "Block User", comment: "Profile menu action to block user."),
        image: UIImage(
          systemName: self.isBlocking ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.xmark"
        ),
        attributes: .destructive
      ) { [weak self] _ in
        guard let self else { return }
        Task { @MainActor in
          await self.prepareBlockConfirmation()
        }
      }
      return UIMenu(options: .displayInline, children: [reportAction, muteElement, blockAction])
    }

    private func makeMuteMenuElement() -> UIMenuElement {
      if self.isMuting {
        return UIAction(
          title: String(localized: "Unmute User", comment: "Profile menu action to unmute user."),
          subtitle: self.muteRemainingDescription,
          image: UIImage(systemName: "speaker.wave.2")
        ) { [weak self] _ in
          self?.toggleMute()
        }
      }
      let muteActions = TimedMuteDuration.allCases.map { duration in
        UIAction(
          title: duration.menuTitle,
          image: UIImage(systemName: duration.systemImage)
        ) { [weak self] _ in
          self?.requestMute(duration)
        }
      }
      return UIMenu(
        title: String(localized: "Mute User", comment: "Profile menu submenu to mute user."),
        image: UIImage(systemName: "speaker.slash"),
        children: muteActions
      )
    }

    private func makeShareProfileAction() -> UIAction? {
      guard let profile = self.loadedProfile,
        let url = URL(string: "https://bsky.app/profile/\(profile.handle.description)")
      else { return nil }
      return UIAction(
        title: String(localized: "Share Profile", comment: "Profile menu action to share profile URL."),
        image: UIImage(systemName: "square.and.arrow.up")
      ) { [weak self] _ in
        guard let self else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.popoverPresentationController?.barButtonItem = self.shellNavigationItem.rightBarButtonItems?.first
        self.present(activity, animated: !CatbirdUIMotion.isReduceMotionEnabled)
      }
    }
  }
#endif
