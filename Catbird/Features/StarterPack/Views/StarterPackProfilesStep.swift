//
//  StarterPackProfilesStep.swift
//  Catbird
//
//  Created for Bluesky social app parity (WS-H / G57).
//

import OSLog
import Petrel
import SwiftUI

struct StarterPackProfilesStep: View {
  @Binding var draft: StarterPackDraft
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  @State private var searchText = ""
  @State private var search = PickerSearch<AppBskyActorDefs.ProfileViewBasic>()
  @State private var follows: [AppBskyActorDefs.ProfileViewBasic] = []
  @State private var isLoadingFollows = true
  @State private var hasLoadedFollows = false

  private let logger = Logger(subsystem: "blue.catbird", category: "StarterPackProfilesStep")

  var body: some View {
    VStack(spacing: 0) {
      StarterPackPickerHeader(
        searchText: $searchText,
        prompt: String(localized: "Search people to add"),
        tally: Text(
          "Selected (\(draft.profiles.count)/\(StarterPackDraft.maxProfilesCount))",
          comment: """
            Header showing how many profiles are selected out of the maximum allowed. First placeholder is selected \
            count, second is maximum count.
            """
        ),
        hint: hint
      )

      if !draft.optedOutDIDs.isEmpty {
        CatbirdNotice(
          tone: .info,
          message: Text(
            "People who opted out are hidden from the public pack. Saving your edits removes them from its list.")
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.bottom, Space.sm)
      }

      List {
        if search.isIdle {
          selectedPeople
          suggestedPeople
        } else {
          PickerSearchResults(search: search, id: \.did) { candidateRow($0) }
        }
      }
      .platformInsetGroupedListStyle()
    }
    .onChange(of: searchText) {
      search.updatePeople(searchText, in: appState)
    }
    .task(id: appState.userDID) {
      await loadFollowsIfNeeded()
    }
  }

  private var hint: Text? {
    if draft.profiles.count < StarterPackDraft.minProfilesCount {
      Text(
        "Add at least \(StarterPackDraft.minProfilesCount)",
        comment: "Helper label showing the minimum number of profiles required in a starter pack."
      )
    } else if draft.profiles.count >= StarterPackDraft.maxProfilesCount {
      Text("Maximum reached")
    } else {
      nil
    }
  }

  // MARK: - Selected People

  @ViewBuilder
  private var selectedPeople: some View {
    if !draft.profiles.isEmpty {
      Section {
        ForEach(draft.profiles, id: \.did) { profile in
          PersonPickerRow(person: profile) {
            PickerRemoveButton(name: profile.pickerName) { draft.removeProfile(did: profile.did) }
          }
        }
        .onDelete { draft.profiles.remove(atOffsets: $0) }
      } header: {
        Text("Selected People")
      } footer: {
        Text(
          "Swipe or tap ✕ to remove an account.",
          comment:
            "Hint below the selected people in a starter pack: swipe a row or tap its ✕ button to remove that person."
        )
      }
    } else if follows.isEmpty, !isLoadingFollows {
      CatbirdEmptyState("No People Added Yet", message: "Search above to add people to this starter pack.")
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
  }

  // MARK: - Suggested People

  @ViewBuilder
  private var suggestedPeople: some View {
    if isLoadingFollows || !follows.isEmpty {
      Section("People You Follow") {
        if follows.isEmpty {
          ProgressView()
            .frame(maxWidth: .infinity)
        } else {
          ForEach(follows, id: \.did) { candidateRow($0) }
        }
      }
    }
  }

  private func candidateRow(_ profile: AppBskyActorDefs.ProfileViewBasic) -> some View {
    PersonPickerRow(person: profile) {
      if profile.did.didString() == appState.userDID {
        Text("You", comment: "Badge indicating the search result row belongs to the current signed-in user.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
      } else if draft.optedOutDIDs.contains(profile.did) {
        CatbirdBadge("Opted Out", systemImage: "person.crop.circle.badge.minus", tone: .warning)
      } else {
        let isIncluded = draft.profiles.contains { $0.did == profile.did }
        PickerToggleButton(name: profile.pickerName, isIncluded: isIncluded) {
          if isIncluded {
            draft.removeProfile(did: profile.did)
          } else {
            _ = draft.addProfile(profile)
          }
        }
        .disabled(!isIncluded && draft.profiles.count >= StarterPackDraft.maxProfilesCount)
      }
    }
  }

  private func loadFollowsIfNeeded() async {
    guard !hasLoadedFollows else { return }
    isLoadingFollows = true
    defer { isLoadingFollows = false }

    guard !appState.userDID.isEmpty,
      let client = appState.atProtoClient,
      let actor = try? ATIdentifier(string: appState.userDID)
    else { return }

    do {
      let (code, output) = try await client.app.bsky.graph.getFollows(input: .init(actor: actor, limit: 50))
      guard (200..<300).contains(code), let output else { return }
      follows = output.follows
        .filter { $0.did.didString() != appState.userDID }
        .map(StarterPackWizardView.basicProfile(from:))
      hasLoadedFollows = true
    } catch {
      logger.debug("Couldn't preload the following list for the starter pack picker: \(error.localizedDescription)")
    }
  }
}
