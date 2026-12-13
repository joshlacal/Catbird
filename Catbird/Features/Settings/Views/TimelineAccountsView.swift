import OSLog
import Petrel
import SwiftUI

/// Accounts hidden from or slowed down in Following, feeds and lists. Both lists are saved on
/// this device only and are never shared with Bluesky or other people.
struct TimelineAccountsView: View {
  @Environment(AppState.self) private var appState
  @State private var profilesByDID: [String: AppBskyActorDefs.ProfileViewDetailed] = [:]
  private let logger = Logger(subsystem: "blue.catbird", category: "TimelineAccounts")

  private var hiddenDIDs: [String] {
    appState.feedFilterSettings.timelineHiddenAuthorDIDs.sorted()
  }

  private var slowedDIDs: [String] {
    appState.feedFilterSettings.timelineSlowedAuthors.keys.sorted()
  }

  var body: some View {
    Form {
      Section {
        Text(
          "Choose how often you see someone without muting them. Their posts still show in threads, notifications, search and on their profile. Only you can see these choices, and they stay on this device."
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(.secondary)
        .padding(.vertical, Space.xs)
      }

      Section {
        if slowedDIDs.isEmpty {
          Text("No one yet. Choose Slow Down from a post’s menu or a profile’s menu.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
        } else {
          ForEach(slowedDIDs, id: \.self) { did in
            slowedRow(for: did)
          }
          .onDelete { offsets in
            let dids = slowedDIDs
            for index in offsets where dids.indices.contains(index) {
              appState.feedFilterSettings.setTimelinePace(nil, for: dids[index])
            }
          }
        }
      } header: {
        Label("Slowed Down", systemImage: TimelineAuthorChoices.slowSymbol)
      } footer: {
        Text("You’ll see up to the number of posts you pick from each person per day in your timelines.")
      }

      Section {
        if hiddenDIDs.isEmpty {
          Text("No one yet. Choose Hide from Timeline from a post’s menu or a profile’s menu.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
        } else {
          ForEach(hiddenDIDs, id: \.self) { did in
            hiddenRow(for: did)
          }
          .onDelete { offsets in
            let dids = hiddenDIDs
            for index in offsets where dids.indices.contains(index) {
              appState.feedFilterSettings.setHiddenFromTimeline(false, for: dids[index])
            }
          }
        }
      } header: {
        Label("Hidden from Timeline", systemImage: TimelineAuthorChoices.hideSymbol)
      } footer: {
        Text("Their posts and reposts don’t appear in Following, your feeds or your lists.")
      }
    }
    .navigationTitle("Hidden & Slowed Accounts")
    .modifier(InlineTitleModifier())
    .task(id: hiddenDIDs + slowedDIDs) {
      await hydrateProfiles(for: hiddenDIDs + slowedDIDs)
    }
  }

  // MARK: - Rows

  private func slowedRow(for did: String) -> some View {
    let pace = appState.feedFilterSettings.timelinePace(for: did) ?? .default
    return HStack(spacing: Space.md) {
      accountLabel(for: did)
      Spacer(minLength: Space.sm)
      Menu {
        Picker(
          selection: Binding(
            get: { pace },
            set: { appState.feedFilterSettings.setTimelinePace($0, for: did) }
          )
        ) {
          ForEach(TimelinePace.allCases) { option in
            Text(option.title).tag(option)
          }
        } label: {
          Text("Posts a day", comment: "Accessibility label for the slow-down daily post limit picker.")
        }
        .pickerStyle(.inline)
        Divider()
        Button {
          appState.feedFilterSettings.setTimelinePace(nil, for: did)
        } label: {
          Label("Show Every Post", systemImage: "arrow.uturn.backward")
        }
      } label: {
        Text(pace.title)
          .appFont(AppTextRole.subheadline)
          .frame(minHeight: ControlHeight.minHitTarget)
      }
      .accessibilityIdentifier("settings.timelineAccounts.pace.\(did)")
    }
  }

  private func hiddenRow(for did: String) -> some View {
    HStack(spacing: Space.md) {
      accountLabel(for: did)
      Spacer(minLength: Space.sm)
      Button("Show") {
        appState.feedFilterSettings.setHiddenFromTimeline(false, for: did)
      }
      .buttonStyle(.catbird(.tonal, size: .sm))
      .frame(minHeight: ControlHeight.minHitTarget)
      .accessibilityIdentifier("settings.timelineAccounts.show.\(did)")
    }
  }

  private func accountLabel(for did: String) -> some View {
    let profile = profilesByDID[did]
    let handle = profile?.handle.description
    let displayName = profile?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let title =
      (displayName?.isEmpty == false ? displayName : nil) ?? handle.map { "@\($0)" }
      ?? String(localized: "Loading account…", comment: "Placeholder for an account whose profile has not loaded yet.")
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
    }
    .accessibilityElement(children: .combine)
  }

  // MARK: - Profiles

  @MainActor
  private func hydrateProfiles(for dids: [String]) async {
    guard let client = appState.atProtoClient else { return }
    let missing = Array(Set(dids)).filter { profilesByDID[$0] == nil }
    for start in stride(from: 0, to: missing.count, by: 25) {
      guard !Task.isCancelled else { return }
      let actors = missing[start..<min(start + 25, missing.count)].compactMap { try? ATIdentifier(string: $0) }
      guard !actors.isEmpty else { continue }
      do {
        let (code, output) = try await client.app.bsky.actor.getProfiles(input: .init(actors: actors))
        guard !Task.isCancelled, (200..<300).contains(code), let profiles = output?.profiles else { continue }
        for profile in profiles {
          profilesByDID[profile.did.didString()] = profile
        }
      } catch {
        logger.debug("Timeline account profiles not loaded: \(error.localizedDescription)")
      }
    }
  }
}

private struct InlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
