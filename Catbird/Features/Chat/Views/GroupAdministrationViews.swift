import OSLog
import SwiftUI
import Petrel

// MARK: - Add Members

/// Owner-only sheet for adding members to a Bluesky group conversation,
/// reusing the shared contact picker from the new-conversation flow.
struct AddGroupMembersSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  let convoId: String
  let existingMemberDIDs: Set<String>

  @State private var selectedDIDs: Set<String> = []
  @State private var selectionOrder: [String] = []
  @State private var selectedProfiles: [String: MLSParticipantViewModel] = [:]
  @State private var isAdding = false
  @State private var errorMessage: String?

  /// Selections that aren't already in the group; the picker has no exclusion
  /// support, so already-added picks are silently dropped at submit time.
  private var newMemberDIDs: [String] {
    selectionOrder.filter { !existingMemberDIDs.contains($0) }
  }

  var body: some View {
    NavigationStack {
      ContactSearchList(
        selectionMode: .multi,
        showMLSStatus: false,
        selectedDIDs: $selectedDIDs,
        selectionOrder: $selectionOrder,
        selectedProfiles: $selectedProfiles
      )
      .navigationTitle("Add Members")
    #if os(iOS)
      .toolbarTitleDisplayMode(.inline)
    #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            dismiss()
          }
          .disabled(isAdding)
        }

        ToolbarItem(placement: .confirmationAction) {
          if isAdding {
            ProgressView()
              .scaleEffect(0.8)
          } else {
            Button("Add") {
              addSelectedMembers()
            }
            .disabled(newMemberDIDs.isEmpty)
          }
        }
      }
      .alert("Error", isPresented: errorAlertBinding) {
        Button("OK") {
          errorMessage = nil
        }
      } message: {
        if let errorMessage {
          Text(errorMessage)
        } else {
          Text("An unknown error occurred")
        }
      }
    }
    .catbirdSheetChrome()
  }

  private var errorAlertBinding: Binding<Bool> {
    Binding(
      get: { errorMessage != nil },
      set: { if !$0 { errorMessage = nil } }
    )
  }

  private func addSelectedMembers() {
    let members = newMemberDIDs
    Task {
      isAdding = true
      defer { isAdding = false }
      do {
        try await appState.chatManager.addGroupMembers(convoId: convoId, memberDIDs: members)
        dismiss()
      } catch {
        Logger(subsystem: "blue.catbird", category: "GroupAdministration").error(
          "Failed to add group members: \(error.localizedDescription, privacy: .public)")
        errorMessage = UserFacingError.message(
          for: error,
          action: String(
            localized: "add these members", comment: "Action phrase when adding members to a group chat fails")
        )
      }
    }
  }
}

// MARK: - Join Requests

/// Owner-only list of pending join requests with approve/reject actions.
struct GroupJoinRequestsView: View {
  @Environment(AppState.self) private var appState

  let convoId: String

  @State private var requests: [ChatBskyGroupDefs.JoinRequestView] = []
  @State private var isLoading = true
  @State private var processing: [String: JoinRequestRow.Action] = [:]
  @State private var loadFailure: String?
  @State private var errorMessage: String?

  var body: some View {
    SettingsList {
      if let loadFailure {
        Section {
          CatbirdNotice(
            tone: .danger,
            message: Text(loadFailure),
            actionTitle: Text("Try Again"),
            action: loadAgain
          )
          .catbirdNoticeRow()
        }
      }

      if isLoading {
        HStack {
          Spacer()
          ProgressView()
          Spacer()
        }
        .listRowBackground(Color.clear)
      } else if requests.isEmpty {
        if loadFailure == nil {
          CatbirdEmptyState(
            "No Join Requests",
            message: "When someone asks to join through the invite link, their request will show up here."
          )
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
        }
      } else {
        ForEach(requests, id: \.requestedBy.did) { request in
          JoinRequestRow(
            request: request,
            processing: processing[request.requestedBy.did.didString()],
            onApprove: { resolve(request, approve: true) },
            onReject: { resolve(request, approve: false) }
          )
        }
      }
    }
    .catbirdAnimation(Motion.enter, value: requests.map { $0.requestedBy.did })
    .navigationTitle("Join Requests")
  #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
  #endif
    .task {
      await loadRequests()
    }
    .refreshable {
      await loadRequests()
    }
    .alert("Error", isPresented: errorAlertBinding) {
      Button("OK") {
        errorMessage = nil
      }
    } message: {
      if let errorMessage {
        Text(errorMessage)
      } else {
        Text("An unknown error occurred")
      }
    }
  }

  private var errorAlertBinding: Binding<Bool> {
    Binding(
      get: { errorMessage != nil },
      set: { if !$0 { errorMessage = nil } }
    )
  }

  private func loadAgain() {
    loadFailure = nil
    isLoading = requests.isEmpty
    Task { await loadRequests() }
  }

  private func loadRequests() async {
    do {
      requests = try await appState.chatManager.listJoinRequests(convoId: convoId)
      loadFailure = nil
      isLoading = false
      await appState.chatManager.markJoinRequestsRead(convoId: convoId)
    } catch {
      guard !Task.isCancelled else { return }
      Logger(subsystem: "blue.catbird", category: "GroupAdministration").error(
        "Failed to load group join requests: \(error.localizedDescription, privacy: .public)")
      loadFailure = UserFacingError.message(
        for: error,
        action: String(localized: "load join requests", comment: "Action phrase when loading group join requests fails")
      )
      isLoading = false
    }
  }

  private func resolve(_ request: ChatBskyGroupDefs.JoinRequestView, approve: Bool) {
    let memberDID = request.requestedBy.did.didString()
    Task {
      processing[memberDID] = approve ? .approve : .reject
      defer { processing[memberDID] = nil }
      do {
        if approve {
          try await appState.chatManager.approveJoinRequest(convoId: convoId, memberDID: memberDID)
        } else {
          try await appState.chatManager.rejectJoinRequest(convoId: convoId, memberDID: memberDID)
        }
        requests.removeAll { $0.requestedBy.did.didString() == memberDID }
      } catch {
        Logger(subsystem: "blue.catbird", category: "GroupAdministration").error(
          "Failed to resolve group join request (approve=\(approve)): \(error.localizedDescription, privacy: .public)")
        let action =
          approve
          ? String(
            localized: "approve this join request", comment: "Action phrase when approving a group join request fails")
          : String(
            localized: "decline this join request", comment: "Action phrase when rejecting a group join request fails")
        errorMessage = UserFacingError.message(for: error, action: action)
      }
    }
  }
}

private struct JoinRequestRow: View {
  enum Action { case approve, reject }

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale
  let request: ChatBskyGroupDefs.JoinRequestView
  /// The answer being sent, if one is.
  let processing: Action?
  let onApprove: () -> Void
  let onReject: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.md) {
        ChatProfileAvatarView(profile: request.requestedBy, size: AvatarSize.md)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(request.requestedBy.chatDisplayName)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)

          Text(
            "@\(request.requestedBy.handle.description) · \(request.requestedAt.date.formatted(Date.RelativeFormatStyle(presentation: .named, locale: locale)))",
            comment:
              "Join request row subtitle showing handle and relative request time (%1$@ = user handle without @, %2$@ = relative timestamp)"
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
        }

        Spacer(minLength: 0)
      }

      HStack(spacing: Space.sm) {
        Button("Reject", action: onReject)
          .buttonStyle(.catbird(.outline, size: .sm, fullWidth: true, isLoading: processing == .reject))

        Button("Approve", action: onApprove)
          .buttonStyle(.catbird(.primary, size: .sm, fullWidth: true, isLoading: processing == .approve))
      }
      .disabled(processing != nil)
    }
    .padding(.vertical, Space.xs)
  }
}
