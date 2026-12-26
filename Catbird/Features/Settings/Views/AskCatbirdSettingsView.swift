import OSLog
import SwiftUI

#if canImport(AppKit)
  import AppKit
#endif
#if canImport(UIKit)
  import UIKit
#endif

struct AskCatbirdSettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase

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
      get: { settings.showThreadSummarizePill(for: appState.userDID) },
      set: { settings.setShowThreadSummarizePill($0, for: appState.userDID) }
    )
  }

  private var composerWritingToolsBinding: Binding<Bool> {
    Binding(
      get: { settings.showComposerWritingTools(for: appState.userDID) },
      set: { settings.setShowComposerWritingTools($0, for: appState.userDID) }
    )
  }

  private var catchUpBinding: Binding<Bool> {
    Binding(
      get: { settings.offerCatchUpAfterTimeAway(for: appState.userDID) },
      set: { settings.setOfferCatchUpAfterTimeAway($0, for: appState.userDID) }
    )
  }

  private var availability: AskCatbirdSettingsAvailabilityPresentation {
    AskCatbirdSettingsAvailabilityPresentation(status: CopilotAvailability.status)
  }

  private var modelFootnote: String {
    availability.modelFooter(cloudStatus: cloudStatus)
  }

  var body: some View {
    // The sheet is built when it opens, and what `body` doesn’t read itself would be out of date there.
    let scopedAccountDID = historySheetAccountDID
    SettingsFocusedForm(initialFocus: initialFocus) {
      if availability.showsAvailabilityBanner {
        AskCatbirdAvailabilityBannerSection(
          presentation: availability,
          onOpenSettings: openSystemSettings
        )
      }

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
        } currentValueLabel: {
          Text(routeBinding.wrappedValue == .onDevice ? "On Device" : "Private Cloud Compute")
        }
        .disabled(availability.controlsDisabled)
        .settingsControl(.init(rawValue: "askCatbird.modelRoute"))
      } header: {
        Text("Model")
      } footer: {
        Text(modelFootnote)
      }

      Section {
        scopeRow("This device")
        Toggle("Long-Thread Summary Pill", isOn: threadSummaryBinding)
          .disabled(availability.controlsDisabled)
          .settingsControl(.init(rawValue: "askCatbird.threadSummarizePill"))

        Toggle("Composer Writing Tools", isOn: composerWritingToolsBinding)
          .disabled(availability.controlsDisabled)
          .settingsControl(.init(rawValue: "askCatbird.composerWritingTools"))

        Toggle("Catch-Up Prompt After Time Away", isOn: catchUpBinding)
          .disabled(availability.controlsDisabled)
          .settingsControl(.init(rawValue: "askCatbird.catchUpPrompt"))
      } header: {
        Text("Quiet Assists")
      } footer: {
        Text(availability.quietAssistsFooter)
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
            .foregroundStyle(theme.semantic(.danger))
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
      CopilotAvailability.refreshAsync()
      cloudStatus = await CopilotCloudStatus.current()
    }
    .onChange(of: scenePhase) { _, newPhase in
      guard newPhase == .active else { return }
      CopilotAvailability.refreshAsync()
      Task {
        cloudStatus = await CopilotCloudStatus.current()
      }
    }
    .sheet(isPresented: $showingHistorySheet, onDismiss: {
      guard let selectedID = pendingConversationID else { return }
      let expectedAccountDID = historySheetAccountDID
      pendingConversationID = nil
      Task { await openConversation(id: selectedID, expectedAccountDID: expectedAccountDID) }
    }) {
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
      Text(
        "Applies to",
        comment:
          "Settings row label indicating whether a setting applies to the current account or this device."
      )
    }
  }

  private func openSystemSettings() {
    #if os(iOS)
      if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
      }
    #elseif os(macOS)
      if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
        NSWorkspace.shared.open(url)
      }
    #endif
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
