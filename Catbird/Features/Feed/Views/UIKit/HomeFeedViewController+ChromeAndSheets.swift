#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Navigation Chrome & Sheets

  extension HomeFeedViewController {
    func makeTitleMenuProvider() -> (([UIMenuElement]) -> UIMenu?)? {
      switch self.feedState.selectedFeed {
      case .feed:
        return { [weak self] _ in
          let action = UIAction(
            title: String(localized: "Feed Info", comment: "Navigation title menu action to open Feed Info sheet."),
            image: UIImage(systemName: "info.circle")
          ) { [weak self] _ in
            self?.presentFeedInfoSheet()
          }
          action.accessibilityIdentifier = "home.feedInfo"
          return UIMenu(children: [action])
        }
      case .list:
        return { [weak self] _ in
          let action = UIAction(
            title: String(localized: "List Info", comment: "Navigation title menu action to open List Info sheet."),
            image: UIImage(systemName: "info.circle")
          ) { [weak self] _ in
            self?.presentFeedInfoSheet()
          }
          action.accessibilityIdentifier = "home.feedInfo"
          return UIMenu(children: [action])
        }
      default:
        return nil
      }
    }

    func performQuickFeedSwap() {
      guard self.feedState.isRootView else { return }
      let accountDID = self.appState.userDID
      self.feedController?.captureSwapAnchorForCurrentFeed()
      guard let target = FeedStateStore.shared.swapToPreviousFeed(accountDID: accountDID) else {
        return
      }
      self.selectFeed(target.feedType, name: target.displayName)
    }

    func makeDrawerBarButtonItem() -> UIBarButtonItem {
      let control = FeedSwitcherQuickSwapControl(
        onOpenDrawer: { [weak self] in
          self?.onOpenDrawer()
        },
        onQuickSwap: { [weak self] in
          self?.performQuickFeedSwap()
        }
      )
      control.previousFeedName =
        FeedStateStore.shared.previousFeed(for: self.appState.userDID)?.displayName
      self.drawerSwitcherControl = control

      let item = UIBarButtonItem(customView: control)
      item.accessibilityLabel = String(
        localized: "Feed selector",
        comment: "Accessibility label for the Home leading drawer toolbar button."
      )
      item.accessibilityHint = String(
        localized: "Opens feed selection drawer",
        comment: "Accessibility hint for the Home leading drawer toolbar button."
      )
      return item
    }

    func makeSettingsAvatarBarButtonItem() -> UIBarButtonItem {
      if let existing = self.settingsAvatarToolbarHost {
        let size = existing.sizeThatFits(in: CGSize(width: 120, height: ControlHeight.minHitTarget))
        existing.view.frame = CGRect(origin: .zero, size: size)
        return UIBarButtonItem(customView: existing.view)
      }
      let view = SettingsAvatarToolbarButton(
        onOpenQuickFilters: { [weak self] in self?.presentQuickFilterSheet() },
        action: { [weak self] in self?.sceneContext.presentSettings(.home) }
      )
      let host = self.makeToolbarHostingController(rootView: view)
      self.settingsAvatarToolbarHost = host
      return UIBarButtonItem(customView: host.view)
    }

    private func makeToolbarHostingController<Content: View>(
      rootView: Content
    ) -> UIHostingController<CatbirdLeafRootView<Content>> {
      let leaf = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: rootView
      )
      let host = UIHostingController(rootView: leaf)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.backgroundColor = .clear
      let size = host.sizeThatFits(in: CGSize(width: 120, height: ControlHeight.minHitTarget))
      host.view.frame = CGRect(origin: .zero, size: size)
      return host
    }

    // MARK: - Sheets

    func presentQuickFilterSheet() {
      self.presentHostedSheet(QuickFilterSheet(), opensAtHalfHeight: true)
    }

    func presentResumableLensTuner() {
      let capturedAppState = self.appState
      let tuner = NavigationStack {
        SceneIntelligenceOnboardingView(
          mode: .tuneExistingFeed,
          onComplete: { [weak self] in
            capturedAppState.onboardingManager.dismissResumableLensPill(for: capturedAppState.userDID)
            self?.dismissActiveSheet()
          },
          onSkip: { [weak self] in
            self?.dismissActiveSheet()
          }
        )
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Close", comment: "Close button for Lens tuner sheet.")) { [weak self] in
              self?.dismissActiveSheet()
            }
          }
        }
      }
      self.presentHostedSheet(tuner)
    }

    func presentFeedInfoSheet() {
      let fetchType = self.feedState.selectedFeed
      let feedTitle = self.feedState.currentFeedName
      let sheet = HomeFeedInfoSheet(
        fetchType: fetchType,
        feedTitle: feedTitle,
        model: self.feedContext,
        onOpenProfile: { [weak self] did in
          self?.dismissActiveSheet {
            self?.navigationPath.wrappedValue.append(NavigationDestination.profile(did))
          }
        },
        onOpenFullPage: { [weak self] destination in
          self?.dismissActiveSheet {
            self?.navigationPath.wrappedValue.append(destination)
          }
        }
      )
      self.presentHostedSheet(sheet) { [weak self] in
        self?.handleFeedInfoDismissed()
      }
    }

    private func handleFeedInfoDismissed() {
      guard let followUp = self.feedContext.pendingInfoFollowUp else { return }
      self.feedContext.pendingInfoFollowUp = nil
      switch followUp {
      case .askCatbird:
        guard case .feed(let uri) = self.feedState.selectedFeed else { return }
        let feedName = self.feedState.currentFeedName
        let feedURI = uri.uriString()
        self.sceneContext.presentCopilot(
          context: .feed(uri: feedURI, name: feedName),
          onConfirmedAction: { [appState = self.appState] proposal in
            try await CopilotProposalCoordinator.executeConfirmed(
              proposal,
              context: .feed(uri: feedURI, name: feedName),
              expectedAccountDID: appState.userDID,
              appState: appState
            )
            await appState.feedLibraryActions.refresh()
          },
          onDedicatedAction: { [weak self] proposal in
            if case .preparePostDraft(let text) = proposal {
              self?.sceneContext.presentPostComposer(initialText: text)
            }
          }
        )
      case .report:
        self.presentFeedReportSheet()
      }
    }

    private func presentFeedReportSheet() {
      guard let client = self.appState.atProtoClient else { return }
      let reportingService = ReportingService(client: client)
      switch self.feedState.selectedFeed {
      case .feed:
        guard let generator = self.feedContext.generator else { return }
        let reportView = ReportFormView(
          reportingService: reportingService,
          subject: reportingService.createFeedSubject(uri: generator.uri, cid: generator.cid),
          contentDescription: String(
            localized: "Feed: \(generator.displayName)",
            comment: "Report sheet target description for a custom feed — variable is the feed display name."
          )
        )
        self.presentHostedSheet(reportView)
      case .list(let uri):
        guard let listDetails = self.feedContext.listDetails else { return }
        let reportView = ReportFormView(
          reportingService: reportingService,
          subject: reportingService.createListSubject(uri: uri, cid: listDetails.cid),
          contentDescription: String(
            localized: "List \"\(listDetails.name)\"",
            comment: "Report sheet target description for a user list — variable is the list name."
          )
        )
        self.presentHostedSheet(reportView)
      default:
        break
      }
    }

    private func presentHostedSheet<Content: View>(
      _ rootView: Content,
      opensAtHalfHeight: Bool = false,
      onDismissed: (@MainActor () -> Void)? = nil
    ) {
      let presenter = self.topMostSheetPresenter()
      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      let container = CatbirdModalContainerController(child: hosting) { [weak self] in
        self?.activeSheetController = nil
        onDismissed?()
      }
      if opensAtHalfHeight, let sheet = container.sheetPresentationController {
        sheet.detents = [.medium(), .large()]
        sheet.prefersGrabberVisible = true
      }
      container.presentationController?.delegate = self
      self.activeSheetController = container
      presenter.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func dismissActiveSheet(completion: (@MainActor () -> Void)? = nil) {
      guard let sheet = self.activeSheetController, sheet.presentingViewController != nil else {
        self.activeSheetController = nil
        completion?()
        return
      }
      self.activeSheetController = nil
      sheet.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled) {
        completion?()
      }
    }

    private func topMostSheetPresenter() -> UIViewController {
      var current: UIViewController = self.tabBarController ?? self
      while let presented = current.presentedViewController, !presented.isBeingDismissed {
        current = presented
      }
      return current
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      if presentationController.presentedViewController === self.activeSheetController {
        self.activeSheetController = nil
      }
    }
  }
#endif
