import CatbirdMLSCore
import OSLog
import SwiftUI

/// Compact opt-in gate displayed inline when Encrypted Chat isn't enabled.
struct MLSOptInGateView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var isOptingIn = false
  @State private var optInError: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSOptInGate")

  private var isEnabled: Bool {
    appState.isMLSRuntimeAllowed
  }

  var body: some View {
    if let eligibility = appState.spacesEligibility, !eligibility.eligible {
      MLSSpacesRequiredGateView(
        eligibility: eligibility,
        onReauthorizeScopes: { present in
          await appState.reauthorizeSpacesForMLS(present: present)
        },
        onRefreshCheck: {
          await optIn()
        }
      )
    } else {
      VStack(spacing: Space.xxl) {
        Spacer()

        Image(systemName: "lock.shield")
          .appFont(size: 48, weight: .regular, relativeTo: .largeTitle)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)

        Text("Encrypted Chat")
          .appFont(AppTextRole.title3.weight(.semibold))
          .foregroundStyle(theme.text(.primary))

        Text("End-to-end encrypted direct and group messages alongside your Bluesky chats.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.x3l)

        if isOptingIn {
          ProgressView("Enabling Encrypted Chat…")
        } else {
          Toggle(isOn: Binding(
            get: { isEnabled },
            set: { newValue in
              if newValue {
                Task { await optIn() }
              }
            }
          )) {
            Text("Enable Encrypted Chat")
              .appFont(AppTextRole.body.weight(.medium))
          }
          .toggleStyle(.switch)
          .padding(.horizontal, Space.x5l)
        }

        if let optInError {
          CatbirdNotice(
            tone: .danger,
            message: Text(verbatim: optInError)
          )
          .padding(.horizontal, Space.xl)
          .accessibilityIdentifier("mlsOptIn.error")
        }

        Spacer()
      }
    }
  }

  @MainActor
  private func optIn() async {
    guard !isOptingIn else { return }
    isOptingIn = true
    optInError = nil
    defer { isOptingIn = false }
    // Turning this on is the user's choice; a failure or an ineligible account leaves the
    // preference on and explains what went wrong inline.
    do {
      try await appState.optInToMLSChat()
      logger.info("Successfully enabled Encrypted Chat via MLSClientCoordinator")
    } catch {
      logger.error("Failed to enable Encrypted Chat: \(error.localizedDescription)")
      optInError = ChatFailureMessage.text(for: error, context: .turnOnEncryptedChat)
    }
  }
}
