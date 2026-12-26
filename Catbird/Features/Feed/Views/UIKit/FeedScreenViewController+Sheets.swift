#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Actions & Sheets

  extension FeedScreenViewController {
    func openFeedCopilot() {
      guard case .feed(let uri) = self.fetchType else { return }
      let feedName = self.resolvedNavigationTitle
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
    }

    func presentQuickFilterSheet() {
      self.presentHostedSheet(QuickFilterSheet(), opensAtHalfHeight: true)
    }

    func presentFeedInfoSheet() {
      let feedTitle = self.resolvedNavigationTitle
      let sheet = HomeFeedInfoSheet(
        fetchType: self.fetchType,
        feedTitle: feedTitle,
        model: self.listContext,
        onOpenProfile: { [weak self] did in
          self?.dismissActiveSheet {
            self?.pathBinding.wrappedValue.append(NavigationDestination.profile(did))
          }
        },
        onOpenFullPage: { [weak self] destination in
          self?.dismissActiveSheet {
            self?.pathBinding.wrappedValue.append(destination)
          }
        }
      )
      self.presentHostedSheet(sheet) { [weak self] in
        self?.handleFeedInfoDismissed()
      }
    }

    private func handleFeedInfoDismissed() {
      guard let followUp = self.listContext.pendingInfoFollowUp else { return }
      self.listContext.pendingInfoFollowUp = nil
      switch followUp {
      case .askCatbird:
        self.openFeedCopilot()
      case .report:
        self.presentFeedReportSheet()
      }
    }

    func presentFeedReportSheet() {
      guard let client = self.appState.atProtoClient else { return }
      let reportingService = ReportingService(client: client)
      switch self.fetchType {
      case .feed:
        guard let generatorView = self.metadata.generator ?? self.listContext.generator else { return }
        let reportView = ReportFormView(
          reportingService: reportingService,
          subject: reportingService.createFeedSubject(uri: generatorView.uri, cid: generatorView.cid),
          contentDescription: String(
            localized: "Feed: \(generatorView.displayName)",
            comment: "Report sheet target description for a custom feed — variable is the feed display name"
          )
        )
        self.presentHostedSheet(reportView)
      case .list(let uri):
        guard let listDetails = self.listContext.listDetails else { return }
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

    func presentShareSheet(url: URL) {
      let presenter = self.topMostSheetPresenter()
      let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      if let popover = activityVC.popoverPresentationController {
        popover.barButtonItem = self.overflowBarButtonItem
      }
      presenter.present(activityVC, animated: !CatbirdUIMotion.isReduceMotionEnabled)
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
