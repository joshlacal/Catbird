import AuthenticationServices
import OSLog
import SwiftUI

/// Offers Circles where they would otherwise stay hidden because this account never
/// granted the Circle Spaces permission. A tap asks for it, then checks Circles again.
struct EnableCirclesButton: View {
  /// Runs once Circles are confirmed for this account.
  var onEnabled: () -> Void = {}

  @Environment(AppState.self) private var appState
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var isWorking = false
  @State private var message: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "CircleEnablement")

  var body: some View {
    HStack(spacing: Space.sm) {
      Button {
        Task { await enable() }
      } label: {
        if appState.circleEnablementUnconfirmed {
          Label("Check Circles Again", systemImage: "arrow.clockwise")
        } else {
          Label("Turn On Circles", systemImage: "person.2.circle")
        }
      }
      .buttonStyle(.catbird(.tonal, size: .sm, isLoading: isWorking))
      .disabled(isWorking)
      .accessibilityIdentifier("circles.enable")
      .accessibilityHint(Text("Asks permission to use Circles with this account, then checks that your server supports them."))
      if let message {
        Text(message)
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
  }

  @MainActor
  private func enable() async {
    guard !isWorking else { return }
    isWorking = true
    message = nil
    defer { isWorking = false }
    do {
      let outcome = try await CircleEnablement.enable(appState: appState, using: webAuthenticationSession)
      message = CircleEnablement.message(for: outcome)
      if outcome == .enabled { onEnabled() }
    } catch {
      logger.error("Turning on Circles failed: \(error.localizedDescription, privacy: .public)")
      message = (error as? CircleError)?.userFacingMessage(
        action: String(localized: "turn on Circles", comment: "Action phrase when enabling Circles fails")
      ) ?? UserFacingError.message(
        for: error,
        action: String(localized: "turn on Circles", comment: "Action phrase when enabling Circles fails")
      )
    }
  }
}
