import SwiftUI

/// The name and picture for one person in a workspace list, looked up from the chat profile
/// cache and fetched when it isn't there yet. Until then the row shows what the list gave it.
struct WorkspacePersonProfile: Equatable, Sendable {
  var handle: String?
  var displayName: String?
  var avatarURL: URL?

  /// The name to show: display name, then handle, then the DID.
  func title(did: String) -> String {
    if let displayName, !displayName.isEmpty { return displayName }
    return WorkspaceMembersView.label(handle: handle, did: did)
  }

  /// The handle line under a display name, when there is one to show.
  var subtitle: String? {
    guard let displayName, !displayName.isEmpty,
      let handle = GroupSessionPresentation.sanitizedHandle(handle)
    else { return nil }
    return "@\(handle)"
  }

  @MainActor
  static func resolve(did: String, appState: AppState) async -> WorkspacePersonProfile? {
    let state = appState.effectiveMLSAppState
    guard let client = state.atProtoClient else { return nil }
    let found = await state.mlsProfileEnricher.ensureProfiles(for: [did], using: client)
    guard let profile = found[did] else { return nil }
    return WorkspacePersonProfile(
      handle: profile.handle,
      displayName: profile.displayName,
      avatarURL: profile.avatarURL
    )
  }
}

private struct WorkspacePersonProfileLoader: ViewModifier {
  @Environment(AppState.self) private var appState
  let did: String
  @Binding var profile: WorkspacePersonProfile

  func body(content: Content) -> some View {
    content.task(id: did) {
      if let resolved = await WorkspacePersonProfile.resolve(did: did, appState: appState) {
        profile = resolved
      }
    }
  }
}

extension View {
  /// Fills `profile` for `did` when the row appears.
  func workspacePersonProfile(did: String, into profile: Binding<WorkspacePersonProfile>) -> some View {
    modifier(WorkspacePersonProfileLoader(did: did, profile: profile))
  }
}
