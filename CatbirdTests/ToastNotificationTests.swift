import SwiftUI
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@Suite("Toast actions", .serialized)
@MainActor
struct ToastNotificationTests {
  @Test("Only the latest matching notification can act or dismiss, even during a transition")
  func staleViewCannotActOrDismiss() {
    let manager = ToastManager()
    defer { manager.dismiss() }
    var retries: [String] = []
    let original = ToastItem(message: "Post queued", actionTitle: "Retry") { retries.append("first") }
    let followUp = ToastItem(message: "Sent")
    let replacement = ToastItem(message: original.message, actionTitle: "Retry") {
      retries.append("second")
      manager.show(followUp)
    }
    manager.show(original)
    let oldView = ToastView(toast: original) { manager.dismiss(ifCurrent: original.id) }
    manager.show(replacement)
    #expect(manager.currentToast?.id == replacement.id)
    oldView.performAction()
    #expect(oldView.onDismiss() == nil)
    #expect(manager.currentToast?.id == replacement.id)
    #expect(retries.isEmpty)

    let view = ToastView(toast: replacement) { manager.dismiss(ifCurrent: replacement.id) }
    view.performAction()
    view.performAction()
    #expect(retries == ["second"])
    #expect(manager.currentToast == followUp)
  }

  @Test("Plain duplicates extend the visible toast, but never gain or retain a stale action")
  func plainAndActionableNotifications() {
    let manager = ToastManager()
    defer { manager.dismiss() }
    let plain = ToastItem(message: "Sent")
    let actionable = ToastItem(message: plain.message, actionTitle: "Open Chat") {
      Issue.record("Unexpected chat navigation")
    }
    manager.show(plain)
    manager.show(ToastItem(message: plain.message))
    #expect(manager.currentToast == plain)
    manager.show(actionable)
    #expect(manager.currentToast == actionable)
    manager.show(plain)
    #expect(manager.currentToast == plain)
    #expect(manager.currentToast?.action == nil)
  }

  #if os(iOS)
    @Test("The hosted retry button runs the latest share after two failures with identical text")
    func hostedRetryButton() async throws {
      let manager = ToastManager()
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let restore = AppAccessibility.enable()
      let window = UIWindow(windowScene: scene)
      let host = UIHostingController(rootView: Color.clear.toastContainer(using: manager))
      window.rootViewController = host
      window.isHidden = false
      defer {
        manager.dismiss()
        window.isHidden = true
        restore()
      }
      let screen = SpokenScreen(host.view)
      let message = "Could not send"
      var sent: [String] = []
      manager.show(ToastItem(message: message, duration: 30, actionTitle: "Retry") { sent.append("old") })
      try await screen.wait(for: "Retry")
      for post in ["first", "second"] {
        manager.show(ToastItem(message: message, duration: 30, actionTitle: "Try Again") { sent.append(post) })
      }
      try await screen.press("Try Again")
      #expect(sent == ["second"])
      #expect(manager.currentToast == nil)
    }
  #endif
}
