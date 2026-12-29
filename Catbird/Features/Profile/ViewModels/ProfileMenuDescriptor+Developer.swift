import Foundation

extension ProfileCurrentUserMenuContext {
  init(
    shareURL: URL?,
    isLiveFeatureEnabled: Bool,
    hasActiveLiveStatus: Bool,
    isSignOutBusy: Bool
  ) {
    self.init(
      did: nil,
      shareURL: shareURL,
      isLiveFeatureEnabled: isLiveFeatureEnabled,
      hasActiveLiveStatus: hasActiveLiveStatus,
      isSignOutBusy: isSignOutBusy,
      isDeveloperModeEnabled: false
    )
  }
}

extension ProfileMenuDescriptor {
  static func makeDeveloperSection(did: String) -> ProfileMenuSection {
    let profileURI = "at://\(did)/app.bsky.actor.profile/self"
    return ProfileMenuSection(
      id: "developer",
      items: [
        .action(
          ProfileMenuAction(
            id: .inspectRecord(atURI: profileURI),
            title: String(
              localized: "Inspect ATProto Record",
              comment: "Developer menu item to inspect profile record."
            ),
            image: .system("curlybraces")
          )
        ),
        .action(
          ProfileMenuAction(
            id: .copyATURI(profileURI),
            title: String(
              localized: "Copy AT-URI",
              comment: "Developer menu item to copy profile AT-URI."
            ),
            image: .system("link")
          )
        ),
        .action(
          ProfileMenuAction(
            id: .copyAuthorDID(did),
            title: String(
              localized: "Copy Author DID",
              comment: "Developer menu item to copy profile DID."
            ),
            image: .system("person.text.rectangle")
          )
        )
      ]
    )
  }
}
