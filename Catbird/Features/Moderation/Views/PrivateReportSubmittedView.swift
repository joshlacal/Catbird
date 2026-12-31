import Foundation
import SwiftUI

/// Descriptor for a single contextual self-protection action shown after a private report is submitted.
struct PrivateReportSafetyAction: Identifiable {
  enum Role: Equatable, Sendable {
    case standard
    case destructive
  }

  let id: String
  let title: String
  let completedTitle: String
  let systemImage: String
  let role: Role
  let isLoading: Bool
  let isCompleted: Bool
  let isDisabled: Bool
  let accessibilityHint: String?
  let action: () -> Void

  init(
    id: String,
    title: String,
    completedTitle: String,
    systemImage: String,
    role: Role = .standard,
    isLoading: Bool = false,
    isCompleted: Bool = false,
    isDisabled: Bool = false,
    accessibilityHint: String? = nil,
    action: @escaping () -> Void
  ) {
    self.id = id
    self.title = title
    self.completedTitle = completedTitle
    self.systemImage = systemImage
    self.role = role
    self.isLoading = isLoading
    self.isCompleted = isCompleted
    self.isDisabled = isDisabled
    self.accessibilityHint = accessibilityHint
    self.action = action
  }
}

/// Pure eligibility and copy policy for contextual post-report safety actions.
enum PrivateReportSafetyPolicy {
  struct CircleOptions: Equatable, Sendable {
    let canMuteAuthor: Bool
    let canBlockAuthor: Bool
    let canMuteCircle: Bool
    let canRemoveMember: Bool
    let isEncryptedCircle: Bool

    var hasAnyAction: Bool {
      canMuteAuthor || canBlockAuthor || canMuteCircle || canRemoveMember
    }
  }

  struct MLSOptions: Equatable, Sendable {
    let canBlockSender: Bool
    let canLeaveConversation: Bool

    var hasAnyAction: Bool {
      canBlockSender || canLeaveConversation
    }
  }

  static func circleOptions(
    currentUserDID: String?,
    authorDID: String,
    circleOwnerDID: String,
    isCircleMuted: Bool?,
    isCircleEncrypted: Bool
  ) -> CircleOptions {
    let isSelfReport = currentUserDID != nil && currentUserDID == authorDID
    let isOwner = currentUserDID != nil && currentUserDID == circleOwnerDID
    let isAuthorOwner = authorDID == circleOwnerDID

    return CircleOptions(
      canMuteAuthor: !isSelfReport,
      canBlockAuthor: !isSelfReport,
      canMuteCircle: !(isCircleMuted ?? false),
      canRemoveMember: isOwner && !isSelfReport && !isAuthorOwner,
      isEncryptedCircle: isCircleEncrypted
    )
  }

  static func mlsOptions(
    currentUserDID: String?,
    reportedDID: String,
    conversationID: String
  ) -> MLSOptions {
    let isSelfReport = currentUserDID != nil && currentUserDID == reportedDID
    return MLSOptions(
      canBlockSender: !isSelfReport && !reportedDID.isEmpty,
      canLeaveConversation: !conversationID.isEmpty
    )
  }

  static func circleFooter(for options: CircleOptions) -> String? {
    if options.canBlockAuthor && options.canRemoveMember {
      if options.isEncryptedCircle {
        return String(
          localized: """
            Blocking prevents all interaction, declines pending encrypted chat requests, and lets you review and \
            leave shared encrypted chats. Removing a member rotates encryption keys.
            """,
          comment: "Footer on Circle report confirmation explaining blocking and encrypted Circle member removal"
        )
      }
      return String(
        localized: """
          Blocking prevents all interaction, declines pending encrypted chat requests, and lets you review and \
          leave shared encrypted chats. Removing a member revokes their access to this Circle.
          """,
        comment: "Footer on Circle report confirmation explaining blocking and Circle member removal"
      )
    }
    if options.canBlockAuthor {
      return String(
        localized: """
          Muting hides their posts from your feeds. Blocking prevents all interaction, declines pending encrypted \
          chat requests, and lets you review and leave shared encrypted chats.
          """,
        comment: "Footer on Circle report confirmation explaining muting and blocking"
      )
    }
    if options.canMuteCircle {
      return String(
        localized: "Muting a Circle hides its posts and notifications from your feeds.",
        comment: "Footer on Circle report confirmation explaining muting a Circle"
      )
    }
    return nil
  }

  static func mlsFooter(for options: MLSOptions) -> String? {
    if options.canBlockSender && options.canLeaveConversation {
      return String(
        localized: """
          Blocking prevents all interaction and declines pending encrypted chat requests. Leaving removes this \
          chat from your device.
          """,
        comment: "Footer on encrypted chat report confirmation explaining blocking and leaving"
      )
    }
    if options.canBlockSender {
      return String(
        localized: "Blocking prevents all interaction and declines pending encrypted chat requests.",
        comment: "Footer on encrypted chat report confirmation explaining blocking"
      )
    }
    if options.canLeaveConversation {
      return String(
        localized: "Leaving removes you from this encrypted conversation and clears cached images.",
        comment: "Footer on encrypted chat report confirmation explaining leaving an encrypted chat"
      )
    }
    return nil
  }
}

/// Shared post-report confirmation screen for private Circle and encrypted MLS chat reports.
/// Matches `ReportFormView.submittedView` visual language without coupling public labeler logic.
struct PrivateReportSubmittedView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  let confirmationMessage: String
  let actions: [PrivateReportSafetyAction]
  let actionsFooter: String?
  let errorMessage: String?
  let onDone: () -> Void

  init(
    confirmationMessage: String,
    actions: [PrivateReportSafetyAction],
    actionsFooter: String? = nil,
    errorMessage: String? = nil,
    onDone: @escaping () -> Void
  ) {
    self.confirmationMessage = confirmationMessage
    self.actions = actions
    self.actionsFooter = actionsFooter
    self.errorMessage = errorMessage
    self.onDone = onDone
  }

  var body: some View {
    Form {
      confirmationHeaderSection
      if !actions.isEmpty || errorMessage != nil {
        additionalActionsSection
      }
      doneSection
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
    .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
  }

  private var confirmationHeaderSection: some View {
    Section {
      VStack(alignment: .center, spacing: Space.md) {
        Image(systemName: "checkmark.circle.fill")
          .catbirdSymbol(.hero)
          .foregroundStyle(theme.semantic(.success))
          .accessibilityHidden(true)

        Text("Report Submitted")
          .appFont(AppTextRole.title2.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.center)

        Text(confirmationMessage)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.lg)
    }
  }

  private var additionalActionsSection: some View {
    Section {
      ForEach(actions) { item in
        actionRow(for: item)
      }

      if let errorMessage {
        CatbirdNotice(tone: .warning, message: Text(errorMessage))
      }
    } header: {
      Text("Additional Actions")
    } footer: {
      if let actionsFooter {
        Text(actionsFooter)
      }
    }
  }

  private var doneSection: some View {
    Section {
      Button(action: onDone) {
        Text("Done")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      .listRowBackground(Color.clear)
      .accessibilityLabel("Done")
    }
  }

  private func actionRow(for item: PrivateReportSafetyAction) -> some View {
    let labelText = item.isCompleted ? item.completedTitle : item.title
    let buttonRole: ButtonRole? = (item.role == .destructive && !item.isCompleted) ? .destructive : nil

    return Button(role: buttonRole, action: item.action) {
      HStack(spacing: Space.sm) {
        Label(
          labelText,
          systemImage: item.isCompleted ? "checkmark.circle.fill" : item.systemImage
        )
        .appFont(AppTextRole.body)
        .foregroundStyle(rowForegroundStyle(for: item))

        Spacer()

        if item.isLoading {
          ProgressView()
        }
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .disabled(item.isCompleted || item.isLoading || item.isDisabled)
    .accessibilityLabel(labelText)
    .accessibilityHint(item.isCompleted ? "" : (item.accessibilityHint ?? ""))
    .accessibilityAddTraits(item.isCompleted ? .isSelected : [])
  }

  private func rowForegroundStyle(for item: PrivateReportSafetyAction) -> Color {
    if item.isCompleted {
      return theme.semantic(.success)
    }
    if item.role == .destructive {
      return theme.semantic(.danger)
    }
    return theme.text(.primary)
  }
}
