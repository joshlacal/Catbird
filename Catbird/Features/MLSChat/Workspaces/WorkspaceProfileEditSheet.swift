import CatbirdMLSCore
import SwiftUI

/// Which workspace the profile sheet was opened for.
struct WorkspaceProfileEditTarget: Identifiable {
  let workspace: WorkspaceSummary
  var id: String { workspace.groupDid }
}

/// Where a workspace admin renames the workspace or changes its description.
struct WorkspaceProfileEditSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  @Bindable var store: WorkspaceStore
  let target: WorkspaceProfileEditTarget

  @State private var name: String
  @State private var descriptionText: String

  init(store: WorkspaceStore, target: WorkspaceProfileEditTarget) {
    self.store = store
    self.target = target
    _name = State(initialValue: target.workspace.displayName)
    _descriptionText = State(initialValue: target.workspace.description ?? "")
  }

  private var edit: WorkspaceProfileEdit {
    WorkspaceProfileEdit(
      displayName: name == target.workspace.displayName ? nil : name,
      description: descriptionText == (target.workspace.description ?? "") ? nil : descriptionText
    )
  }

  private var nameError: String? {
    name.isEmpty || WorkspaceProfileEdit.validName(name) != nil
      ? nil : WorkspaceProfileEditError.badName.errorDescription
  }

  private var descriptionError: String? {
    descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).count
      <= WorkspaceProfileEdit.maximumDescriptionLength
      ? nil : WorkspaceProfileEditError.descriptionTooLong.errorDescription
  }

  private var canSave: Bool {
    WorkspaceProfileEdit.validName(name) != nil && descriptionError == nil
      && edit != WorkspaceProfileEdit() && !store.isSubmitting
  }

  var body: some View {
    NavigationStack {
      SettingsForm {
        if let errorText = store.statusBannerError {
          Section {
            CatbirdNotice(
              tone: .danger,
              message: Text(verbatim: errorText),
              onDismiss: { store.statusBannerError = nil }
            )
            .catbirdNoticeRow()
          }
        }

        Section {
          CatbirdTextField(
            text: $name,
            prompt: String(localized: "Workspace Name", comment: "Workspace name field in the edit sheet."),
            leadingSystemImage: "person.3",
            validationError: nameError
          )
          .accessibilityIdentifier("workspaces.profileEdit.name")
        } header: {
          CatbirdSectionHeader("Name")
        }

        Section {
          CatbirdTextField(
            text: $descriptionText,
            prompt: String(
              localized: "What this workspace is for (optional)",
              comment: "Workspace description placeholder."
            ),
            leadingSystemImage: "text.alignleft",
            validationError: descriptionError
          )
          .accessibilityIdentifier("workspaces.profileEdit.description")
        } header: {
          CatbirdSectionHeader("Description")
        }
      }
      .navigationTitle(Text("Edit Workspace", comment: "Navigation title of the workspace edit sheet."))
      .catbirdSheetToolbar(
        onCancel: { dismiss() },
        confirmTitle: "Save",
        confirmDisabled: !canSave,
        confirmLoading: store.isSubmitting,
        onConfirm: { save() }
      )
    }
    .interactiveDismissDisabled(store.isSubmitting)
    .onAppear { store.statusBannerError = nil }
    .catbirdSheetChrome(detents: [.large])
    .accessibilityIdentifier("workspaces.profileEditSheet")
  }

  private func save() {
    let pending = edit
    Task {
      if await store.updateWorkspaceProfile(appState: appState, workspace: target.workspace, edit: pending) {
        dismiss()
      }
    }
  }
}
