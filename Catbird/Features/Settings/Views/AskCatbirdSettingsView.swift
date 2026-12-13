import OSLog
import SwiftUI

struct AskCatbirdSettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  var initialFocus: SettingsControlID? = nil

  @State private var cloudStatus: CopilotCloudStatus?
  @State private var routeRevision: Int = 0
  @State private var showingHistorySheet: Bool = false
  @State private var historySheetAccountDID: String = ""
  @State private var pendingConversationID: UUID?
  @State private var openedConversation: CopilotConversation?
  @State private var confirmingClearAll: Bool = false
  @State private var errorMessage: String?

  private var settings: AskCatbirdSettings { AskCatbirdSettings.shared }

  private var effectiveRoute: CopilotModelRoute {
    _ = routeRevision
    return CopilotRoutePreference().resolvedRoute(for: appState.userDID, cloudStatus: cloudStatus)
  }

  private var routeBinding: Binding<CopilotModelRoute> {
    Binding(
      get: { effectiveRoute },
      set: { newRoute in
        guard newRoute == .onDevice || cloudStatus?.isSelectable == true else { return }
        CopilotRoutePreference().setRoute(newRoute, for: appState.userDID)
        routeRevision &+= 1
      }
    )
  }

  private var threadSummaryBinding: Binding<Bool> {
    Binding(
      get: { settings.showThreadSummarizePill },
      set: { settings.showThreadSummarizePill = $0 }
    )
  }

  private var composerWritingToolsBinding: Binding<Bool> {
    Binding(
      get: { settings.showComposerWritingTools },
      set: { settings.showComposerWritingTools = $0 }
    )
  }

  private var catchUpBinding: Binding<Bool> {
    Binding(
      get: { settings.offerCatchUpAfterTimeAway },
      set: { settings.offerCatchUpAfterTimeAway = $0 }
    )
  }

  private var modelFootnote: String {
    if let reason = cloudStatus?.unavailableReason {
      return reason
    }
    guard cloudStatus != nil else {
      return String(localized: "Checking Private Cloud Compute availability…", comment: "Settings footer while probing Apple Private Cloud Compute.")
    }
    return String(
      localized: "Private Cloud Compute is the default when available and uses larger Apple models for deeper research; Apple states requests are not stored or accessible to Apple. On Device runs privately on this device and works offline.",
      comment: "Settings footer explaining Ask Catbird model routing and Apple privacy guarantees."
    )
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus) {
      if let errorMessage {
        Section {
          AskCatbirdNotice(
            text: errorMessage,
            icon: "exclamationmark.triangle.fill",
            tone: .danger,
            onDismiss: { self.errorMessage = nil }
          )
        }
      }

      Section {
        scopeRow("Current account on this device")
        Picker("Default Model", selection: routeBinding) {
          Label("Private Cloud Compute", systemImage: "lock.icloud")
            .tag(CopilotModelRoute.privateCloudCompute)
            .selectionDisabled(cloudStatus?.isSelectable != true)
          Label("On Device", systemImage: "iphone")
            .tag(CopilotModelRoute.onDevice)
        }
        .settingsControl(.init(rawValue: "askCatbird.modelRoute"))
      } header: {
        Text("Model")
      } footer: {
        Text(modelFootnote)
      }

      Section {
        scopeRow("This device")
        Toggle("Long-Thread Summary Pill", isOn: threadSummaryBinding)
          .settingsControl(.init(rawValue: "askCatbird.threadSummarizePill"))

        Toggle("Composer Writing Tools", isOn: composerWritingToolsBinding)
          .settingsControl(.init(rawValue: "askCatbird.composerWritingTools"))

        Toggle("Catch-Up Prompt After Time Away", isOn: catchUpBinding)
          .settingsControl(.init(rawValue: "askCatbird.catchUpPrompt"))
      } header: {
        Text("Quiet Assists")
      } footer: {
        Text("Applies to all accounts on this device. Optional prompts stay out of the way until you ask. Ask Catbird only reads public Bluesky content and your saved lists or bookmarks when you ask—never private messages, Circles, or moderation lists.")
      }

      Section {
        scopeRow("Current account on this device")
        Button {
          historySheetAccountDID = appState.userDID
          pendingConversationID = nil
          showingHistorySheet = true
        } label: {
          HStack(spacing: Space.md) {
            Label("Browse All Conversations", systemImage: "clock.arrow.circlepath")
              .foregroundStyle(theme.text(.primary))
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
              .appFont(AppTextRole.footnote.weight(.semibold))
              .foregroundStyle(theme.text(.tertiary))
              .accessibilityHidden(true)
          }
          .frame(minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsControl(.init(rawValue: "askCatbird.history"))

        Button(role: .destructive) {
          confirmingClearAll = true
        } label: {
          Label("Clear All History", systemImage: "trash")
            .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        }
        .settingsControl(.init(rawValue: "askCatbird.clearHistory"))
      } header: {
        Text("History")
      } footer: {
        Text("Saved conversations stay on this device and are kept separate for each account.")
      }
    }
    .navigationTitle("Ask Catbird")
    .platformInlineNavigationTitle()
    .task(id: appState.userDID) {
      routeRevision &+= 1
      pendingConversationID = nil
      cloudStatus = await CopilotCloudStatus.current()
    }
    .sheet(isPresented: $showingHistorySheet, onDismiss: {
      guard let selectedID = pendingConversationID else { return }
      let expectedAccountDID = historySheetAccountDID
      pendingConversationID = nil
      Task { await openConversation(id: selectedID, expectedAccountDID: expectedAccountDID) }
    }) {
      let scopedAccountDID = historySheetAccountDID
      AskCatbirdHistorySheet(
        accountDID: scopedAccountDID,
        onSelect: { conversationID in
          pendingConversationID = conversationID
        },
        onDelete: { conversationID in
          guard !scopedAccountDID.isEmpty, appState.userDID == scopedAccountDID else { return }
          try? await CopilotHistoryStore.shared.delete(
            conversationID: conversationID,
            accountDID: scopedAccountDID
          )
        },
        onClearAll: {
          guard !scopedAccountDID.isEmpty, appState.userDID == scopedAccountDID else { return }
          await CopilotHistoryStore.shared.clear(accountDID: scopedAccountDID)
        }
      )
    }
    .sheet(item: $openedConversation) { conversation in
      CatbirdCopilotSheet(
        context: conversation.context,
        initialConversation: conversation
      )
      .catbirdSheetChrome(detents: [.medium, .large])
    }
    .confirmationDialog(
      "Clear All Ask Catbird History?",
      isPresented: $confirmingClearAll,
      titleVisibility: .visible
    ) {
      Button("Clear All History", role: .destructive) {
        let targetAccountDID = appState.userDID
        Task {
          guard !targetAccountDID.isEmpty, appState.userDID == targetAccountDID else { return }
          await CopilotHistoryStore.shared.clear(accountDID: targetAccountDID)
          guard appState.userDID == targetAccountDID else { return }
          appState.toastManager.show(ToastItem(message: "Cleared Ask Catbird history", icon: "trash"))
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This deletes every saved Ask Catbird conversation for this account.")
    }
  }

  private func scopeRow(_ scope: LocalizedStringKey) -> some View {
    LabeledContent {
      Text(scope)
    } label: {
      Text("Applies to", comment: "Settings row label indicating whether a setting applies to the current account or this device.")
    }
  }

  @MainActor
  private func openConversation(id: UUID, expectedAccountDID: String) async {
    guard !expectedAccountDID.isEmpty, appState.userDID == expectedAccountDID else { return }
    do {
      if let conversation = try await CopilotHistoryStore.shared.conversation(id: id, accountDID: expectedAccountDID),
         appState.userDID == expectedAccountDID,
         conversation.accountDID == expectedAccountDID {
        openedConversation = conversation
      }
    } catch {
      guard appState.userDID == expectedAccountDID else { return }
      Logger(subsystem: "blue.catbird", category: "AskCatbirdSettings")
        .error("Failed to open Ask Catbird conversation: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "open this conversation", comment: "Action phrase when opening an Ask Catbird conversation fails")
      )
    }
  }
}
