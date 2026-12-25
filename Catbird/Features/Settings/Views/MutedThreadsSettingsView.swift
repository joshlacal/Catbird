import Observation
import Petrel
import SwiftUI

// MARK: - Muted Threads Model

@Observable
@MainActor
final class MutedThreadsModel {
  /// Bluesky `app.bsky.feed.getPosts` accepts at most 25 URIs per request.
  static let maxHydrationBatchSize = 25

  struct Record: Equatable, Sendable {
    let rootURI: String
    /// End date for a timed thread mute, or `nil` for an indefinite ("Until I Unmute") mute.
    let expiresAt: Date?
    /// Timestamp used to sort entries newest-first.
    let sortDate: Date
  }

  struct HydratedPost: Equatable, Sendable {
    let rootURI: String
    let authorDisplayName: String?
    let authorHandle: String
    let authorAvatar: URL?
    let text: String
  }

  struct Entry: Identifiable, Equatable, Sendable {
    let rootURI: String
    let expiresAt: Date?
    let authorDisplayName: String?
    let authorHandle: String?
    let authorAvatar: URL?
    let previewText: String?

    var id: String { rootURI }
    var isHydrated: Bool { authorHandle != nil }
  }

  struct Transport {
    let isCurrent: @MainActor () -> Bool
    let listRecords: @MainActor () -> [Record]
    let hydrateBatch: @MainActor ([ATProtocolURI]) async throws -> [String: HydratedPost]
    let unmute: @MainActor (ATProtocolURI) async throws -> Bool
  }

  private(set) var entries: [Entry] = []
  private(set) var hasLoaded = false
  private(set) var isLoading = false
  private(set) var removing: Set<String> = []
  private(set) var errorMessage: String?

  @ObservationIgnored private var transport: Transport?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var activeLoadTask: Task<Void, Never>?
  @ObservationIgnored private var retryRemoval: Entry?

  func configure(_ transport: Transport) {
    generation += 1
    activeLoadTask?.cancel()
    activeLoadTask = nil
    self.transport = transport
    entries = []
    hasLoaded = false
    isLoading = false
    removing = []
    errorMessage = nil
    retryRemoval = nil
  }

  func load() async {
    guard let transport, transport.isCurrent(), removing.isEmpty else { return }
    activeLoadTask?.cancel()
    let requestGeneration = generation
    isLoading = true
    errorMessage = nil
    retryRemoval = nil

    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.generation == requestGeneration {
          self.isLoading = false
          self.activeLoadTask = nil
        }
      }

      let mergedRecords = Self.mergeRecords(transport.listRecords())
      if mergedRecords.isEmpty {
        guard self.generation == requestGeneration, transport.isCurrent() else { return }
        self.entries = []
        self.hasLoaded = true
        return
      }

      let validURIs = mergedRecords.compactMap { try? ATProtocolURI(uriString: $0.rootURI) }
      var hydratedByURI: [String: HydratedPost] = [:]

      do {
        var index = 0
        while index < validURIs.count {
          try Task.checkCancellation()
          guard self.generation == requestGeneration, transport.isCurrent() else { return }
          let end = min(index + Self.maxHydrationBatchSize, validURIs.count)
          let batch = Array(validURIs[index..<end])
          let results = try await transport.hydrateBatch(batch)
          try Task.checkCancellation()
          guard self.generation == requestGeneration, transport.isCurrent() else { return }
          for (uri, post) in results {
            hydratedByURI[uri] = post
          }
          index = end
        }

        guard self.generation == requestGeneration, transport.isCurrent() else { return }
        self.entries = mergedRecords.map { record in
          if let post = hydratedByURI[record.rootURI] {
            return Entry(
              rootURI: record.rootURI,
              expiresAt: record.expiresAt,
              authorDisplayName: post.authorDisplayName,
              authorHandle: post.authorHandle,
              authorAvatar: post.authorAvatar,
              previewText: post.text
            )
          }
          return Entry(
            rootURI: record.rootURI,
            expiresAt: record.expiresAt,
            authorDisplayName: nil,
            authorHandle: nil,
            authorAvatar: nil,
            previewText: nil
          )
        }
        self.hasLoaded = true
      } catch is CancellationError {
        return
      } catch {
        guard self.generation == requestGeneration, transport.isCurrent() else { return }
        self.errorMessage = UserFacingError.message(for: error, action: "load muted threads")
          ?? String(
            localized: "Couldn’t load muted threads. Try again.",
            comment: "Error when loading muted threads fails."
          )
      }
    }

    activeLoadTask = task
    await task.value
  }

  func unmute(_ entry: Entry) async {
    guard let transport, transport.isCurrent(), !isLoading,
          removing.isEmpty, entries.contains(where: { $0.rootURI == entry.rootURI }) else { return }
    let requestGeneration = generation
    removing.insert(entry.rootURI)
    errorMessage = nil
    retryRemoval = entry
    defer {
      if generation == requestGeneration {
        removing.remove(entry.rootURI)
      }
    }
    do {
      let uri = try ATProtocolURI(uriString: entry.rootURI)
      guard try await transport.unmute(uri) else {
        throw NSError(
          domain: "MutedThreads",
          code: 1,
          userInfo: [
            NSLocalizedDescriptionKey: String(
              localized: "Couldn’t unmute this thread. Try again.",
              comment: "Error when unmuting a thread from Moderation Settings fails."
            )
          ]
        )
      }
      guard generation == requestGeneration, transport.isCurrent() else { return }
      entries.removeAll { $0.rootURI == entry.rootURI }
      retryRemoval = nil
    } catch is CancellationError {
      return
    } catch {
      guard generation == requestGeneration, transport.isCurrent() else { return }
      errorMessage = UserFacingError.message(for: error, action: "unmute this thread")
        ?? String(
          localized: "Couldn’t unmute this thread. Try again.",
          comment: "Error when unmuting a thread from Moderation Settings fails."
        )
    }
  }

  func retry() async {
    if let entry = retryRemoval {
      await unmute(entry)
    } else {
      await load()
    }
  }

  /// Deduplicates records by `rootURI` (preferring timed records with an expiry) and sorts newest-first.
  private static func mergeRecords(_ records: [Record]) -> [Record] {
    var byURI: [String: Record] = [:]
    for record in records {
      if let existing = byURI[record.rootURI] {
        if existing.expiresAt == nil, record.expiresAt != nil {
          byURI[record.rootURI] = record
        } else if (existing.expiresAt != nil) == (record.expiresAt != nil),
                  record.sortDate > existing.sortDate {
          byURI[record.rootURI] = record
        }
      } else {
        byURI[record.rootURI] = record
      }
    }
    return byURI.values.sorted { lhs, rhs in
      if lhs.sortDate != rhs.sortDate {
        return lhs.sortDate > rhs.sortDate
      }
      return lhs.rootURI < rhs.rootURI
    }
  }
}

// MARK: - Muted Threads Settings View

struct MutedThreadsSettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @State private var model = MutedThreadsModel()
  @State private var searchText = ""

  private var trimmedSearch: String {
    searchText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var filteredEntries: [MutedThreadsModel.Entry] {
    guard !trimmedSearch.isEmpty else { return model.entries }
    let needle = trimmedSearch.lowercased()
    return model.entries.filter { entry in
      (entry.authorDisplayName?.lowercased().contains(needle) ?? false)
        || (entry.authorHandle?.lowercased().contains(needle) ?? false)
        || (entry.previewText?.lowercased().contains(needle) ?? false)
        || entry.rootURI.lowercased().contains(needle)
    }
  }

  /// Tracks external changes to timed or indefinite thread mutes (e.g. another window or timed expiry).
  private var trackedThreadSignature: [String] {
    let timedIDs = appState.timedMuteManager.entries.values
      .filter { $0.kind == .thread }
      .map { "\($0.subject)|\($0.expiresAt.timeIntervalSince1970)" }
    let indefiniteIDs = appState.mutedThreadsStore.entries.keys.map { "\($0)|indefinite" }
    return (timedIDs + indefiniteIDs).sorted()
  }

  var body: some View {
    List {
      Section {
        ForEach(filteredEntries) { entry in
          mutedThreadRow(entry)
        }
        if model.isLoading {
          ProgressView("Loading muted threads…")
        }
      } footer: {
        Text(
          "Threads muted indefinitely on other Bluesky apps can be unmuted from the thread’s menu.",
          comment: "Footer note on Muted Threads explaining how to unmute threads muted on other Bluesky apps."
        )
      }

      if let error = model.errorMessage {
        Section {
          CatbirdNotice(
            tone: .warning,
            message: Text(error),
            actionTitle: Text("Try Again"),
            action: { Task { await model.retry() } }
          )
          .accessibilityIdentifier("moderation.mutedThreads.retry")
          .catbirdNoticeRow()
        }
      }
    }
    .searchable(
      text: $searchText,
      prompt: String(
        localized: "Search muted threads",
        comment: "Search placeholder for muted threads list"
      )
    )
    .overlay {
      if model.hasLoaded && model.entries.isEmpty && !model.isLoading && model.errorMessage == nil {
        ContentUnavailableView(
          "No Muted Threads",
          systemImage: "bell.slash",
          description: Text("Threads you mute won’t send you reply notifications.")
        )
      } else if !trimmedSearch.isEmpty && filteredEntries.isEmpty && !model.isLoading {
        ContentUnavailableView.search(text: trimmedSearch)
      }
    }
    .navigationTitle(SettingsScreenID.mutedThreads.title)
    .modifier(InlineTitleDisplayModeModifier())
    .task(id: appState.userDID) {
      configureTransport()
      await model.load()
    }
    .onChange(of: trackedThreadSignature) { _, _ in
      guard model.hasLoaded, model.removing.isEmpty, !model.isLoading else { return }
      Task { await model.load() }
    }
    .refreshable {
      await model.load()
    }
  }

  private func mutedThreadRow(_ entry: MutedThreadsModel.Entry) -> some View {
    HStack(spacing: Space.md) {
      Button {
        openThread(for: entry)
      } label: {
        HStack(alignment: .top, spacing: Space.md) {
          CatbirdAvatar(
            url: entry.authorAvatar,
            displayName: entry.authorDisplayName,
            handle: entry.authorHandle,
            size: AvatarSize.md
          )
          VStack(alignment: .leading, spacing: Space.hairline) {
            if let handle = entry.authorHandle {
              HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                if let displayName = entry.authorDisplayName, !displayName.isEmpty {
                  Text(displayName)
                    .appFont(AppTextRole.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                  Text(verbatim: "@\(handle)")
                    .appFont(AppTextRole.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                } else {
                  Text(verbatim: "@\(handle)")
                    .appFont(AppTextRole.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                }
              }
              if let previewText = entry.previewText, !previewText.isEmpty {
                Text(previewText)
                  .appFont(AppTextRole.subheadline)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            } else {
              Text("Deleted post", comment: "Fallback title for a muted thread whose root post was deleted.")
                .appFont(AppTextRole.headline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
              Text(verbatim: entry.rootURI)
                .appFont(AppTextRole.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Text(durationDescription(for: entry))
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          Spacer(minLength: 0)
        }
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(sceneContext == nil)
      .accessibilityHint(Text("Opens thread", comment: "Accessibility hint on muted thread row"))

      Button(String(localized: "Unmute", comment: "Button action to unmute a thread.")) {
        Task { await model.unmute(entry) }
      }
      .buttonStyle(.catbird(.tonal, size: .sm, isLoading: model.removing.contains(entry.rootURI)))
      .disabled(model.isLoading || !model.removing.isEmpty)
      .accessibilityLabel(unmuteAccessibilityLabel(for: entry))
    }
  }

  private func durationDescription(for entry: MutedThreadsModel.Entry) -> String {
    if let expiresAt = entry.expiresAt {
      return TimedMuteFormatting.remainingDescription(until: expiresAt)
    }
    return String(
      localized: "Until I unmute",
      comment: "Shown beside an indefinitely muted thread in Muted Threads settings."
    )
  }

  private func unmuteAccessibilityLabel(for entry: MutedThreadsModel.Entry) -> Text {
    if let handle = entry.authorHandle {
      return Text(
        "Unmute thread by @\(handle)",
        comment: "Accessibility label to unmute a thread by author handle."
      )
    }
    return Text(
      "Unmute thread",
      comment: "Accessibility label to unmute a deleted or unavailable thread."
    )
  }

  private func openThread(for entry: MutedThreadsModel.Entry) {
    guard let uri = try? ATProtocolURI(uriString: entry.rootURI) else { return }
    sceneContext?.navigationManager.navigate(to: .post(uri))
  }

  private func configureTransport() {
    let account = appState.userDID
    let state = appState
    let client = appState.atProtoClient
    let graph = appState.graphManager
    let manager = appState.preferencesManager
    let timedMutes = appState.timedMuteManager
    let indefiniteStore = appState.mutedThreadsStore

    model.configure(.init(
      isCurrent: {
        state.userDID == account && state.atProtoClient === client && state.graphManager === graph
      },
      listRecords: {
        let timedRecords = timedMutes.entries.values
          .filter { $0.kind == .thread }
          .map {
            MutedThreadsModel.Record(
              rootURI: $0.subject,
              expiresAt: $0.expiresAt,
              sortDate: $0.updatedAt
            )
          }
        let indefiniteRecords = indefiniteStore.allEntries.map {
          MutedThreadsModel.Record(
            rootURI: $0.rootURI,
            expiresAt: nil,
            sortDate: $0.mutedAt
          )
        }
        return timedRecords + indefiniteRecords
      },
      hydrateBatch: { uris in
        let finishAccountIO = try manager.beginSettingsAccountIO()
        defer { finishAccountIO?() }
        guard let client else { throw PreferencesManagerError.clientNotInitialized }
        let (code, output) = try await client.app.bsky.feed.getPosts(input: .init(uris: uris))
        guard (200..<300).contains(code), let output else {
          throw PreferencesManagerError.invalidData
        }
        var postsByURI: [String: MutedThreadsModel.HydratedPost] = [:]
        for post in output.posts {
          let uriString = post.uri.uriString()
          let text = post.record.decoded(AppBskyFeedPost.self)?.text
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
          postsByURI[uriString] = MutedThreadsModel.HydratedPost(
            rootURI: uriString,
            authorDisplayName: post.author.displayName,
            authorHandle: post.author.handle.description,
            authorAvatar: post.author.finalAvatarURL(),
            text: text
          )
        }
        return postsByURI
      },
      unmute: { uri in
        guard state.userDID == account, state.atProtoClient === client, state.graphManager === graph else {
          throw PreferencesManagerError.accountChanged
        }
        let finishAccountIO = try manager.beginSettingsAccountIO()
        defer { finishAccountIO?() }
        return try await state.unmuteThread(threadRootUri: uri)
      }
    ))
  }
}

private struct InlineTitleDisplayModeModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
