import Petrel
import SwiftUI

extension LabelerSettingsView {
  var activeServicesSection: some View {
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
  var catbirdAntiSpamRow: some View {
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
  var unavailableServicesSection: some View {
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

  var suggestedServicesSection: some View {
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
  var searchResultsSection: some View {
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
  var searchResultsRows: some View {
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

  func discoverRow(for labeler: AppBskyLabelerDefs.LabelerViewDetailed) -> some View {
    let didString = labeler.creator.did.didString()
    let isCatbirdActive =
      ModerationServicesHubViewModel.isCatbirdAntiSpam(labeler)
      && viewModel.catbirdAntiSpamEnabled(in: appState)
    let isSubscribed =
      ModerationServicesHubViewModel.isDefault(labeler)
      || viewModel.subscribedDIDs.contains(didString)
      || isCatbirdActive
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
