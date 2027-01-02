import CatbirdMLSCore
import SwiftUI

/// Which channel the edit sheet was opened for.
struct WorkspaceChannelEditTarget: Identifiable {
  let workspace: WorkspaceSummary
  let channel: ChannelRecordDto
  var id: String { "\(workspace.groupDid)/\(channel.spaceUri)/\(channel.rkey)" }
}

/// Where a workspace admin renames a channel, changes its topic, who can post or its category, or
/// archives it.
struct WorkspaceChannelEditSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  @Bindable var store: WorkspaceStore
  let target: WorkspaceChannelEditTarget

  @State private var name: String
  @State private var topic: String
  @State private var postPolicy: ChannelPostPolicy
  @State private var categoryRkey: String
  @State private var isConfirmingArchive = false

  init(store: WorkspaceStore, target: WorkspaceChannelEditTarget) {
    self.store = store
    self.target = target
    _name = State(initialValue: target.channel.name)
    _topic = State(initialValue: target.channel.topic ?? "")
    _postPolicy = State(initialValue: target.channel.postPolicy)
    _categoryRkey = State(initialValue: Self.listedCategoryRkey(of: target))
  }

  /// The channel's category, or empty when it has none the workspace lists.
  private static func listedCategoryRkey(of target: WorkspaceChannelEditTarget) -> String {
    let rkey = target.channel.categoryRkey
    return target.workspace.categories.contains { $0.rkey == rkey } ? rkey ?? "" : ""
  }

  private var edit: WorkspaceChannelEdit {
    WorkspaceChannelEdit(
      name: name == target.channel.name ? nil : name,
      topic: topic == (target.channel.topic ?? "") ? nil : topic,
      postPolicy: postPolicy == target.channel.postPolicy ? nil : postPolicy,
      categoryRkey: categoryRkey == Self.listedCategoryRkey(of: target) ? nil : categoryRkey
    )
  }

  private var canSave: Bool {
    WorkspaceChannelEdit.validName(name) != nil && edit != WorkspaceChannelEdit() && !store.isSubmitting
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
        detailSections
        WorkspaceChannelEditPolicySection(
          categories: target.workspace.categories,
          postPolicy: $postPolicy,
          categoryRkey: $categoryRkey
        )
        archiveSection
      }
      .navigationTitle(Text("Edit Channel", comment: "Navigation title of the channel edit sheet."))
      .catbirdSheetToolbar(
        onCancel: { dismiss() },
        confirmTitle: "Save",
        confirmDisabled: !canSave,
        confirmLoading: store.isSubmitting,
        onConfirm: { save(edit) }
      )
    }
    .interactiveDismissDisabled(store.isSubmitting)
    .onAppear { store.statusBannerError = nil }
    .catbirdSheetChrome(detents: [.large])
    .accessibilityIdentifier("workspaces.channelEditSheet")
  }

  @ViewBuilder
  private var detailSections: some View {
    Section {
      CatbirdTextField(
        text: $name,
        prompt: String(localized: "Channel Name", comment: "Channel name field in the edit sheet."),
        leadingSystemImage: "number",
        autocorrectionDisabled: true
      )
      .accessibilityIdentifier("workspaces.channelEdit.name")
    } header: {
      CatbirdSectionHeader("Channel Name")
    }

    Section {
      CatbirdTextField(
        text: $topic,
        prompt: String(localized: "Topic (optional)", comment: "New channel topic placeholder."),
        leadingSystemImage: "text.alignleft"
      )
      .accessibilityIdentifier("workspaces.channelEdit.topic")
    } header: {
      CatbirdSectionHeader("Topic")
    }
  }

  private var archiveSection: some View {
    Section {
      Button {
        isConfirmingArchive = true
      } label: {
        if target.channel.archived {
          Text("Unarchive Channel", comment: "Button bringing back an archived channel.")
        } else {
          Text("Archive Channel", comment: "Button archiving a channel.")
        }
      }
      .buttonStyle(.catbird(target.channel.archived ? .tonal : .destructive, size: .md, fullWidth: true))
      .disabled(store.isSubmitting)
      .accessibilityIdentifier("workspaces.channelEdit.archive")
      .confirmationDialog(
        target.channel.archived
          ? Text("Unarchive #\(target.channel.name)?", comment: "Title confirming unarchiving a channel.")
          : Text("Archive #\(target.channel.name)?", comment: "Title confirming archiving a channel."),
        isPresented: $isConfirmingArchive,
        titleVisibility: .visible
      ) {
        if target.channel.archived {
          Button {
            save(WorkspaceChannelEdit(archived: false))
          } label: {
            Text("Unarchive Channel", comment: "Button bringing back an archived channel.")
          }
        } else {
          Button(role: .destructive) {
            save(WorkspaceChannelEdit(archived: true))
          } label: {
            Text("Archive Channel", comment: "Button archiving a channel.")
          }
        }
      } message: {
        archiveExplanation
      }
    } footer: {
      archiveExplanation
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
    }
  }

  private var archiveExplanation: Text {
    target.channel.archived
      ? Text("People can post in it again.", comment: "Explains unarchiving a channel.")
      : Text(
        "Archived channels are read-only. People keep their history.",
        comment: "Explains archiving a channel."
      )
  }

  private func save(_ change: WorkspaceChannelEdit) {
    Task {
      if await store.updateChannel(
        appState: appState,
        workspace: target.workspace,
        channel: target.channel,
        edit: change
      ) {
        dismiss()
      }
    }
  }
}
