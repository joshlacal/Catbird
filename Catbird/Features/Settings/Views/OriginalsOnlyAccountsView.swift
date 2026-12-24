import OSLog
import Petrel
import SwiftUI

/// Lists accounts whose reposts are hidden from your feeds ("Hidden Reposts") and lets
/// you show them again. The list is saved on this device.
struct OriginalsOnlyAccountsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var profilesByDID: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
  @State private var isLoading = false
  @State private var confirmingClearAll = false
  @State private var isShowingAddAccountSheet = false
  private let logger = Logger(subsystem: "blue.catbird", category: "OriginalsOnlyAccounts")

  private var sortedDIDs: [String] {
    appState.feedFilterSettings.mutedRepostAuthorDIDs.sorted()
  }

  var body: some View {
    Form {
      Section {
        VStack(alignment: .leading, spacing: Space.sm) {
          Label("Hidden Reposts", systemImage: "arrow.2.squarepath")
            .appFont(AppTextRole.headline.weight(.semibold))
          Text("Accounts listed here still show their own posts in your feeds, but their reposts are hidden.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, Space.xs)

        Button {
          isShowingAddAccountSheet = true
        } label: {
          Label("Add Account", systemImage: "plus.circle.fill")
            .appFont(AppTextRole.body)
        }
        .accessibilityIdentifier("settings.originalsOnly.addAccount")
      }

      Section {
        if sortedDIDs.isEmpty {
          ContentUnavailableView(
            "No Hidden Reposts",
            systemImage: "arrow.2.squarepath",
            description: Text("Add an account above or hide reposts from any profile menu to keep their reposts out of your feeds.")
          )
          .padding(.vertical, Space.lg)
        } else {
          if isLoading && profilesByDID.isEmpty {
            HStack {
              Spacer()
              ProgressView("Loading accounts…")
                .controlSize(.small)
              Spacer()
            }
            .padding(.vertical, Space.sm)
          }

          ForEach(sortedDIDs, id: \.self) { did in
            accountRow(for: did)
          }
          .onDelete(perform: removeOffsets)
        }
      } header: {
        Text("Accounts (\(sortedDIDs.count))", comment: "Section header showing count of accounts with reposts hidden.")
      }

      if !sortedDIDs.isEmpty {
        Section {
          Button(role: .destructive) {
            confirmingClearAll = true
          } label: {
            Label("Restore All Reposts", systemImage: "arrow.uturn.backward")
              .foregroundStyle(theme.semantic(.danger))
          }
          .accessibilityIdentifier("settings.originalsOnly.clearAll")
        } footer: {
          Text("Showing reposts again takes effect right away. Saved on this device.")
        }
      }
    }
    .navigationTitle("Hidden Reposts")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button {
          isShowingAddAccountSheet = true
        } label: {
          Label("Add Account", systemImage: "plus")
        }
      }
    }
    .sheet(isPresented: $isShowingAddAccountSheet) {
      AddOriginalsOnlyAccountSheet { addedDID in
        Task { await hydrateProfiles(for: [addedDID]) }
      }
      .environment(appState)
    }
    .task(id: sortedDIDs) {
      await hydrateProfiles(for: sortedDIDs)
    }
    .confirmationDialog(
      "Restore Reposts for All Accounts?",
      isPresented: $confirmingClearAll,
      titleVisibility: .visible
    ) {
      Button("Restore All Reposts", role: .destructive) {
        appState.feedFilterSettings.clearMutedRepostAuthors()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("All \(sortedDIDs.count) accounts will show reposts in your feeds again.", comment: "Confirmation dialog message showing how many accounts will have reposts restored.")
    }
  }

  private func accountRow(for did: String) -> some View {
    let profile = profilesByDID[did]
    let handle = profile?.handle.description
    let displayName = profile?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = (displayName?.isEmpty == false ? displayName : nil) ?? handle.map { "@\($0)" }
      ?? String(localized: "Unknown account", comment: "Placeholder for a hidden-reposts account whose profile has not loaded")
    let subtitle = handle.map { "@\($0)" }

    return HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: profile?.finalAvatarURL(),
        displayName: displayName,
        handle: handle,
        size: AvatarSize.md,
        did: did
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .lineLimit(1)
        if let subtitle, subtitle != title {
          Text(subtitle)
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      Spacer(minLength: Space.sm)

      Button("Show Reposts") {
        appState.feedFilterSettings.setRepostMuted(false, for: did)
      }
      .buttonStyle(.catbird(.tonal, size: .sm))
      .frame(minHeight: ControlHeight.minHitTarget)
      .accessibilityLabel("Show reposts from \(title)")
    }
    .padding(.vertical, Space.hairline)
  }

  private func removeOffsets(_ offsets: IndexSet) {
    let dids = sortedDIDs
    for index in offsets where dids.indices.contains(index) {
      appState.feedFilterSettings.setRepostMuted(false, for: dids[index])
    }
  }

  @MainActor
  private func hydrateProfiles(for dids: [String]) async {
    guard !dids.isEmpty, let client = appState.atProtoClient else { return }
    let missing = dids.filter { profilesByDID[$0] == nil }
    guard !missing.isEmpty else { return }
    isLoading = true
    defer { isLoading = false }

    for start in stride(from: 0, to: missing.count, by: 25) {
      guard !Task.isCancelled else { return }
      let batch = Array(missing[start..<min(start + 25, missing.count)])
      let actors = batch.compactMap { try? ATIdentifier(string: $0) }
      guard !actors.isEmpty else { continue }
      do {
        let (code, output) = try await client.app.bsky.actor.getProfiles(input: .init(actors: actors))
        guard !Task.isCancelled, (200..<300).contains(code), let profiles = output?.profiles else { continue }
        for profile in profiles {
          profilesByDID[profile.did.didString()] = profile
        }
      } catch {
        logger.debug("Originals-only profile hydration skipped: \(error.localizedDescription)")
      }
    }
  }
}

private struct AddOriginalsOnlyAccountSheet: SettingsFormContent {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let onAdded: (String) -> Void

  @State private var query = ""
  @State private var results: [AppBskyActorDefs.ProfileViewBasic] = []
  @State private var isSearching = false
  @State private var searchError: String?

  private var trimmedQuery: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    NavigationStack {
      List {
        if let searchError {
          Section {
            CatbirdNotice(tone: .warning, message: Text(searchError))
          }
        }

        if isSearching && results.isEmpty {
          Section {
            HStack(spacing: Space.sm) {
              Spacer()
              ProgressView("Searching accounts…")
              Spacer()
            }
            .padding(.vertical, Space.md)
          }
        } else if trimmedQuery.isEmpty {
          Section {
            Text("Search by display name or handle to hide an account’s reposts from your feeds.")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .padding(.vertical, Space.xs)
          }
        } else if results.isEmpty {
          Section {
            ContentUnavailableView.search(text: trimmedQuery)
          }
        } else {
          Section {
            ForEach(results, id: \.did) { actor in
              actorRow(actor)
            }
          }
        }
      }
      .searchable(text: $query, prompt: "Search handle or name")
      .navigationTitle("Hide Reposts From")
      .modifier(OriginalsOnlyInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
      }
      .task(id: trimmedQuery) {
        await searchActors(for: trimmedQuery)
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large])
  }

  private func actorRow(_ actor: AppBskyActorDefs.ProfileViewBasic) -> some View {
    let did = actor.did.didString()
    let isMuted = appState.feedFilterSettings.isRepostMuted(for: did)
    let displayName = actor.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = (displayName?.isEmpty == false ? displayName : nil) ?? "@\(actor.handle.description)"

    return HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: actor.finalAvatarURL(),
        displayName: displayName,
        handle: actor.handle.description,
        size: AvatarSize.md,
        did: did
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)
        Text(verbatim: "@\(actor.handle.description)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
      }

      Spacer(minLength: Space.sm)

      Button(isMuted ? "Hidden" : "Hide Reposts") {
        let next = !isMuted
        appState.feedFilterSettings.setRepostMuted(next, for: did)
        if next {
          onAdded(did)
        }
      }
      .buttonStyle(.catbird(isMuted ? .tonal : .primary, size: .sm))
      .frame(minHeight: ControlHeight.minHitTarget)
    }
    .padding(.vertical, Space.hairline)
  }

  @MainActor
  private func searchActors(for text: String) async {
    guard !text.isEmpty else {
      results = []
      searchError = nil
      isSearching = false
      return
    }
    try? await Task.sleep(for: .milliseconds(250))
    guard !Task.isCancelled, let client = appState.atProtoClient else { return }

    isSearching = true
    searchError = nil
    defer { isSearching = false }

    do {
      let (code, output) = try await client.app.bsky.actor.searchActorsTypeahead(
        input: .init(q: text, limit: 15)
      )
      guard !Task.isCancelled else { return }
      if (200..<300).contains(code), let actors = output?.actors {
        results = actors
      } else {
        searchError = String(localized: "Couldn’t search accounts right now. Try again.", comment: "Error searching accounts to hide reposts")
      }
    } catch is CancellationError {
      return
    } catch {
      searchError = UserFacingError.message(for: error, action: "search accounts")
        ?? String(localized: "Couldn’t search accounts right now. Try again.", comment: "Error searching accounts to hide reposts")
    }
  }
}

private struct OriginalsOnlyInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
