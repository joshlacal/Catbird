import CatbirdShared
import Foundation
import UIKit

extension ShareViewController {
  /// Stages an OD-1C workspace channel share for main-app handoff when the local delegation
  /// lease is cold or contended, ensuring the Share Extension never races OAuth refresh token
  /// rotation with the main app (`OD-1C` §4.3).
  @discardableResult
  func stageChannelHandoffForMainApp(_ handoff: SharedChannelSendHandoff) -> Bool {
    let defaults = UserDefaults(suiteName: AppGroupConstants.suiteName) ?? .standard
    let staged = SharedChannelSendHandoffStore.stage(handoff, in: defaults)
    if staged {
      openMainAppURL("blue.catbird://share?channelHandoff=1")
    }
    return staged
  }

  func openMainAppURL(_ urlString: String) {
    guard let url = URL(string: urlString) else {
      extensionContext?.completeRequest(returningItems: nil)
      return
    }
    if let app = findUIApplication() {
      app.open(url, options: [:]) { [weak self] _ in
        DispatchQueue.main.async {
          self?.extensionContext?.completeRequest(returningItems: nil)
        }
      }
    } else {
      extensionContext?.open(url) { [weak self] _ in
        DispatchQueue.main.async {
          self?.extensionContext?.completeRequest(returningItems: nil)
        }
      }
    }
  }

  private func findUIApplication() -> UIApplication? {
    var responder: UIResponder? = self
    while let current = responder {
      if let app = current as? UIApplication {
        return app
      }
      responder = current.next
    }
    return nil
  }
}
