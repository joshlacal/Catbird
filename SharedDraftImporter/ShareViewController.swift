import CatbirdShared
import Foundation
import OSLog
import SwiftUI
import UIKit

private let logger = Logger(subsystem: "blue.catbird", category: "ShareExtension")

/// Hosts the native SwiftUI inline share composer and coordinates App Group draft staging,
/// app handoff (`blue.catbird://share?account=<did>`), and temporary media cleanup.
@MainActor
final class ShareViewController: UIViewController {
  private let viewModel = ShareComposerViewModel()
  private var hostingController: UIHostingController<ShareComposerView>?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    embedComposerView()

    let inputItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
    Task { @MainActor [weak self] in
      guard let self else { return }
      await self.viewModel.load(from: inputItems)
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isBeingDismissed || isMovingFromParent {
      viewModel.cleanupTemporaryFilesIfUncommitted()
    }
  }

  private func embedComposerView() {
    let rootView = ShareComposerView(
      viewModel: viewModel,
      onCancel: { [weak self] in
        self?.handleCancel()
      },
      onOpenInCatbird: { [weak self] in
        self?.handleOpenInCatbird()
      },
      onSaveDraft: { [weak self] in
        self?.handleSaveDraft()
      }
    )

    let controller = UIHostingController(rootView: rootView)
    controller.view.backgroundColor = .systemBackground
    controller.view.translatesAutoresizingMaskIntoConstraints = false

    addChild(controller)
    view.addSubview(controller.view)
    NSLayoutConstraint.activate([
      controller.view.topAnchor.constraint(equalTo: view.topAnchor),
      controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    controller.didMove(toParent: self)
    hostingController = controller
  }

  private func handleCancel() {
    viewModel.cleanupTemporaryFilesIfUncommitted()
    finish()
  }

  private func handleSaveDraft() {
    guard viewModel.stagePayloadForSelectedAccount() != nil else { return }
    let confirmation = String(
      localized: "Draft Saved",
      comment: "Inline confirmation shown briefly after saving a draft from the Share Extension."
    )
    viewModel.markSavedInline(message: confirmation)
    finishAfterBriefConfirmation(delayNanoseconds: 750_000_000)
  }

  private func handleOpenInCatbird() {
    guard let accountDID = viewModel.stagePayloadForSelectedAccount() else { return }
    guard let url = ShareComposerHelpers.shareHandoffURL(accountDID: accountDID) else {
      finishWithInlineFallbackConfirmation()
      return
    }
    openAppURL(url)
  }

  private func finish() {
    extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
  }

  private func finishAfterBriefConfirmation(delayNanoseconds: UInt64) {
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: delayNanoseconds)
      self?.finish()
    }
  }

  private func finishWithInlineFallbackConfirmation() {
    logger.info("SharedDraftImporter: Host app did not open Catbird; confirming staged draft inline")
    let confirmation = String(
      localized: "Draft Saved — Open Catbird to Finish",
      comment: "Inline confirmation when the host app prevents switching directly into Catbird."
    )
    viewModel.markSavedInline(message: confirmation)
    finishAfterBriefConfirmation(delayNanoseconds: 1_100_000_000)
  }
}

// MARK: - App Handoff

extension ShareViewController {
  private func openAppURL(_ url: URL) {
    if let windowScene = view.window?.windowScene {
      windowScene.open(url, options: nil) { [weak self] opened in
        Task { @MainActor [weak self] in
          guard let self else { return }
          if opened {
            self.finish()
          } else {
            self.openViaExtensionContext(url: url)
          }
        }
      }
      return
    }
    openViaExtensionContext(url: url)
  }

  private func openViaExtensionContext(url: URL) {
    guard let extensionContext else {
      openViaHostApplication(url: url)
      return
    }
    extensionContext.open(url) { [weak self] opened in
      Task { @MainActor [weak self] in
        guard let self else { return }
        if opened {
          self.finish()
        } else {
          self.openViaHostApplication(url: url)
        }
      }
    }
  }

  private func openViaHostApplication(url: URL) {
    guard let application = hostApplication() else {
      finishWithInlineFallbackConfirmation()
      return
    }
    application.open(url, options: [:]) { [weak self] opened in
      Task { @MainActor [weak self] in
        guard let self else { return }
        if opened {
          self.finish()
        } else {
          self.finishWithInlineFallbackConfirmation()
        }
      }
    }
  }

  private func hostApplication() -> UIApplication? {
    var responder: UIResponder? = self
    while let current = responder {
      if let application = current as? UIApplication {
        return application
      }
      responder = current.next
    }
    return nil
  }
}
