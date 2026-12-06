import AuthenticationServices
import CatbirdMLSCore
import SwiftUI

/// Explains why encrypted chat can't start yet, in plain words, when the account's PDS lacks
/// `com.atproto.space.*` or the OAuth session is missing Labyrinth Space/blob scopes
/// (`Spec §2`, `§5 I15`). Scope strings and server answers stay under Details for Support.
///
/// Standard Bluesky DMs remain active in Unified Chat even when MLS Spaces chat is unavailable.
struct MLSSpacesRequiredGateView: View {
  let eligibility: SpacesEligibilityStatus
  /// Requests the missing permissions. Receives the presenter for the server's consent
  /// page and returns what to show when the permissions were not granted.
  var onReauthorizeScopes: ((@escaping AuthorizationPresenter) async -> EncryptedChatPermissionFailure?)?
  var onRefreshCheck: (() async -> Void)?

  /// Shows a consent page and returns the URL it finished on.
  typealias AuthorizationPresenter = @MainActor (URL) async throws -> URL

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var isRefreshing = false
  @State private var isRequestingPermissions = false
  @State private var permissionFailure: EncryptedChatPermissionFailure?
  /// Set after Check Again finishes. The gate only stays on screen while the check still fails,
  /// so this is what tells the person their tap did something.
  @State private var checkedAgainWithoutChange = false

  private var headlineText: LocalizedStringResource {
    switch eligibility.reason {
    case .available:
      return LocalizedStringResource("Encrypted Chat Is Ready", comment: "Headline when encrypted chat can be used")
    case .pdsDoesNotSupportSpaces:
      return LocalizedStringResource("Encrypted Chat Isn’t Available", comment: "Headline when the account's server can't hold encrypted chat")
    case .missingOAuthScopes:
      return LocalizedStringResource("Allow Encrypted Chat", comment: "Headline when Catbird needs permission for encrypted chat")
    }
  }

  private var bodyText: String {
    switch eligibility.reason {
    case .available:
      return String(localized: "Encrypted chat is ready to use.", comment: "Encrypted chat gate body when available")
    case .pdsDoesNotSupportSpaces:
      return String(
        localized: "Your account’s server doesn’t support encrypted chat yet.",
        comment: "Encrypted chat gate body when the account's server lacks Spaces"
      )
    case .missingOAuthScopes:
      return String(
        localized: "Catbird needs your permission to keep your encrypted chats and their backup on your account’s server. You’ll confirm on your server’s page.",
        comment: "Encrypted chat gate body when permission is missing"
      )
    }
  }

  private var checkAgainResultText: String {
    switch eligibility.reason {
    case .missingOAuthScopes:
      return String(
        localized: "Still waiting for permission. Tap Allow Access to give it.",
        comment: "Shown after Check Again when permission is still missing"
      )
    case .pdsDoesNotSupportSpaces, .available:
      return String(
        localized: "Your server still doesn’t support encrypted chat.",
        comment: "Shown after Check Again when the server still lacks Spaces"
      )
    }
  }

  private var iconName: String {
    switch eligibility.reason {
    case .available:
      return "checkmark.shield.fill"
    case .pdsDoesNotSupportSpaces:
      return "externaldrive.badge.exclamationmark"
    case .missingOAuthScopes:
      return "lock.shield"
    }
  }

  private var missingScopes: [String] {
    if case .missingOAuthScopes(let scopes) = eligibility.reason {
      return scopes
    }
    return []
  }

  private var hasDetails: Bool {
    permissionFailure?.detail != nil || !missingScopes.isEmpty
  }

  var body: some View {
    VStack(spacing: Space.xl) {
      Spacer(minLength: Space.lg)

      Image(systemName: iconName)
        .appFont(size: 44, weight: .regular, relativeTo: .largeTitle)
        .foregroundStyle(.tint)
        .accessibilityHidden(true)

      VStack(spacing: Space.sm) {
        Text(headlineText)
          .appFont(AppTextRole.title3)
          .fontWeight(.bold)
          .multilineTextAlignment(.center)

        Text(bodyText)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.xxl)
      }

      if eligibility.blueskyDmsAvailable {
        Text("Your Bluesky messages still work as usual.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.xxl)
      }

      HStack(spacing: Space.md) {
        if case .missingOAuthScopes = eligibility.reason, let onReauthorizeScopes {
          Button {
            self.requestPermissions(onReauthorizeScopes)
          } label: {
            if isRequestingPermissions {
              ProgressView()
                .controlSize(.small)
            } else {
              Text("Allow Access")
            }
          }
          .buttonStyle(.catbird(.primary, fullWidth: true))
          .disabled(isRequestingPermissions || isRefreshing)
          .accessibilityIdentifier("mls-spaces-allow-access")
        }

        if let onRefreshCheck {
          Button {
            self.triggerRefresh(onRefreshCheck)
          } label: {
            if isRefreshing {
              ProgressView()
                .controlSize(.small)
            } else {
              Text("Check Again")
            }
          }
          .buttonStyle(.catbird(.tonal, fullWidth: true))
          .disabled(isRefreshing || isRequestingPermissions)
          .accessibilityIdentifier("mls-spaces-check-again")
        }
      }

      if let permissionFailure {
        Text(permissionFailure.message)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.semantic(.danger))
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.xxl)
          .accessibilityIdentifier("mls-spaces-permission-failure")
      } else if checkedAgainWithoutChange {
        Text(checkAgainResultText)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.xxl)
          .accessibilityIdentifier("mls-spaces-check-again-result")
      }

      if hasDetails {
        DisclosureGroup("Details for Support") {
          detailsContent
        }
        .appFont(AppTextRole.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.xxl)
        .accessibilityIdentifier("mls-spaces-details")
      }

      Spacer(minLength: Space.lg)
    }
    .catbirdMeasure(.form)
    .onChange(of: eligibility) { _, _ in
      permissionFailure = nil
      checkedAgainWithoutChange = false
    }
    .accessibilityIdentifier("mls-spaces-required-gate")
  }

  @ViewBuilder
  private var detailsContent: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if let detail = permissionFailure?.detail {
        Text("Server answer")
          .appFont(AppTextRole.caption)
          .fontWeight(.bold)
        Text(verbatim: detail)
          .appFont(AppTextRole.caption2)
          .monospaced()
          .textSelection(.enabled)
      }
      if !missingScopes.isEmpty {
        Text("Permissions requested")
          .appFont(AppTextRole.caption)
          .fontWeight(.bold)
        ForEach(missingScopes, id: \.self) { scope in
          Text(verbatim: scope)
            .appFont(AppTextRole.caption2)
            .monospaced()
            .textSelection(.enabled)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, Space.sm)
  }

  private func requestPermissions(
    _ action: @escaping (@escaping AuthorizationPresenter) async -> EncryptedChatPermissionFailure?
  ) {
    guard !isRequestingPermissions, !isRefreshing else { return }
    isRequestingPermissions = true
    permissionFailure = nil
    checkedAgainWithoutChange = false
    Task { @MainActor in
      let failure = await action { authURL in
        try await self.presentConsent(authURL)
      }
      self.permissionFailure = failure
      self.isRequestingPermissions = false
    }
  }

  @MainActor
  private func presentConsent(_ authURL: URL) async throws -> URL {
    try await webAuthenticationSession.presentEncryptedChatConsent(authURL)
  }

  private func triggerRefresh(_ action: @escaping () async -> Void) {
    guard !isRefreshing, !isRequestingPermissions else { return }
    isRefreshing = true
    permissionFailure = nil
    checkedAgainWithoutChange = false
    Task { @MainActor in
      await action()
      self.isRefreshing = false
      self.checkedAgainWithoutChange = !self.eligibility.eligible
    }
  }
}

/// Compact, dismissible inline notice for the Messages inbox list when encrypted
/// chat needs permissions or isn't supported by the account's server. Keeps
/// Bluesky DMs front and center without a full-screen blocker inside the list.
struct MLSSpacesNoticeCard: View {
  let eligibility: SpacesEligibilityStatus
  var onReauthorizeScopes: ((@escaping MLSSpacesRequiredGateView.AuthorizationPresenter) async -> EncryptedChatPermissionFailure?)?
  var onTurnOffEncryptedChat: (() async -> String?)?
  var onDismiss: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var isWorking = false
  @State private var errorMessage: String?

  private var tone: CatbirdTone {
    switch eligibility.reason {
    case .missingOAuthScopes: return .warning
    case .pdsDoesNotSupportSpaces, .available: return .info
    }
  }

  private var titleText: LocalizedStringResource {
    switch eligibility.reason {
    case .missingOAuthScopes:
      return LocalizedStringResource("Allow Encrypted Chat", comment: "Compact inbox notice title when Spaces OAuth scopes are missing")
    case .pdsDoesNotSupportSpaces:
      return LocalizedStringResource("Encrypted Chat Unavailable", comment: "Compact inbox notice title when the account server lacks Spaces")
    case .available:
      return LocalizedStringResource("Encrypted Chat Ready", comment: "Compact inbox notice title when encrypted chat is available")
    }
  }

  private var bodyText: String {
    switch eligibility.reason {
    case .missingOAuthScopes:
      return String(
        localized: "Allow access on your server to use encrypted chats and backups. Bluesky messages still work as usual.",
        comment: "Compact inbox notice body when Spaces OAuth scopes are missing"
      )
    case .pdsDoesNotSupportSpaces:
      return String(
        localized: "Your account’s server doesn’t support encrypted chat yet. Bluesky messages still work as usual.",
        comment: "Compact inbox notice body when the account server lacks Spaces"
      )
    case .available:
      return String(localized: "Encrypted chat is ready to use.", comment: "Compact inbox notice body when available")
    }
  }

  var body: some View {
    let toneColor = tone.color(in: theme)
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top, spacing: Space.md) {
        Image(systemName: tone.systemImage)
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(toneColor)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(titleText)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
          Text(bodyText)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: Space.xs)

        CatbirdIconButton(
          systemImage: "xmark",
          label: "Dismiss",
          size: .sm,
          style: .quiet,
          action: onDismiss
        )
        .accessibilityIdentifier("mls-spaces-notice-dismiss")
      }

      HStack(spacing: Space.sm) {
        if case .missingOAuthScopes = eligibility.reason, let onReauthorizeScopes {
          Button {
            requestPermissions(onReauthorizeScopes)
          } label: {
            if isWorking {
              ProgressView()
                .controlSize(.small)
            } else {
              Text("Allow Access")
            }
          }
          .buttonStyle(.catbird(.primary, size: .sm))
          .disabled(isWorking)
          .accessibilityIdentifier("mls-spaces-allow-access")
        } else if case .pdsDoesNotSupportSpaces = eligibility.reason, let onTurnOffEncryptedChat {
          Button {
            turnOffEncryptedChat(onTurnOffEncryptedChat)
          } label: {
            if isWorking {
              ProgressView()
                .controlSize(.small)
            } else {
              Text("Turn Off Encrypted Chat")
            }
          }
          .buttonStyle(.catbird(.tonal, size: .sm))
          .disabled(isWorking)
          .accessibilityIdentifier("mls-spaces-turn-off")

          Button("Dismiss", action: onDismiss)
            .buttonStyle(.catbird(.quiet, size: .sm))
            .disabled(isWorking)
        }
      }
      .padding(.leading, Space.xxl)

      if let errorMessage {
        Text(verbatim: errorMessage)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.semantic(.danger))
          .padding(.leading, Space.xxl)
          .accessibilityIdentifier("mls-spaces-notice-error")
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.notice(tone))
    .accessibilityIdentifier("mls-spaces-required-notice")
  }

  private func requestPermissions(
    _ action: @escaping (@escaping MLSSpacesRequiredGateView.AuthorizationPresenter) async -> EncryptedChatPermissionFailure?
  ) {
    guard !isWorking else { return }
    isWorking = true
    errorMessage = nil
    Task { @MainActor in
      let failure = await action { authURL in
        try await webAuthenticationSession.presentEncryptedChatConsent(authURL)
      }
      errorMessage = failure?.message
      isWorking = false
    }
  }

  private func turnOffEncryptedChat(_ action: @escaping () async -> String?) {
    guard !isWorking else { return }
    isWorking = true
    errorMessage = nil
    Task { @MainActor in
      if let failure = await action() {
        errorMessage = failure
      }
      isWorking = false
    }
  }
}
