import AuthenticationServices
import CatbirdMLSCore
import OSLog
import SwiftUI

/// Compact opt-in gate displayed inline when Encrypted Chat isn't enabled.
struct MLSOptInGateView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @Environment(\.catbirdTheme) private var theme
  @State private var isOptingIn = false
  @State private var optInError: String?

  /// When set (new-conversation picker), offers a way back to standard Bluesky DMs.
  var onStayInStandardDMs: (() -> Void)? = nil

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

        if let onStayInStandardDMs, !isOptingIn {
          Button {
            OnboardingHaptics.selection()
            onStayInStandardDMs()
          } label: {
            Text("Stay in Standard DMs")
          }
          .buttonStyle(.catbird(.quiet, size: .md))
          .accessibilityIdentifier("chat.mlsOptIn.stayStandardButton")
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
      try await appState.optInToMLSChat(using: webAuthenticationSession)
      logger.info("Successfully enabled Encrypted Chat via MLSClientCoordinator")
    } catch is CancellationError {
      return
    } catch {
      logger.error("Failed to enable Encrypted Chat: \(error.localizedDescription)")
      optInError = ChatFailureMessage.text(for: error, context: .turnOnEncryptedChat)
    }
  }
}

// MARK: - JIT Labyrinth Backup Nudge (dormant until the 3rd encrypted message)

/// Per-account state for the just-in-time backup nudge in the chat list (The Perch).
/// Only bookkeeping lives here; the backup itself goes through the Encrypted Chat Backups hub.
public enum LabyrinthBackupJITCoordinator {
  public static let minimumEncryptedMessagesForJIT: Int = 3

  private static var sharedDefaults: UserDefaults {
    UserDefaults(suiteName: "group.blue.catbird.shared") ?? .standard
  }

  private static func scopedKey(_ suffix: String, for userDID: String) -> String {
    "labyrinth.jit.\(userDID.lowercased()).\(suffix)"
  }

  public static func isConfigured(for userDID: String, defaults: UserDefaults? = nil) -> Bool {
    guard !userDID.isEmpty else { return false }
    return (defaults ?? sharedDefaults).bool(forKey: scopedKey("configured", for: userDID))
  }

  public static func markConfigured(
    _ configured: Bool = true,
    for userDID: String,
    defaults: UserDefaults? = nil
  ) {
    guard !userDID.isEmpty else { return }
    (defaults ?? sharedDefaults).set(configured, forKey: scopedKey("configured", for: userDID))
  }

  public static func isBannerDismissed(for userDID: String, defaults: UserDefaults? = nil) -> Bool {
    guard !userDID.isEmpty else { return false }
    return (defaults ?? sharedDefaults).bool(forKey: scopedKey("bannerDismissed", for: userDID))
  }

  public static func dismissBanner(for userDID: String, defaults: UserDefaults? = nil) {
    guard !userDID.isEmpty else { return }
    (defaults ?? sharedDefaults).set(true, forKey: scopedKey("bannerDismissed", for: userDID))
  }

  public static func localEncryptedMessageCount(for userDID: String, defaults: UserDefaults? = nil) -> Int {
    guard !userDID.isEmpty else { return 0 }
    return (defaults ?? sharedDefaults).integer(forKey: scopedKey("encryptedMessageCount", for: userDID))
  }

  public static func recordEncryptedMessageCount(
    _ count: Int,
    for userDID: String,
    defaults: UserDefaults? = nil
  ) {
    guard !userDID.isEmpty else { return }
    let store = defaults ?? sharedDefaults
    let key = scopedKey("encryptedMessageCount", for: userDID)
    store.set(max(store.integer(forKey: key), count), forKey: key)
  }

  public static func shouldShowJITBanner(
    encryptedMessageCount: Int,
    userDID: String,
    defaults: UserDefaults? = nil
  ) -> Bool {
    guard !userDID.isEmpty else { return false }
    let effectiveCount = max(
      encryptedMessageCount,
      localEncryptedMessageCount(for: userDID, defaults: defaults)
    )
    return effectiveCount >= minimumEncryptedMessagesForJIT
      && !isConfigured(for: userDID, defaults: defaults)
      && !isBannerDismissed(for: userDID, defaults: defaults)
  }
}

/// Chat-list row that nudges the user to protect their encrypted history once they have a few
/// encrypted messages. Opens the existing Encrypted Chat Backups hub on its "protect" screen.
struct LabyrinthBackupInlineBanner: View {
  let userDID: String
  let onConfiguredOrDismissed: () -> Void

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @State private var isShowingBackupHub = false

  private var deviceNoun: String {
    #if os(macOS)
    return String(localized: "Mac")
    #elseif os(iOS)
    return UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "iPad") : String(localized: "iPhone")
    #else
    return String(localized: "device")
    #endif
  }

  var body: some View {
    HStack(spacing: Space.sm) {
      Button {
        OnboardingHaptics.selection()
        isShowingBackupHub = true
      } label: {
        HStack(spacing: Space.sm) {
          Image(systemName: "key.horizontal.fill")
            .foregroundStyle(catbirdTheme.semantic(.encryptionShield))
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text("Keep chat history if you lose this \(deviceNoun)")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(catbirdTheme.text(.primary))
              .lineLimit(2)
            Text("Back up your encrypted chats")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      CatbirdIconButton(
        systemImage: "xmark",
        label: "Dismiss backup reminder",
        size: .sm,
        style: .quiet
      ) {
        LabyrinthBackupJITCoordinator.dismissBanner(for: userDID)
        onConfiguredOrDismissed()
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.xs)
    .catbirdGlass(.regular, in: Radius.lg.shape)
    .sheet(isPresented: $isShowingBackupHub, onDismiss: {
      // The hub owns backup state; once the user has been through it, retire the nudge.
      LabyrinthBackupJITCoordinator.dismissBanner(for: userDID)
      onConfiguredOrDismissed()
    }) {
      NavigationStack {
        LabyrinthSettingsAndRestoreView(
          coordinator: appState.mlsCoordinator,
          currentDeviceId: appState.resolvedMLSDeviceID(),
          initialPresentation: .protect
        )
        .id(appState.mlsCoordinator?.accountDidHash)
      }
      .applyAppStateEnvironment(appState)
    }
    .accessibilityIdentifier("chat.labyrinthJITBanner")
  }
}
