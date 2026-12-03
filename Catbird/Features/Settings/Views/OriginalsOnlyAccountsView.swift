import OSLog
import Petrel
import SwiftUI

/// Lists accounts whose reposts are hidden from your feeds ("Hidden Reposts") and lets
/// you show them again. The list is saved on this device.
struct OriginalsOnlyAccountsView: View {
  @Environment(AppState.self) private var appState
  @State private var profilesByDID: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
  @State private var isLoading = false
  @State private var confirmingClearAll = false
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
      }

      Section {
        if sortedDIDs.isEmpty {
          ContentUnavailableView(
            "No Hidden Reposts",
            systemImage: "arrow.2.squarepath",
            description: Text("When you hide reposts from an account, it shows up here.")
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
