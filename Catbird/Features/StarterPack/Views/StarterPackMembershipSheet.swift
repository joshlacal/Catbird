import Petrel
import SwiftUI

/// The pack and its backing reference list must belong to the session. A
/// membership is a listitem record, never the list or starter pack itself.
struct StarterPackMembership: Identifiable, Sendable {
  let id: String
  let name: String
  let list: ATProtocolURI
  let optedOut: Bool
  private(set) var membership: ATProtocolURI?
  private(set) var count: Int?

  var canToggle: Bool {
    if membership != nil { return true }
    return !optedOut && (count ?? 0) < StarterPackDraft.maxProfilesCount
  }

  init?(
    _ result: AppBskyGraphGetStarterPacksWithMembership.StarterPackWithMembership,
    owner: String,
    target: String
  ) {
    let pack = result.starterPack
    guard owner != target, pack.creator.did.didString() == owner,
      Self.owns(pack.uri, owner, AppBskyGraphStarterpack.typeNSID),
      let record = pack.record.decoded(AppBskyGraphStarterpack.self),
      let list = pack.list, list.purpose == .appbskygraphdefsreferencelist,
      list.uri == record.list, Self.owns(list.uri, owner, AppBskyGraphList.typeNSID)
    else { return nil }

    let sample = pack.listItemsSample?.first { $0.subject.did.didString() == target }
    let item = result.listItem ?? sample
    if let item {
      guard item.subject.did.didString() == target,
        Self.owns(item.uri, owner, AppBskyGraphListitem.typeNSID)
      else { return nil }
    }
    id = pack.uri.uriString()
    self.list = list.uri
    name = record.name
    optedOut = item?.subjectOptedOut == true || sample?.subjectOptedOut == true
    membership = item?.uri
    count = list.listItemCount
  }

  private static func owns(_ uri: ATProtocolURI, _ owner: String, _ type: NSID) -> Bool {
    !uri.isSpace && uri.authority == owner && uri.collectionNSID == type && uri.rkey != nil
  }

  mutating func didSave(_ item: ATProtocolURI?) {
    if let count, (membership == nil) != (item == nil) {
      self.count = max(0, count + (item == nil ? -1 : 1))
    }
    membership = item
  }
}

struct StarterPackMembershipSheet: View {
  let profile: AppBskyActorDefs.ProfileViewDetailed
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @State private var packs = [StarterPackMembership]()
  @State private var pendingLists = Set<String>()
  @State private var loading = false
  @State private var failed = false
  @State private var failedWrite = false
  @State private var creating = false
  @State private var refresh = 0
  @State private var owner: String?
  private var target: String { profile.did.didString() }

  var body: some View {
    NavigationStack {
      SettingsList {
        Section {
          ForEach(packs) { pack in row(pack) }
          if loading {
            ProgressView("Loading starter packs…")
          } else if failed {
            Text("Couldn’t load your starter packs.")
            Button("Try Again") { refresh += 1 }
              .buttonStyle(.catbird(.tonal))
          } else if packs.isEmpty {
            Text("You don’t have any starter packs yet.")
              .foregroundStyle(theme.text(.secondary))
          }
        } header: {
          Text(verbatim: "@\(profile.handle.description)")
        } footer: {
          Text("Starter packs are public. Adding or removing a person takes effect immediately.")
        }

        Button {
          creating = true
        } label: {
          Label("Create Starter Pack", systemImage: "plus")
        }
        .buttonStyle(.catbird(.tonal))
        .disabled(!pendingLists.isEmpty || owner == nil)
      }
      .navigationTitle("Add to Starter Packs")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .disabled(!pendingLists.isEmpty)
        }
      }
      .interactiveDismissDisabled(!pendingLists.isEmpty)
      .alert("Couldn’t update this starter pack. Try again.", isPresented: $failedWrite) {
        Button("OK", role: .cancel) {}
      }
      .sheet(isPresented: $creating) {
        StarterPackWizardView(
          initialMember: .init(
            did: profile.did, handle: profile.handle, displayName: profile.displayName,
            pronouns: profile.pronouns, avatar: profile.avatar, viewer: profile.viewer, labels: profile.labels
          )
        ) { _ in
          refresh += 1
        }
      }
      .task(id: refresh) { await load() }
      .onChange(of: appState.userDID) { _, _ in dismiss() }
    }
  }

  private func row(_ pack: StarterPackMembership) -> some View {
    let listID = pack.list.uriString()
    let busy = pendingLists.contains(listID)
    return HStack(spacing: Space.md) {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(verbatim: pack.name)
          .appFont(AppTextRole.body)
        if pack.optedOut {
          Text("Opted out")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        } else if let count = pack.count {
          Text("\(count) of \(StarterPackDraft.maxProfilesCount) people")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
      }
      Spacer()
      Button {
        Task { await toggle(pack) }
      } label: {
        if pack.membership == nil {
          Text("Add")
        } else {
          Text("Remove")
        }
      }
      .buttonStyle(.catbird(pack.membership == nil ? .primary : .tonal, isLoading: busy))
      .disabled(busy || !pack.canToggle || loading)
    }
  }

  private func load() async {
    let signedIn = appState.userDID
    guard let client = appState.atProtoClient, !signedIn.isEmpty,
      signedIn != target, appState.ageAccess.allows(.generalContent)
    else {
      failed = true
      return
    }
    owner = signedIn
    loading = true
    failed = false
    defer { if !Task.isCancelled { loading = false } }
    do {
      guard try await client.getDid() == signedIn else { throw ListError.permissionDenied }
      let actor = try ATIdentifier(string: target)
      var cursor: String?
      var cursors = Set<String>()
      var seen = Set<String>()
      var loaded = [StarterPackMembership]()
      repeat {
        let (status, page) = try await client.app.bsky.graph.getStarterPacksWithMembership(
          input: .init(actor: actor, limit: 50, cursor: cursor)
        )
        try Task.checkCancellation()
        guard status == 200, let page, signedIn == appState.userDID else { throw ListError.invalidResponse }
        for item in page.starterPacksWithMembership {
          if let pack = StarterPackMembership(item, owner: signedIn, target: target),
            seen.insert(pack.id).inserted
          {
            loaded.append(pack)
          }
        }
        cursor = page.cursor
        if let cursor, !cursors.insert(cursor).inserted { throw ListError.invalidResponse }
      } while cursor != nil
      packs = loaded
    } catch {
      if !Task.isCancelled { failed = true }
    }
  }

  private func toggle(_ pack: StarterPackMembership) async {
    let list = pack.list.uriString()
    guard let owner, owner == appState.userDID, appState.ageAccess.allows(.generalContent),
      !loading, pack.canToggle, packs.contains(where: { $0.id == pack.id && $0.membership == pack.membership }),
      pendingLists.insert(list).inserted
    else { return }
    defer { pendingLists.remove(list) }
    do {
      let updated: ATProtocolURI?
      if let item = pack.membership {
        try await appState.listManager.removeMember(userDID: target, from: list, listItemURI: item)
        updated = nil
      } else {
        guard
          let created = try await appState.listManager.addMember(
            userDID: target, to: list, skipDuplicateCheck: true
          )
        else { throw ListError.invalidResponse }
        updated = created
      }
      guard appState.userDID == owner else { return }
      for index in packs.indices where packs[index].list == pack.list {
        packs[index].didSave(updated)
      }
    } catch {
      failedWrite = true
    }
  }
}
