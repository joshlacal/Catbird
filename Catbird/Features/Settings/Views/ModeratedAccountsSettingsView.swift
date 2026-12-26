import SwiftUI
import Petrel

@Observable
@MainActor
final class ModeratedAccountsModel {
  struct Entry: Identifiable, Equatable {
    let did: String
    let handle: String
    let displayName: String?
    let avatar: URL?
    var id: String { did }
  }

  struct Page {
    let entries: [Entry]
    let cursor: String?
  }

  struct Transport {
    let isCurrent: @MainActor () -> Bool
    let fetch: @MainActor (String?) async throws -> Page
    let remove: @MainActor (String) async throws -> Bool
  }

  private(set) var entries: [Entry] = []
  private(set) var cursor: String?
  private(set) var hasLoaded = false
  private(set) var isLoading = false
  private(set) var removing: Set<String> = []
  private(set) var errorMessage: String?
  private var transport: Transport?
  private var generation = 0
  private var consumedCursors: Set<String> = []
  private var retryRemoval: Entry?
  private var retryRefresh = false

  func configure(_ transport: Transport) {
    generation += 1
    self.transport = transport
    entries = []
    cursor = nil
    hasLoaded = false
    isLoading = false
    removing = []
    errorMessage = nil
    consumedCursors = []
    retryRemoval = nil
    retryRefresh = false
  }

  func loadNextPage(refresh: Bool = false) async {
    guard let transport, transport.isCurrent(), !isLoading, removing.isEmpty,
          refresh || !hasLoaded || cursor != nil else { return }
    let requestGeneration = generation
    let requestCursor = refresh ? nil : cursor
    isLoading = true
    errorMessage = nil
    retryRemoval = nil
    retryRefresh = refresh
    defer { if generation == requestGeneration { isLoading = false } }
    do {
      let page = try await transport.fetch(requestCursor)
      guard generation == requestGeneration, transport.isCurrent() else { return }
      try Task.checkCancellation()
      let previousCursors = refresh ? Set<String>() : consumedCursors
      if let next = page.cursor, next == requestCursor || previousCursors.contains(next) {
        throw NSError(domain: "ModeratedAccounts", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: String(localized: "The account list returned a repeated page. Try refreshing.", comment: "Error when paginated blocked/muted account list repeats a cursor.")])
      }
      var merged = refresh ? [] : entries
      for entry in page.entries {
        if let index = merged.firstIndex(where: { $0.did == entry.did }) { merged[index] = entry }
        else { merged.append(entry) }
      }
      entries = merged
      consumedCursors = previousCursors
      if let requestCursor { consumedCursors.insert(requestCursor) }
      cursor = page.cursor
      hasLoaded = true
    } catch {
      guard generation == requestGeneration, transport.isCurrent() else { return }
      errorMessage = UserFacingError.message(for: error, action: "load these accounts") ?? String(localized: "Couldn’t load these accounts. Try again.", comment: "Error when loading blocked or muted accounts fails.")
    }
  }

  func remove(_ entry: Entry) async {
    guard let transport, transport.isCurrent(), !isLoading,
          removing.isEmpty, entries.contains(where: { $0.did == entry.did }) else { return }
    let requestGeneration = generation
    removing.insert(entry.did)
    errorMessage = nil
    retryRemoval = entry
    defer { if generation == requestGeneration { removing.remove(entry.did) } }
    do {
      guard try await transport.remove(entry.did) else {
        throw NSError(domain: "ModeratedAccounts", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: String(localized: "The account couldn’t be removed. Try again.", comment: "Error when unblocking or unmuting an account fails.")])
      }
      guard generation == requestGeneration, transport.isCurrent() else { return }
      entries.removeAll { $0.did == entry.did }
      retryRemoval = nil
    } catch {
      guard generation == requestGeneration, transport.isCurrent() else { return }
      errorMessage = UserFacingError.message(for: error, action: "update this account") ?? String(localized: "Couldn’t update this account. Try again.", comment: "Error when updating moderation state for an account fails.")
    }
  }
  func retry() async {
    if let entry = retryRemoval { await remove(entry) }
    else { await loadNextPage(refresh: retryRefresh || !hasLoaded) }
  }
}

struct ModeratedAccountsSettingsView: View {
  enum Kind {
    case muted, blocked
    var title: String {
      self == .blocked
        ? String(localized: "Blocked Accounts", comment: "Settings screen title for blocked accounts.")
        : String(localized: "Muted Accounts", comment: "Settings screen title for muted accounts.")
    }
    var action: LocalizedStringResource {
      self == .blocked
        ? LocalizedStringResource("Unblock", comment: "Button action to unblock an account.")
        : LocalizedStringResource("Unmute", comment: "Button action to unmute an account.")
    }
    var confirmationTitle: LocalizedStringKey {
      self == .blocked ? "Unblock Account?" : "Unmute Account?"
    }
    var control: String { self == .blocked ? "moderation.blockedAccounts" : "moderation.mutedAccounts" }
  }

  let kind: Kind
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @State private var model = ModeratedAccountsModel()
  @State private var searchText = ""
  @State private var selectedEntry: ModeratedAccountsModel.Entry?
  @State private var showConfirmation = false

  private var trimmedSearch: String {
    searchText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var filteredEntries: [ModeratedAccountsModel.Entry] {
    guard !trimmedSearch.isEmpty else { return model.entries }
    let needle = trimmedSearch.lowercased()
    return model.entries.filter { entry in
      entry.handle.lowercased().contains(needle)
        || (entry.displayName?.lowercased().contains(needle) ?? false)
    }
  }

  var body: some View {
    List {
      Section {
        ForEach(filteredEntries) { entry in
          HStack(spacing: Space.md) {
            Button {
              sceneContext?.navigationManager.navigate(to: .profile(entry.did))
            } label: {
              HStack(spacing: Space.md) {
                CatbirdAvatar(
                  url: entry.avatar, displayName: entry.displayName, handle: entry.handle, size: AvatarSize.md,
                  did: entry.did)
                VStack(alignment: .leading) {
                  if let displayName = entry.displayName, !displayName.isEmpty {
                    Text(displayName)
                      .foregroundStyle(.primary)
                    Text(verbatim: "@\(entry.handle)").appFont(AppTextRole.subheadline).foregroundStyle(.secondary)
                  } else {
                    Text(verbatim: "@\(entry.handle)")
                      .foregroundStyle(.primary)
                  }
                  if kind == .muted,
                     let remaining = appState.timedMuteManager.remainingDescription(for: .account, subject: entry.did) {
                    Text(remaining).appFont(AppTextRole.footnote).foregroundStyle(.secondary)
                  }
                }
                Spacer(minLength: 0)
              }
              .frame(minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(sceneContext == nil)
            .accessibilityHint(Text("Opens profile", comment: "Accessibility hint on blocked or muted account row"))

            Button(kind.action) { act(on: entry) }
              .buttonStyle(.catbird(.tonal, size: .sm, isLoading: model.removing.contains(entry.did)))
              .disabled(model.isLoading || !model.removing.isEmpty)
              .accessibilityLabel(kind == .blocked ? Text("Unblock @\(entry.handle)", comment: "Accessibility label to unblock an account by handle.") : Text("Unmute @\(entry.handle)", comment: "Accessibility label to unmute an account by handle."))
          }
        }
        if model.isLoading { ProgressView("Loading accounts…") }
        if model.cursor != nil && !model.isLoading {
          Button("Load More") { Task { await model.loadNextPage() } }
            .disabled(!model.removing.isEmpty)
            .accessibilityIdentifier("\(kind.control).loadMore")
        }
      }
      if let error = model.errorMessage {
        Section {
          CatbirdNotice(
            tone: .warning, message: Text(error), actionTitle: Text("Try Again"),
            action: { Task { await model.retry() } })
            .accessibilityIdentifier("\(kind.control).retry")
          .catbirdNoticeRow()
        }
      }
    }
    .searchable(
      text: $searchText,
      prompt: kind == .blocked
        ? String(localized: "Search blocked accounts", comment: "Search placeholder for blocked accounts list")
        : String(localized: "Search muted accounts", comment: "Search placeholder for muted accounts list")
    )
    .overlay {
      if model.hasLoaded && model.entries.isEmpty && !model.isLoading && model.errorMessage == nil {
        emptyState
      } else if !trimmedSearch.isEmpty && filteredEntries.isEmpty && !model.isLoading && model.cursor == nil {
        ContentUnavailableView.search(text: trimmedSearch)
      }
    }
    .navigationTitle(kind.title)
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .task(id: appState.userDID) {
      configureTransport()
      await model.loadNextPage()
    }
    .refreshable { await model.loadNextPage(refresh: true) }
    .confirmationDialog(kind.confirmationTitle, isPresented: $showConfirmation, titleVisibility: .visible) {
      Button(kind.action, role: .destructive) {
        if let entry = selectedEntry { Task { await model.remove(entry) } }
        selectedEntry = nil
      }
      Button("Cancel", role: .cancel) { selectedEntry = nil }
    } message: {
      if let entry = selectedEntry {
        Text(BlockConfirmation.unblockMessage(handle: entry.handle))
      }
    }
  }

  /// Unmuting is trivially reversible and happens right away; unblocking asks first.
  private func act(on entry: ModeratedAccountsModel.Entry) {
    if kind == .blocked {
      selectedEntry = entry
      showConfirmation = true
    } else {
      Task { await model.remove(entry) }
    }
  }

  @ViewBuilder
  private var emptyState: some View {
    if kind == .blocked {
      ContentUnavailableView(
        "No Blocked Accounts", systemImage: "person.crop.circle.badge.xmark",
        description: Text("Accounts you block can’t see your posts or interact with you."))
    } else {
      ContentUnavailableView(
        "No Muted Accounts", systemImage: "speaker.slash",
        description: Text("Accounts you mute are hidden from your feeds and notifications."))
    }
  }

  private func configureTransport() {
    let account = appState.userDID
    let state = appState
    let client = appState.atProtoClient
    let graph = appState.graphManager
    let manager = appState.preferencesManager
    model.configure(.init(isCurrent: {
      state.userDID == account && state.atProtoClient === client && state.graphManager === graph
    }, fetch: { cursor in
      let finishAccountIO = try manager.beginSettingsAccountIO()
      defer { finishAccountIO?() }
      guard let client else { throw PreferencesManagerError.clientNotInitialized }
      if kind == .blocked {
        let (code, data) = try await client.app.bsky.graph.getBlocks(input: .init(limit: 50, cursor: cursor))
        guard (200..<300).contains(code), let data else { throw PreferencesManagerError.invalidData }
        return .init(entries: data.blocks.map {
          .init(did: $0.did.didString(), handle: $0.handle.description, displayName: $0.displayName, avatar: $0.finalAvatarURL())
        }, cursor: data.cursor)
      }
      let (code, data) = try await client.app.bsky.graph.getMutes(input: .init(limit: 50, cursor: cursor))
      guard (200..<300).contains(code), let data else { throw PreferencesManagerError.invalidData }
      return .init(entries: data.mutes.map {
        .init(did: $0.did.didString(), handle: $0.handle.description, displayName: $0.displayName, avatar: $0.finalAvatarURL())
      }, cursor: data.cursor)
    }, remove: { did in
      guard state.userDID == account, state.atProtoClient === client, state.graphManager === graph else {
        throw PreferencesManagerError.accountChanged
      }
      let finishAccountIO = try manager.beginSettingsAccountIO()
      defer { finishAccountIO?() }
      // GraphManager resolves the block URI; a subject DID is never a record key.
      return kind == .blocked ? try await graph.unblock(did: did) : try await graph.unmute(did: did)
    }))
  }
}
