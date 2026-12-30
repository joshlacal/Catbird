import Petrel
import SwiftUI

/// Inline progress and recoverable retry controls for an active encryption upgrade.
struct CircleUpgradeStatusSection: View {
  let state: CircleManagementState
  let isSubmitting: Bool
  let hasStartedUpgrade: Bool
  let onRetryUpgrade: () -> Void
  let onRetryActivation: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if isSubmitting {
      Section {
        HStack(spacing: Space.sm) {
          ProgressView()
          Text(CircleManagementCopy.upgradeProgressStatus)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }
    } else if case .failed(let message) = state, hasStartedUpgrade {
      Section {
        retryStatusRow(
          tint: theme.semantic(.danger),
          message: message,
          actionTitle: CircleManagementCopy.upgradeRetryAction,
          action: onRetryUpgrade
        )
      }
    } else if case .upgradeIncomplete(let message) = state {
      Section {
        retryStatusRow(
          tint: theme.semantic(.warning),
          message: message,
          actionTitle: CircleManagementCopy.upgradeResumeAction,
          action: onRetryUpgrade
        )
      }
    } else if case .activationFailed(let message) = state {
      Section {
        retryStatusRow(
          tint: theme.semantic(.warning),
          message: CircleManagementCopy.upgradeActivationFailed(message: message),
          actionTitle: CircleManagementCopy.upgradeRetryActivationAction,
          action: onRetryActivation
        )
      }
    }
  }

  private func retryStatusRow(
    tint: Color,
    message: String,
    actionTitle: String,
    action: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top, spacing: Space.sm) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(tint)
          .accessibilityHidden(true)
        Text(message)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(tint)
      }
      Button(actionTitle, action: action)
        .buttonStyle(.catbird(.tonal, size: .sm))
        .disabled(isSubmitting)
    }
  }
}

/// Reusable icon + title/subtitle row inside `CircleUpgradeEncryptionSheet`.
struct CircleUpgradeInfoRow: View {
  let systemImage: String
  let tint: Color
  let title: String
  var subtitle: String?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(alignment: subtitle == nil ? .center : .top, spacing: Space.md) {
      Image(systemName: systemImage)
        .foregroundStyle(tint)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
        if let subtitle {
          Text(subtitle)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }
    }
  }
}

/// Read-only list of eligible Circle members who will carry over into the
/// new encrypted Space.
struct CircleUpgradeMembersReviewView: View {
  let dids: [DID]
  let profiles: [String: AppBskyActorDefs.ProfileViewDetailed]
  let knownHandles: [String: String]

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Form {
      Section {
        ForEach(dids, id: \.self) { did in
          let didString = did.didString()
          CircleMemberIdentity(
            did: did,
            profile: profiles[didString],
            fallbackHandle: knownHandles[didString]
          )
        }
      } footer: {
        Text(CircleManagementCopy.upgradeReviewMembersFooter)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .navigationTitle(CircleManagementCopy.upgradeReviewMembersTitle)
    .platformInlineNavigationTitle()
  }
}
