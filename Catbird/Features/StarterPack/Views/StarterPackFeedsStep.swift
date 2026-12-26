//
//  StarterPackFeedsStep.swift
//  Catbird
//
//  Created for Bluesky social app parity (WS-H / G57).
//

import OSLog
import Petrel
import SwiftUI

struct StarterPackFeedsStep: View {
  @Binding var draft: StarterPackDraft
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  @State private var searchText = ""
  @State private var search = PickerSearch<AppBskyFeedDefs.GeneratorView>()
  @State private var popularFeeds: [AppBskyFeedDefs.GeneratorView] = []
  @State private var isLoadingPopular = true
  @State private var popularFailure: (any Error)?

  private let logger = Logger(subsystem: "blue.catbird", category: "StarterPackFeedsStep")

  var body: some View {
    VStack(spacing: 0) {
      StarterPackPickerHeader(
        searchText: $searchText,
        prompt: String(localized: "Search feeds to add"),
        tally: Text(
          "Selected Feeds (\(draft.feeds.count)/\(StarterPackDraft.maxFeedsCount))",
          comment: """
            Header showing how many custom feeds are selected out of the maximum allowed. First placeholder is \
            selected count, second is maximum count.
            """
        ),
        hint: hint
      )

      List {
        if search.isIdle {
          selectedFeeds
          popular
        } else {
          PickerSearchResults(search: search, id: \.uri) { candidateRow($0) }
        }
      }
      .platformInsetGroupedListStyle()
    }
    .onChange(of: searchText) {
      search.update(searchText) { try await findFeeds(matching: $0, limit: 20) }
    }
    .task {
      await loadPopularFeeds()
    }
  }

  private var hint: Text {
    if draft.feeds.count >= StarterPackDraft.maxFeedsCount {
      Text("Maximum reached")
    } else {
      Text(
        "Optional (up to \(StarterPackDraft.maxFeedsCount))",
        comment: "Helper label showing the maximum number of optional feeds that can be added to a starter pack."
      )
    }
  }

  // MARK: - Selected Feeds

  @ViewBuilder
  private var selectedFeeds: some View {
    if !draft.feeds.isEmpty {
      Section("Selected Feeds") {
        ForEach(draft.feeds, id: \.uri) { feed in
          row(for: feed) {
            PickerRemoveButton(name: feed.displayName) { draft.removeFeed(uri: feed.uri) }
          }
        }
        .onDelete { draft.feeds.remove(atOffsets: $0) }
      }
    }
  }

  // MARK: - Popular Feeds

  @ViewBuilder
  private var popular: some View {
    if let popularFailure {
      ErrorStateView(
        error: popularFailure,
        title: String(localized: "Couldn’t Load Feeds"),
        style: .overlay,
        retryAction: { Task { await loadPopularFeeds() } }
      )
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
    } else {
      Section("Popular Feeds") {
        if isLoadingPopular {
          ProgressView()
            .frame(maxWidth: .infinity)
        } else if popularFeeds.isEmpty {
          Text("No suggested feeds available.")
            .foregroundStyle(theme.text(.secondary))
        } else {
          ForEach(popularFeeds, id: \.uri) { candidateRow($0) }
        }
      }
    }
  }

  private func candidateRow(_ feed: AppBskyFeedDefs.GeneratorView) -> some View {
    let isIncluded = draft.feeds.contains { $0.uri == feed.uri }
    return row(for: feed) {
      PickerToggleButton(name: feed.displayName, isIncluded: isIncluded) {
        if isIncluded {
          draft.removeFeed(uri: feed.uri)
        } else {
          _ = draft.addFeed(feed)
        }
      }
      .disabled(!isIncluded && draft.feeds.count >= StarterPackDraft.maxFeedsCount)
    }
  }

  private func row(
    for feed: AppBskyFeedDefs.GeneratorView, @ViewBuilder control: () -> some View
  ) -> some View {
    HStack(spacing: Space.md) {
      CollectionSummary(
        name: Text(feed.displayName),
        description: feed.description,
        count: feed.likeCount.flatMap { $0 > 0 ? .likes($0) : nil }
      ) {
        FeedArtwork(feed: feed)
      } byline: {
        Text(
          "by @\(feed.creator.handle.description)",
          comment: "Feed creator attribution — %1$@ is the creator's handle (without @)."
        )
      }
      control()
    }
    .padding(.vertical, Space.xs)
  }

  // MARK: - Networking

  private func loadPopularFeeds() async {
    isLoadingPopular = true
    popularFailure = nil
    defer { isLoadingPopular = false }

    do {
      popularFeeds = try await findFeeds(limit: 15)
    } catch {
      guard !Task.isCancelled else { return }
      logger.error("Error loading popular feeds: \(error.localizedDescription)")
      popularFailure = error
    }
  }

  private func findFeeds(matching query: String? = nil, limit: Int) async throws -> [AppBskyFeedDefs.GeneratorView] {
    guard let client = appState.atProtoClient else { throw Petrel.NetworkError.authenticationRequired }
    let (code, response) = try await client.app.bsky.unspecced.getPopularFeedGenerators(
      input: .init(limit: limit, query: query))
    guard code == 200, let response else { throw Petrel.NetworkError.responseError(statusCode: code) }
    return response.feeds
  }
}
