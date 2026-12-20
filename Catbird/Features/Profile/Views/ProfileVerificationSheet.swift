import Petrel
import SwiftUI

struct ProfileVerificationSheet: View {
  let action: ProfileVerificationAction
  var onCompletion: (() -> Void)?

  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @State private var saving = false
  @State private var failure: String?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          Label(action.title, systemImage: action.symbol)
            .appFont(AppTextRole.headline)
          VStack(alignment: .leading, spacing: Space.xs) {
            if !action.displayName.isEmpty {
              Text(verbatim: action.displayName)
                .appFont(AppTextRole.body.weight(.semibold))
            }
            Text(verbatim: "@\(action.handle.description)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
          .textSelection(.enabled)

          if action.isRemoval {
            Text("Remove your verification for this account? Verifications from other people will stay in place.")
              .appFont(AppTextRole.body)
          } else if action.canSubmit {
            Text(
              "Confirm that this account is authentic. Your verification will be public and applies to the name and handle shown here."
            )
            .appFont(AppTextRole.body)
          } else {
            Text("This account needs a display name before you can verify it.")
              .appFont(AppTextRole.body)
          }

          if let failure {
            Text(failure)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.semantic(.danger))
          } else if action.canSubmit {
            Button(role: action.isRemoval ? .destructive : nil) {
              submit()
            } label: {
              Text(action.title)
            }
            .buttonStyle(.catbird(action.isRemoval ? .destructive : .primary, fullWidth: true, isLoading: saving))
            .disabled(saving)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.xl)
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .disabled(saving)
        }
      }
      .interactiveDismissDisabled(saving)
      .onChange(of: AppStateManager.shared.settingsAccountContextRevision) { _, _ in dismiss() }
    }
    .presentationDetents([.medium, .large])
  }

  private func submit() {
    guard !saving, action.canSubmit else { return }
    saving = true
    let revision = AppStateManager.shared.settingsAccountContextRevision
    Task {
      defer { saving = false }
      do {
        let indexed = try await action.perform(in: appState, revision: revision)
        guard SettingsAccountBoundary.isCurrent(appState.userDID, revision: revision) else { return }
        let message: String
        if !indexed {
          message = String(localized: "Saved. Bluesky is still updating the profile.")
        } else if action.isRemoval {
          message = String(localized: "Verification removed.")
        } else {
          message = String(localized: "Verification published.")
        }
        appState.toastManager.show(ToastItem(message: message))
        dismiss()
        onCompletion?()
      } catch {
        guard SettingsAccountBoundary.isCurrent(appState.userDID, revision: revision) else { return }
        if let problem = error as? ProfileVerificationAction.Failure, problem != .unconfirmed {
          failure = String(localized: "The account or verification changed. Refresh the profile and check again.")
        } else {
          failure = String(localized: "Couldn’t confirm the change. Refresh the profile before trying again.")
        }
        appState.notifyProfileUpdated(action.subject.didString())
      }
    }
  }
}
