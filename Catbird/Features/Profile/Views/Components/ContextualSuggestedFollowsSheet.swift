//
//  ContextualSuggestedFollowsSheet.swift
//  Catbird
//
//  Created for Bluesky social app parity (WS-H / G59).
//

import OSLog
import Petrel
import SwiftUI

struct ContextualSuggestedFollowsSheet: View {
  let actorDID: String
  let actorHandle: String
  @Binding var path: CatbirdNavigationPath

  @Environment(\.dismiss) private var dismiss
  @Environment(AppState.self) private var appState

  @State private var suggestions: [AppBskyActorDefs.ProfileView]
  @State private var isLoading: Bool
  @State private var failure: (any Error)?

  private static let logger = Logger(subsystem: "blue.catbird", category: "ContextualSuggestedFollowsSheet")

  /// - Parameter initialSuggestions: Suggestions the caller already fetched. When provided,
  ///   the sheet shows them immediately instead of loading its own.
  init(
    actorDID: String,
    actorHandle: String,
    path: Binding<CatbirdNavigationPath>,
    initialSuggestions: [AppBskyActorDefs.ProfileView]? = nil
  ) {
    self.actorDID = actorDID
    self.actorHandle = actorHandle
    self._path = path
    self._suggestions = State(initialValue: initialSuggestions ?? [])
    self._isLoading = State(initialValue: initialSuggestions == nil)
  }

  var body: some View {
    NavigationStack {
      content
        .navigationTitle("Suggested Follows")
        .toolbarTitleDisplayMode(.inline)
        .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { dismiss() })
        .task {
          guard isLoading else { return }
          await loadSuggestions()
        }
    }
    .catbirdSheetChrome(detents: [.medium, .large], usesGroupedBackground: true)
  }

  @ViewBuilder
  private var content: some View {
    if isLoading {
      ProgressView {
        Text("Finding suggested follows…")
          .appFont(AppTextRole.subheadline)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let failure {
      ErrorStateView(
        error: failure,
        title: String(
          localized: "Couldn’t Load Suggestions", comment: "Error state title when suggested follows fail to load."),
        style: .overlay,
        retryAction: { Task { await loadSuggestions() } }
      )
    } else if suggestions.isEmpty {
      CatbirdEmptyState(
        "No Suggestions Right Now",
        message: LocalizedStringResource(
          "There are no other suggested follows for @\(actorHandle) right now.",
          comment: "Empty state when no similar accounts are available — %1$@ is the user's handle (without @)."
        )
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      List {
        Section {
          ForEach(suggestions, id: \.did) { row(for: $0) }
        } header: {
          Text(
            "People similar to @\(actorHandle)",
            comment: "Section header for suggested follows — %1$@ is the user's handle (without @)."
          )
        }
      }
      .platformInsetGroupedListStyle()
    }
  }

  private func row(for person: AppBskyActorDefs.ProfileView) -> some View {
    PersonPickerRow(
      person: person,
      about: person.description,
      onOpen: {
        dismiss()
        path.append(NavigationDestination.profile(person.did.didString()))
      },
      hasTitledControl: true,
      control: { EnhancedFollowButton(profile: person) }
    )
  }

  // MARK: - Networking

  private func loadSuggestions() async {
    isLoading = true
    failure = nil
    defer { isLoading = false }

    do {
      guard let client = appState.atProtoClient else { throw Petrel.NetworkError.authenticationRequired }
      suggestions = try await Self.fetchSuggestions(
        client: client,
        actorDID: actorDID,
        currentUserDID: appState.userDID
      )
    } catch {
      guard !Task.isCancelled else { return }
      Self.logger.error("Failed to load suggested follows for \(actorDID): \(error.localizedDescription)")
      failure = error
    }
  }

  /// Fetches people similar to `actorDID`, excluding the current user and anyone already
  /// followed, muted or blocked.
  static func fetchSuggestions(
    client: ATProtoClient,
    actorDID: String,
    currentUserDID: String?
  ) async throws -> [AppBskyActorDefs.ProfileView] {
    let identifier = try ATIdentifier(string: actorDID)
    let params = AppBskyGraphGetSuggestedFollowsByActor.Parameters(actor: identifier)
    let (code, output) = try await BlueskyTopicsHeader.perform(client: client) {
      try await client.app.bsky.graph.getSuggestedFollowsByActor(input: params)
    }

    guard code == 200, let output else {
      logger.warning("getSuggestedFollowsByActor returned HTTP \(code)")
      throw Petrel.NetworkError.responseError(statusCode: code)
    }

    return output.suggestions.filter { profile in
      guard profile.did.didString() != currentUserDID else { return false }
      guard let viewer = profile.viewer else { return true }
      let isFollowed = viewer.following != nil
      let isMuted = viewer.muted == true || viewer.mutedByList != nil
      let isBlocked = viewer.blocking != nil || viewer.blockingByList != nil || viewer.blockedBy == true
      return !isFollowed && !isMuted && !isBlocked
    }
  }
}
