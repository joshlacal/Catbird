import Petrel
import SwiftUI

/// Wrapper giving `LabelerViewDetailed` stable `Hashable` identity for `navigationDestination(item:)`.
struct PreviewedLabeler: Hashable {
  let labeler: AppBskyLabelerDefs.LabelerViewDetailed

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.labeler.uri == rhs.labeler.uri }
  func hash(into hasher: inout Hasher) { hasher.combine(labeler.uri) }
}

/// Unified Moderation Services hub: Active Services (Bluesky Moderation, Catbird Anti-Spam,
/// subscribed third-party labelers), Suggested Services, live typeahead, and exact handle/DID lookup.
struct LabelerSettingsView: View {
  @Environment(AppState.self) var appState
  let initialFocus: SettingsControlID?

  @State var viewModel = ModerationServicesHubViewModel()
  @State var pendingRemoval: AppBskyLabelerDefs.LabelerViewDetailed?
  @State var previewed: PreviewedLabeler?

  init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus, isReady: viewModel.hasConfirmedPreferences) {
      if let actionError = viewModel.actionError {
        Section {
          CatbirdNotice(tone: .danger, message: Text(actionError)).catbirdNoticeRow()
        }
      }
      if viewModel.search.isIdle {
        activeServicesSection
        unavailableServicesSection
        suggestedServicesSection
      } else {
        searchResultsSection
      }
      if let errorMessage = viewModel.errorMessage {
        Section {
          CatbirdNotice(
            tone: .warning,
            message: Text(errorMessage),
            actionTitle: Text("Try Again"),
            action: { Task { await viewModel.load(in: appState) } }
          )
          .accessibilityIdentifier("moderation.labelers.retry")
          .catbirdNoticeRow()
        }
      }
    }
    .navigationTitle("Moderation Services")
    .modifier(
      LabelerSettingsSearchModifier(
        searchText: $viewModel.searchText,
        onSubmit: { viewModel.triggerDirectLookupIfEligible(in: appState) }
      )
    )
    .navigationDestination(item: $previewed) { item in
      ModerationServiceSettingsView(labeler: item.labeler)
    }
    .onChange(of: viewModel.searchText) { _, newValue in
      viewModel.updateSearch(newValue, in: appState)
    }
    .task(id: appState.userDID) {
      viewModel.resetForAccountChange()
      previewed = nil
      pendingRemoval = nil
      async let activeLoad: Void = viewModel.load(in: appState)
      async let suggestionsLoad: Void = viewModel.loadSuggestions(in: appState)
      _ = await (activeLoad, suggestionsLoad)
    }
    .refreshable {
      async let activeLoad: Void = viewModel.load(in: appState)
      async let suggestionsLoad: Void = viewModel.loadSuggestions(in: appState)
      _ = await (activeLoad, suggestionsLoad)
    }
    .onAppear {
      guard viewModel.hasLoadedOnce, !viewModel.isLoading else { return }
      Task { await viewModel.load(in: appState) }
    }
    .confirmationDialog(
      "Remove Moderation Service?",
      isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
      titleVisibility: .visible,
      presenting: pendingRemoval
    ) { labeler in
      Button("Remove", role: .destructive) {
        pendingRemoval = nil
        viewModel.remove(labeler, in: appState)
      }
      Button("Cancel", role: .cancel) { pendingRemoval = nil }
    } message: { labeler in
      let serviceName = labeler.creator.displayName ?? labeler.creator.handle.description
      Text(
        """
        You will stop seeing labels from \(serviceName). \
        Your saved settings for its labels are kept if you subscribe again.
        """
      )
    }
  }
}
