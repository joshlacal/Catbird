#if os(iOS)
  import CatbirdShared
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Actions & Sheets

  extension ProfileViewController {
    func searchPostsForProfile(_ profile: AppBskyActorDefs.ProfileViewDetailed) {
      let queryHandle = "from:\(profile.handle.description) "
      self.sceneContext.navigationManager.clearPath(for: 1)
      if let selectTab = self.sceneContext.navigationManager.tabSelection {
        selectTab(1)
      } else {
        self.sceneContext.navigationManager.updateCurrentTab(1)
      }
      self.sceneContext.pendingSearchRequest = AppState.SearchRequest(
        query: queryHandle,
        focus: .posts,
        originProfileDID: profile.did.didString()
      )
    }

    func toggleLabelerSubscription(wasSubscribed: Bool) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          if wasSubscribed {
            try await self.viewModel.unsubscribeFromLabeler()
          } else {
            try await self.viewModel.subscribeToLabeler()
          }
          self.configureShellNavigationItem(self.shellNavigationItem)
        } catch {
          self.profileLogger.error("Error toggling labeler subscription: \(error.localizedDescription)")
          self.appState.toastManager.showError(
            error,
            action: wasSubscribed
              ? String(localized: "unsubscribe", comment: "Action phrase when unsubscribing fails.")
              : String(localized: "subscribe", comment: "Action phrase when subscribing fails.")
          )
        }
      }
    }

    func toggleMutedReposts(for did: String, handle: String, currentlyMuted: Bool) {
      let nextMuted = !currentlyMuted
      self.appState.feedFilterSettings.setRepostMuted(nextMuted, for: did)
      self.appState.toastManager.show(
        ToastItem(
          message: nextMuted
            ? String(
              localized: "Hiding reposts from @\(handle)",
              comment: "Toast shown when hiding reposts from an account."
            )
            : String(
              localized: "Showing reposts from @\(handle)",
              comment: "Toast shown when showing reposts from an account."
            ),
          icon: "arrow.2.squarepath"
        )
      )
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    func presentEditProfile() {
      let isPresented = Binding<Bool>(
        get: { self.bridgeState.isEditingProfile },
        set: { [weak self] newValue in
          self?.bridgeState.isEditingProfile = newValue
          if !newValue, let presented = self?.presentedViewController {
            presented.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled)
          }
        }
      )
      self.bridgeState.isEditingProfile = true
      self.presentHostedSheet(EditProfileView(isPresented: isPresented, viewModel: self.viewModel))
    }

    func presentReportProfile(_ profile: AppBskyActorDefs.ProfileViewDetailed) {
      guard let client = self.appState.atProtoClient else { return }
      let reportingService = ReportingService(client: client)
      let reportView = ReportProfileView(
        profile: profile,
        reportingService: reportingService,
        onComplete: { [weak self] _ in
          self?.presentedViewController?.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled)
        }
      )
      self.presentHostedSheet(reportView)
    }

    func presentAddToList(for profile: AppBskyActorDefs.ProfileViewDetailed) {
      self.presentHostedSheet(
        AddToListSheet(
          userDID: profile.did.didString(),
          userHandle: profile.handle.description,
          userDisplayName: profile.displayName
        )
      )
    }

    func presentLiveStatusEditor() {
      self.presentHostedSheet(LiveStatusEditorSheet()) { [weak self] in
        guard let self else { return }
        Task { @MainActor in
          await self.viewModel.loadProfile()
        }
      }
    }

    func presentLabelsOnMe() {
      guard let profile = self.loadedProfile, let client = self.appState.atProtoClient else { return }
      let reportingService = ReportingService(client: client)
      let subscribed =
        Set((try? self.appState.preferencesManager.getLocalPreferences())?.labelers.map { $0.did.didString() } ?? [])
        .union([ReportingService.officialBlueskyDID])
        .union(AutomatedFunnelLabelPolicy.defaultTrustedLabelerDIDs)
      let labels = AccountLabelPresentation.accountLabels(
        profile.labels ?? [],
        subjectDID: profile.did.didString(),
        subscribedIssuers: subscribed
      )
      self.presentHostedSheet(
        LabelsOnMeView(
          labels: labels,
          targetDescription: String(
            localized: "Account @\(profile.handle.description)",
            comment: "Target description in account moderation labels sheet."
          ),
          viewerDID: self.appState.userDID,
          reportingService: reportingService
        )
      )
    }

    func presentAllSuggestedFollows() {
      guard let profile = self.loadedProfile else { return }
      self.presentHostedSheet(
        ContextualSuggestedFollowsSheet(
          actorDID: profile.did.didString(),
          actorHandle: profile.handle.description,
          path: self.effectiveNavigationBinding(),
          initialSuggestions: self.bridgeState.inlineSuggestedFollows
        )
      )
    }

    func presentProfileCopilot(for profile: AppBskyActorDefs.ProfileViewDetailed) {
      let context = CopilotContext.profile(
        did: profile.did.didString(),
        handle: profile.handle.description,
        displayName: profile.displayName
      )
      self.sceneContext.presentCopilot(
        context: context,
        onDedicatedAction: { [weak self] proposal in
          self?.handleDedicatedProposal(proposal)
        }
      )
    }

    private func handleDedicatedProposal(_ proposal: CopilotProposal) {
      guard let profile = self.loadedProfile else { return }
      if case .preparePostDraft(let text) = proposal {
        self.sceneContext.presentPostComposer(initialText: text)
        return
      }
      self.handleActorDedicatedProposal(proposal, for: profile)
    }

    private func handleActorDedicatedProposal(
      _ proposal: CopilotProposal,
      for profile: AppBskyActorDefs.ProfileViewDetailed
    ) {
      let targetDID = profile.did.didString()
      switch proposal {
      case .reportActor(let did) where did == targetDID:
        self.presentReportProfile(profile)
      case .addActorToList(let did) where did == targetDID:
        self.presentAddToList(for: profile)
      case .blockActor(let did) where did == targetDID:
        self.confirmBlockAction(did: did, confirmWhenBlocking: false)
      case .unblockActor(let did) where did == targetDID:
        self.confirmBlockAction(did: did, confirmWhenBlocking: true)
      default:
        break
      }
    }

    func presentHostedSheet<Content: View>(
      _ rootView: Content,
      onDismiss: (@MainActor () -> Void)? = nil
    ) {
      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      if let sheet = hosting.sheetPresentationController {
        sheet.detents = [.large()]
        sheet.prefersGrabberVisible = true
      }
      if let onDismiss {
        let delegateProxy = SheetDismissObserver(onDismiss: onDismiss)
        hosting.presentationController?.delegate = delegateProxy
        objc_setAssociatedObject(
          hosting,
          &SheetDismissObserver.associatedKey,
          delegateProxy,
          .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
      }
      self.present(hosting, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }
  }

  // MARK: - SheetDismissObserver

  private final class SheetDismissObserver: NSObject, UIAdaptivePresentationControllerDelegate {
    static var associatedKey: UInt8 = 0
    private let onDismiss: @MainActor () -> Void

    init(onDismiss: @escaping @MainActor () -> Void) {
      self.onDismiss = onDismiss
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      Task { @MainActor in
        self.onDismiss()
      }
    }
  }
#endif
