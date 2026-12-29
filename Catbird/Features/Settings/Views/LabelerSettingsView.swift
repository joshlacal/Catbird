import Petrel
import SwiftUI

/// Wrapper giving `LabelerViewDetailed` stable `Hashable` identity for `navigationDestination(item:)`.
private struct PreviewedLabeler: Hashable {
  let labeler: AppBskyLabelerDefs.LabelerViewDetailed

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.labeler.uri == rhs.labeler.uri }
  func hash(into hasher: inout Hasher) { hasher.combine(labeler.uri) }
}

/// Unified Moderation Services hub: Active Services (Bluesky Moderation, Catbird Anti-Spam,
/// subscribed third-party labelers), Suggested Services, live typeahead, and exact handle/DID lookup.
struct LabelerSettingsView: View {
  @Environment(AppState.self) private var appState
  let initialFocus: SettingsControlID?

  @State private var viewModel = ModerationServicesHubViewModel()
  @State private var pendingRemoval: AppBskyLabelerDefs.LabelerViewDetailed?
  @State private var previewed: PreviewedLabeler?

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

  private var activeServicesSection: some View {
    let activeCount = viewModel.activeServiceCount(in: appState)
    return Section {
      if viewModel.isLoading && viewModel.labelers.isEmpty {
        ProgressView("Loading moderation services…")
      }
      if let blueskyLabeler = viewModel.blueskyLabeler {
        NavigationLink {
          ModerationServiceSettingsView(labeler: blueskyLabeler)
        } label: {
          ActiveLabelerRow(labeler: blueskyLabeler, isDefault: true)
        }
      }
      catbirdAntiSpamRow
      ForEach(viewModel.thirdPartyLabelers, id: \.uri) { labeler in
        NavigationLink {
          ModerationServiceSettingsView(labeler: labeler)
        } label: {
          ActiveLabelerRow(labeler: labeler, isDefault: false)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button("Remove", role: .destructive) { pendingRemoval = labeler }
            .disabled(!viewModel.hasConfirmedPreferences || viewModel.isSaving)
        }
      }
    } header: {
      HStack {
        Text("Active Services")
        Spacer()
        Text("\(activeCount) of \(ModerationServicesHub.maxActiveServices)")
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .accessibilityLabel(
            String(
              localized: "\(activeCount) of \(ModerationServicesHub.maxActiveServices) services active",
              comment: "VoiceOver count of active moderation services out of the 20-service limit."
            )
          )
      }
    }
    .settingsControl(.init(rawValue: "moderation.labelers"))
  }

  @ViewBuilder
  private var catbirdAntiSpamRow: some View {
    let row = CatbirdAntiSpamRow(
      labeler: viewModel.catbirdLabeler,
      isEnabled: viewModel.catbirdAntiSpamEnabled(in: appState),
      isDisabled: !viewModel.canToggleCatbirdAntiSpam(in: appState),
      onToggle: { viewModel.toggleCatbirdAntiSpam($0, in: appState) }
    )
    if let catbirdLabeler = viewModel.catbirdLabeler {
      NavigationLink {
        ModerationServiceSettingsView(labeler: catbirdLabeler)
      } label: {
        row
      }
    } else {
      row
    }
  }

  @ViewBuilder
  private var unavailableServicesSection: some View {
    if !viewModel.unavailable.isEmpty {
      Section("Unavailable Services") {
        Text("These services couldn’t be reached. They stay in your subscriptions until you remove them.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
        ForEach(viewModel.unavailable, id: \.self) { did in
          HStack {
            Text(Self.unavailableTitle(for: did))
            Spacer()
            Button("Remove", role: .destructive) { viewModel.removeUnavailable(did, in: appState) }
              .disabled(!viewModel.hasConfirmedPreferences || viewModel.isSaving)
          }
        }
      }
    }
  }

  private var suggestedServicesSection: some View {
    let visible = viewModel.visibleSuggestions
    return Section {
      if viewModel.isLoadingSuggestions && visible.isEmpty {
        ProgressView("Loading suggested services…")
      } else if let suggestionsError = viewModel.suggestionsError, visible.isEmpty {
        CatbirdNotice(
          tone: .warning,
          message: Text(suggestionsError),
          actionTitle: Text("Try Again"),
          action: { Task { await viewModel.loadSuggestions(in: appState) } }
        )
        .catbirdNoticeRow()
      } else if visible.isEmpty {
        Text("You’re subscribed to all suggested services. Search above to find more.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(visible, id: \.uri) { labeler in
          discoverRow(for: labeler)
        }
      }
    } header: {
      Text("Suggested Services")
    } footer: {
      Text("Settings for a service’s labels override global settings. Bluesky Moderation is always active.")
    }
  }

  @ViewBuilder
  private var searchResultsSection: some View {
    Section {
      searchResultsRows
      if let direct = viewModel.directLookupResult,
        !viewModel.searchMatchesContain(direct.creator.did.didString())
      {
        discoverRow(for: direct)
      }
      if viewModel.shouldShowDirectLookupRow {
        DirectLabelerLookupRow(
          query: viewModel.search.query,
          isLookingUp: viewModel.isLookingUpDirect,
          onLookup: { viewModel.triggerDirectLookupIfEligible(in: appState) }
        )
      }
      if let directError = viewModel.directLookupError {
        CatbirdNotice(tone: .danger, message: Text(directError)).catbirdNoticeRow()
      }
    } header: {
      Text("Search Results")
    } footer: {
      if viewModel.isAtServiceLimit(in: appState) {
        Text("You’ve reached the 20-service limit. Remove an active service before subscribing to another.")
      }
    }
  }

  @ViewBuilder
  private var searchResultsRows: some View {
    switch viewModel.search.phase {
    case .idle:
      EmptyView()
    case .searching:
      ProgressView("Searching moderation services…")
    case .found(let items) where items.isEmpty:
      if viewModel.directLookupResult == nil
        && viewModel.directLookupCandidate == nil
        && viewModel.directLookupError == nil
      {
        ContentUnavailableView.search(text: viewModel.search.query)
      }
    case .found(let items):
      ForEach(items, id: \.uri) { labeler in
        discoverRow(for: labeler)
      }
    case .failed(let error):
      CatbirdNotice(
        tone: .warning,
        message: Text(
          UserFacingError.message(for: error, action: "search moderation services")
            ?? String(localized: "Couldn’t search moderation services.", comment: "Fallback search error.")
        ),
        actionTitle: Text("Try Again"),
        action: { viewModel.search.retry() }
      )
      .catbirdNoticeRow()
    }
  }

  private func discoverRow(for labeler: AppBskyLabelerDefs.LabelerViewDetailed) -> some View {
    let didString = labeler.creator.did.didString()
    let isSubscribed = ModerationServicesHubViewModel.isDefault(labeler)
      || viewModel.subscribedDIDs.contains(didString)
      || (ModerationServicesHubViewModel.isCatbirdAntiSpam(labeler)
        && viewModel.catbirdAntiSpamEnabled(in: appState))
    return DiscoverLabelerRow(
      labeler: labeler,
      isSubscribed: isSubscribed,
      isSubscribing: viewModel.subscribingDIDs.contains(didString),
      isAtLimit: viewModel.isAtServiceLimit(in: appState),
      isInteractive: viewModel.hasConfirmedPreferences && !viewModel.isSaving,
      onPreview: { previewed = PreviewedLabeler(labeler: labeler) },
      onSubscribe: { viewModel.subscribe(to: labeler, in: appState) }
    )
  }

  private static func unavailableTitle(for did: DID) -> String {
    let suffix = String(did.didString().suffix(8))
    return String(
      localized: "Unavailable service …\(suffix)",
      comment: "Row title for a subscribed moderation service that could not be reached."
    )
  }
}
