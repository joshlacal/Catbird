import Petrel
import PetrelCatbird
import SwiftUI

/// Member row inside `CircleManagementView` with 40pt `AvatarSize.md`,
/// semantic `CatbirdChip` access indicators, trailing swipe-to-remove,
/// and accessible remove button parity.
struct CircleManagementMemberRow: View {
  let did: DID
  let profile: AppBskyActorDefs.ProfileViewDetailed?
  let pendingBadge: String?
  let permissions: CircleMember?
  let canChangeMembers: Bool
  let onRemove: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  private var memberDisplay: String {
    profile.map { $0.displayName ?? "@\($0.handle)" } ?? did.didString()
  }

  private var permissionChip: (title: LocalizedStringKey, hue: CatbirdHue)? {
    guard let permissions, !permissions.read || !permissions.write else { return nil }
    if permissions.read {
      return ("Read only", .slate)
    }
    if permissions.write {
      return ("Write only", .sky)
    }
    return ("No access", .rosehip)
  }

  var body: some View {
    HStack(spacing: Space.md) {
      if let profile {
        AsyncProfileImage(
          url: URL(string: profile.avatar?.uriString() ?? ""),
          displayName: profile.displayName,
          handle: profile.handle.description,
          size: AvatarSize.md,
          did: profile.did.didString(),
          labels: profile.labels
        )
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(verbatim: profile.displayName ?? "@\(profile.handle)")
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(catbirdTheme.text(.primary))
            .lineLimit(1)
          Text(verbatim: "@\(profile.handle)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .lineLimit(1)
        }
      } else {
        AsyncProfileImage(url: nil, size: AvatarSize.md)
        Text(verbatim: did.didString())
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
          .truncationMode(.middle)
      }

      Spacer(minLength: Space.xs)

      if let pendingBadge {
        CatbirdChip(title: Text(pendingBadge), hue: .goldenrod, size: .sm)
          .accessibilityLabel(pendingBadge)
      }

      if let permission = permissionChip {
        CatbirdChip(title: permission.title, hue: permission.hue, size: .sm)
      }

      CatbirdIconButton(
        systemImage: "minus",
        label: Text(
          "Remove member \(memberDisplay)",
          comment:
            "Accessibility label for button to remove a member from a Circle — %1$@ is the member's name, @handle, or DID."
        ),
        kind: .destructive,
        size: .sm,
        action: onRemove
      )
      .disabled(!canChangeMembers)
      .accessibilityHint("Removes member from this Circle")
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if canChangeMembers {
        Button(role: .destructive, action: onRemove) {
          Label("Remove", systemImage: "trash")
        }
      }
    }
    .accessibilityAction(
      named: Text(
        "Remove member \(memberDisplay)",
        comment:
          "VoiceOver custom action to remove a member from a Circle — %1$@ is the member's name, @handle, or DID."
      )
    ) {
      guard canChangeMembers else { return }
      onRemove()
    }
  }
}

/// Privacy & data disclosures section in `CircleManagementView`.
struct CircleManagementDisclosuresSection: View {
  let addMemberDisclosureText: String

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    Section("Privacy & Data Disclosures") {
      VStack(alignment: .leading, spacing: Space.sm) {
        Label {
          Text(addMemberDisclosureText)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
        } icon: {
          Image(systemName: "clock.arrow.circlepath")
            .foregroundStyle(catbirdTheme.accentChrome)
        }

        Label {
          Text(CircleManagementCopy.removeMemberDisclosure)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
        } icon: {
          Image(systemName: "exclamationmark.shield")
            .foregroundStyle(catbirdTheme.semantic(.warning))
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("Circle privacy and membership disclosures")
    }
  }
}

/// Operation status section using `CatbirdNotice` banners for failed,
/// incomplete upgrade, and AppView activation failure states.
struct CircleManagementOperationStateSection: View {
  let state: CircleManagementState
  let isAuthorizingActivation: Bool
  let onResumeUpgrade: () -> Void
  let onRetryActivation: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    switch state {
    case .submitting:
      Section {
        HStack(spacing: Space.sm) {
          ProgressView()
          Text("Updating Circle...")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
      }
    case .failed(let message):
      Section {
        CatbirdNotice(
          tone: .error,
          title: Text("Circle update failed", comment: "Notice title when a Circle management update fails."),
          message: Text(message)
        )
        .catbirdNoticeRow()
      }
    case .upgradeIncomplete(let message):
      Section {
        CatbirdNotice(
          tone: .warning,
          title: Text(
            "Encryption upgrade incomplete",
            comment: "Notice title when an encrypted Circle upgrade needs to resume."
          ),
          message: Text(message),
          actionTitle: Text(
            "Resume Upgrade",
            comment: "Button title to resume an interrupted Circle encryption upgrade."
          ),
          action: onResumeUpgrade
        )
        .catbirdNoticeRow()
        .disabled(isAuthorizingActivation)
      }
    case .activationFailed(let message):
      Section {
        CatbirdNotice(
          tone: .warning,
          title: Text("AppView activation failed", comment: "Notice title when Circle AppView activation fails."),
          message: Text(message),
          actionTitle: Text("Retry Activation", comment: "Button title to retry Circle AppView activation."),
          action: onRetryActivation
        )
        .catbirdNoticeRow()
        .disabled(isAuthorizingActivation)
        .accessibilityLabel("Retry Circle activation")
      }
    case .complete, .idle:
      EmptyView()
    }
  }
}

/// Lists the members a dry-run wrap could not carry over before the owner confirms the upgrade.
struct CircleManagementUpgradeSheet: View {
  let model: CircleManagementViewModel
  let onCancel: () -> Void
  let onConfirm: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    NavigationStack {
      List {
        if let blocked = model.upgradeBlockedReason {
          Label(blocked, systemImage: "exclamationmark.triangle.fill")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.semantic(.warning))
        }
        ForEach(model.upgradeIneligible, id: \.did) { entry in
          Label(model.ineligibleMessage(for: entry.did), systemImage: "lock.slash")
            .appFont(AppTextRole.subheadline)
        }
      }
      .navigationTitle(CircleManagementCopy.upgradeToEncrypted)
      .platformInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", action: onCancel)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(CircleManagementCopy.upgradeToEncrypted, action: onConfirm)
            .appFont(AppTextRole.body.weight(.semibold))
            .disabled(!model.canConfirmUpgrade)
        }
      }
    }
  }
}

/// Encryption settings section for `CircleManagementView`.
struct CircleManagementEncryptionSection: View {
  let model: CircleManagementViewModel
  let addMemberDisclosureText: String
  let isAuthorizingActivation: Bool
  let onRotateKey: () -> Void
  let onSetupBackups: () -> Void
  let onRunUpgrade: () -> Void
  let onPrepareUpgrade: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    if model.circle.isEncrypted {
      Section("Encryption") {
        Toggle(isOn: Binding(
          get: { model.historyForNewMembers },
          set: { newValue in
            Task { await model.setHistoryForNewMembers(newValue) }
          }
        )) {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(CircleManagementCopy.historyToggleLabel)
            Text(addMemberDisclosureText)
              .appFont(AppTextRole.caption2)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
        }
        .disabled(model.isWritingHistorySetting || model.verifiedRoster == nil)
        .accessibilityLabel(CircleManagementCopy.historyToggleLabel)

        Button(action: onRotateKey) {
          HStack {
            Text(CircleManagementCopy.rotateKeyNow)
            Spacer()
            Image(systemName: "key")
              .foregroundStyle(catbirdTheme.accentText)
              .accessibilityHidden(true)
          }
        }
        .disabled(!model.canRotateKeyNow)
        .accessibilityLabel(CircleManagementCopy.rotateKeyNow)
      }
    } else if let availability = model.encryptionAvailability, !model.encryptionAvailable {
      Section("Encryption") {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text(CircleManagementCopy.availabilityHint(for: availability, flow: .upgrade))
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))

          if availability == .notEnrolled {
            Button(CircleManagementCopy.setupEncryptedBackupsCTA, action: onSetupBackups)
              .buttonStyle(.catbird(.tonal, size: .sm))
              .accessibilityIdentifier("circleManagement.setupEncryptedBackups")
          }
        }
      }
    } else if model.hasIncompleteUpgrade {
      Section("Encryption") {
        Button(CircleManagementCopy.upgradeIncomplete, action: onRunUpgrade)
          .disabled(model.state == .submitting || isAuthorizingActivation)
          .accessibilityLabel(CircleManagementCopy.upgradeIncomplete)
      }
    } else {
      Section("Encryption") {
        Button(action: onPrepareUpgrade) {
          Label(CircleManagementCopy.upgradeToEncrypted, systemImage: "lock")
        }
        .disabled(model.state == .submitting || isAuthorizingActivation || !model.encryptionAvailable)
        .accessibilityLabel(CircleManagementCopy.upgradeToEncrypted)
      }
    }
  }
}
