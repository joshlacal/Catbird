import Petrel
import PetrelCatbird
import SwiftUI

/// The form sections accept display state and actions. They never request permissions
/// or open a backup themselves.
struct NewCircleFields: View {
  @Binding var name: String
  @Binding var selectedMembers: [AppBskyActorDefs.ProfileViewBasic]
  let addMembers: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  private var trimmedCharacterCount: Int {
    name.trimmingCharacters(in: .whitespacesAndNewlines).count
  }

  var body: some View {
    Section {
      CatbirdNotice(
        tone: .info,
        title: Text("Private feed for close friends"),
        message: Text(
          "Only people you add can read or reply to posts in this Circle — separate from public Lists and encrypted group chats."
        )
      )
      .catbirdNoticeRow()
    }

    Section("Circle Name") {
      TextField("e.g. Close Friends, Family", text: $name)
        .accessibilityLabel("Circle name")
        .accessibilityHint("Name must be between 1 and 64 characters")

      Text(
        "\(trimmedCharacterCount)/64 characters",
        comment:
          "Character count indicator for Circle name out of 64 maximum characters — %1$lld is the current character count."
      )
      .appFont(AppTextRole.caption2)
      .monospacedDigit()
      .foregroundStyle(trimmedCharacterCount > 64 ? catbirdTheme.semantic(.danger) : catbirdTheme.text(.secondary))
    }

    Section {
      ForEach(selectedMembers, id: \.did) { profile in
        let targetName = profile.displayName ?? "@\(profile.handle)"
        HStack(spacing: Space.md) {
          AsyncProfileImage(
            url: profile.finalAvatarURL(),
            displayName: profile.displayName,
            handle: profile.handle.description,
            size: AvatarSize.md,
            did: profile.did.didString(),
            labels: profile.labels
          )
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(verbatim: profile.displayName ?? "@\(profile.handle)")
              .appFont(AppTextRole.subheadline.weight(.medium))
              .lineLimit(1)
            Text(verbatim: "@\(profile.handle)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .lineLimit(1)
          }
          Spacer()
          CatbirdIconButton(
            systemImage: "minus",
            label: Text(
              "Remove \(targetName)",
              comment:
                "Accessibility label for button to remove an initial member while creating a Circle — %1$@ is their display name or @handle."
            ),
            kind: .destructive,
            size: .sm
          ) {
            selectedMembers.removeAll { $0.did.didString() == profile.did.didString() }
          }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
          Button(role: .destructive) {
            selectedMembers.removeAll { $0.did.didString() == profile.did.didString() }
          } label: {
            Label("Remove", systemImage: "trash")
          }
        }
      }

      Button {
        addMembers()
      } label: {
        Label("Add Members", systemImage: "person.badge.plus")
      }
      .disabled(selectedMembers.count >= 150)
      .accessibilityLabel("Add Members")
      .accessibilityHint("Search for people to add to this Circle")
    } header: {
      Text(
        "Initial Members (\(selectedMembers.count)/150)",
        comment:
          "Section header showing initial Circle members out of maximum 150 — %1$lld is the selected member count."
      )
      .monospacedDigit()
    } footer: {
      Text("You can also add members after the Circle is created.")
    }
  }
}

struct NewCircleEncryptionSummary: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  let supportsImages: Bool
  let needsPermission: Bool
  let eligibilityMessage: String?
  let hasDetails: Bool
  let checkMembers: () -> Void
  let openBackups: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      CatbirdBadge("End-to-end encrypted", systemImage: "lock.fill", tone: .success)
      Text(
        supportsImages
          ? String(localized: "Posts and media in this Circle are encrypted so only members' devices can read them.")
          : String(localized: "Posts in this Circle are encrypted so only members' devices can read them.")
      )
      .appFont(AppTextRole.caption)
      .foregroundStyle(catbirdTheme.text(.secondary))
    }

    if needsPermission {
      Button("Allow Access to Check Members") {
        checkMembers()
      }
      .buttonStyle(.catbird(.tonal, size: .md))
    } else if let message = eligibilityMessage {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdNotice(
          tone: .warning,
          message: Text(message)
        )
        HStack(spacing: Space.sm) {
          Button("Try Again") {
            checkMembers()
          }
          .buttonStyle(.catbird(.tonal, size: .sm))

          if hasDetails {
            Button("Encrypted Chat Backups") {
              openBackups()
            }
            .buttonStyle(.catbird(.outline, size: .sm))
          }
        }
      }
    }
  }
}

struct NewCirclePrivacySection: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    Section {
      Label {
        Text(CircleManagementCopy.addMemberDisclosure)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
      } icon: {
        Image(systemName: "clock.arrow.circlepath")
          .foregroundStyle(catbirdTheme.accentChrome)
      }
      .accessibilityLabel("Membership history disclosure")
    } header: {
      Text("Privacy & Permissions")
    } footer: {
      Text(
        "When you tap Create, Catbird may open a brief browser prompt to approve Circle permissions for your account before activating the Circle."
      )
    }
  }
}

/// Operation status section for `CreateCircleView`.
struct CreateCircleStatusSection: View {
  let model: CircleManagementViewModel
  let isSubmitting: Bool
  let onRetryActivation: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    switch model.state {
    case .submitting:
      Section {
        HStack(spacing: Space.sm) {
          ProgressView()
          Group {
            if model.hasCreatedSpace {
              Text(
                "Activating Circle...",
                comment: "Progress message while activating a newly created Circle with the AppView."
              )
            } else {
              Text(
                "Creating Circle...",
                comment: "Progress message while creating a new Circle Space on the user's PDS."
              )
            }
          }
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
        }
      }
    case .failed(let message), .upgradeIncomplete(let message):
      if message != model.createEligibilityMessage
        && !(model.encryptionAvailability == .checkFailed && message == CircleManagementCopy.encryptionCheckFailed)
      {
        Section {
          CatbirdNotice(
            tone: .error,
            message: Text(message)
          )
          .catbirdNoticeRow()
        }
      }
    case .activationFailed(let message):
      Section {
        CatbirdNotice(
          tone: .warning,
          title: Text("Circle created, but AppView activation failed"),
          message: Text(message),
          actionTitle: Text("Retry Activation"),
          action: onRetryActivation
        )
        .catbirdNoticeRow()
        .disabled(isSubmitting)
        .accessibilityLabel("Retry Circle activation")
      }
    case .complete:
      Section {
        CatbirdNotice(
          tone: .success,
          message: Text("Circle Created Successfully")
        )
        .catbirdNoticeRow()
      }
    case .idle:
      if isSubmitting {
        Section {
          HStack(spacing: Space.sm) {
            ProgressView()
            Text("Authorizing...")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
        }
      }
    }
  }
}

/// Encryption availability and eligibility section for `CreateCircleView`.
struct CreateCircleEncryptionSection: View {
  let model: CircleManagementViewModel
  let availability: CircleEncryptionAvailability
  let supportsImages: Bool
  let onSetupBackups: () -> Void
  let onCheckMembers: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    if availability == .checkFailed {
      Section {
        Label(CircleManagementCopy.encryptionCheckFailed, systemImage: "exclamationmark.triangle")
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
    } else if !model.createEncrypted {
      Section("Encryption") {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text(CircleManagementCopy.availabilityHint(for: availability, flow: .create))
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
          if availability == .notEnrolled {
            Button(CircleManagementCopy.setupEncryptedBackupsCTA, action: onSetupBackups)
              .buttonStyle(.catbird(.tonal, size: .sm))
              .accessibilityIdentifier("createCircle.setupEncryptedBackups")
          }
        }
      }
    } else {
      Section("Encryption") {
        NewCircleEncryptionSummary(
          supportsImages: supportsImages,
          needsPermission: model.needsCreatePermission,
          eligibilityMessage: model.createEligibilityMessage,
          hasDetails: model.createEligibilityDetail != nil,
          checkMembers: onCheckMembers,
          openBackups: onSetupBackups
        )
        ForEach(model.createIneligible, id: \.did) { entry in
          Label(model.ineligibleMessage(for: entry.did), systemImage: "lock.slash")
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
      }
    }
  }
}
