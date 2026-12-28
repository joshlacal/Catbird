import Foundation
import Petrel

// MARK: - Profile Menu Action Identifiers

enum ProfileMenuActionID: Hashable, Sendable {
  case shareProfile(URL)
  case previewLoggedOut
  case editOrGoLive
  case labelsOnAccount
  case switchAccount
  case signOut
  case germDM
  case verification(ProfileVerificationAction)
  case toggleLabelerSubscription(wasSubscribed: Bool)
  case askCatbird
  case addToList
  case addToStarterPacks
  case searchProfile
  case toggleMutedReposts(currentlyMuted: Bool)
  case reportProfile
  case unmuteUser
  case muteUser(TimedMuteDuration)
  case toggleBlock
  case inspectRecord(atURI: String)
  case copyATURI(String)
  case copyAuthorDID(String)
}

enum ProfileMenuImage: Equatable, Sendable {
  case system(String)
  case asset(String)
}

struct ProfileMenuAction: Equatable, Sendable {
  let id: ProfileMenuActionID
  let title: String
  let subtitle: String?
  let image: ProfileMenuImage
  let isDestructive: Bool
  let isDisabled: Bool
  let accessibilityHint: String?

  init(
    id: ProfileMenuActionID,
    title: String,
    subtitle: String? = nil,
    image: ProfileMenuImage,
    isDestructive: Bool = false,
    isDisabled: Bool = false,
    accessibilityHint: String? = nil
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.image = image
    self.isDestructive = isDestructive
    self.isDisabled = isDisabled
    self.accessibilityHint = accessibilityHint
  }
}

enum ProfileMenuItem: Equatable, Sendable {
  case action(ProfileMenuAction)
  case shareLink(url: URL, title: String, systemImage: String)
  case timelineAuthorChoices(did: String, handle: String)
  case muteSubmenu(title: String, systemImage: String, durations: [TimedMuteDuration])
}

struct ProfileMenuSection: Equatable, Sendable, Identifiable {
  let id: String
  let items: [ProfileMenuItem]
}

// MARK: - Menu Contexts

struct ProfileCurrentUserMenuContext: Sendable {
  let did: String?
  let shareURL: URL?
  let isLiveFeatureEnabled: Bool
  let hasActiveLiveStatus: Bool
  let isSignOutBusy: Bool
  var isDeveloperModeEnabled = false
}

struct ProfileOtherUserMenuContext: Sendable {
  let did: String
  let handle: String
  let shareURL: URL?
  let hasGermAction: Bool
  let verificationAction: ProfileVerificationAction?
  let isLabeler: Bool
  let isSubscribedToLabeler: Bool
  let isCopilotAvailable: Bool
  let areRepostsMuted: Bool
  let isMuting: Bool
  let muteRemainingDescription: String?
  let isBlocking: Bool
  var isDeveloperModeEnabled = false
}

// MARK: - ProfileMenuDescriptor

/// Declarative menu specification shared between iOS `ProfileViewController` and macOS `UnifiedProfileView`.
struct ProfileMenuDescriptor: Equatable, Sendable {
  let sections: [ProfileMenuSection]

  static func verificationMenuAction(for action: ProfileVerificationAction) -> ProfileMenuAction {
    ProfileMenuAction(
      id: .verification(action),
      title: action.title,
      image: .system(action.symbol),
      isDestructive: action.isRemoval
    )
  }

  static func currentUser(context: ProfileCurrentUserMenuContext) -> ProfileMenuDescriptor {
    var sections: [ProfileMenuSection] = []
    if let shareURL = context.shareURL {
      sections.append(
        ProfileMenuSection(
          id: "share",
          items: [
            .shareLink(
              url: shareURL,
              title: String(localized: "Share Profile", comment: "Profile menu action to share profile URL."),
              systemImage: "square.and.arrow.up"
            ),
            previewLoggedOutItem
          ]
        )
      )
    } else {
      sections.append(ProfileMenuSection(id: "preview", items: [previewLoggedOutItem]))
    }
    sections.append(Self.makeCurrentUserAccountSection(context: context))
    if context.isDeveloperModeEnabled, let did = context.did, !did.isEmpty {
      sections.append(Self.makeDeveloperSection(did: did))
    }
    return ProfileMenuDescriptor(sections: sections)
  }

  static func otherUser(context: ProfileOtherUserMenuContext) -> ProfileMenuDescriptor {
    var sections: [ProfileMenuSection] = []
    if let topSection = Self.makeOtherUserTopSection(context: context) {
      sections.append(topSection)
    }
    if let verification = context.verificationAction {
      sections.append(
        ProfileMenuSection(
          id: "verification",
          items: [.action(Self.verificationMenuAction(for: verification))]
        )
      )
    }
    sections.append(contentsOf: Self.makeOtherUserAccountSections(context: context))
    sections.append(Self.makeOtherUserFeedSection(context: context))
    sections.append(Self.makeOtherUserModerationSection(context: context))
    if context.isDeveloperModeEnabled, !context.did.isEmpty {
      sections.append(Self.makeDeveloperSection(did: context.did))
    }
    return ProfileMenuDescriptor(sections: sections)
  }
}

extension ProfileMenuDescriptor {
  private static func makeCurrentUserAccountSection(
    context: ProfileCurrentUserMenuContext
  ) -> ProfileMenuSection {
    var items: [ProfileMenuItem] = []
    if context.isLiveFeatureEnabled {
      let liveTitle =
        context.hasActiveLiveStatus
        ? String(localized: "Edit Live", comment: "Profile menu action to edit active live status.")
        : String(localized: "Go Live", comment: "Profile menu action to start live status.")
      items.append(
        .action(
          ProfileMenuAction(
            id: .editOrGoLive, title: liveTitle, image: .system("antenna.radiowaves.left.and.right")
          )
        )
      )
    }
    items.append(
      .action(
        ProfileMenuAction(
          id: .labelsOnAccount,
          title: String(localized: "Labels on Your Account", comment: "Profile menu action to view labels."),
          image: .system("tag")
        )
      )
    )
    items.append(
      .action(
        ProfileMenuAction(
          id: .switchAccount,
          title: String(localized: "Switch Account", comment: "Profile menu action to switch accounts."),
          image: .system("person.crop.circle.badge.plus")
        )
      )
    )
    items.append(
      .action(
        ProfileMenuAction(
          id: .signOut,
          title: String(localized: "Sign Out", comment: "Profile menu action to sign out."),
          image: .system("rectangle.portrait.and.arrow.right"),
          isDestructive: true,
          isDisabled: context.isSignOutBusy
        )
      )
    )
    return ProfileMenuSection(id: "account", items: items)
  }

  private static func makeOtherUserTopSection(
    context: ProfileOtherUserMenuContext
  ) -> ProfileMenuSection? {
    var items: [ProfileMenuItem] = []
    if let shareURL = context.shareURL {
      items.append(
        .shareLink(
          url: shareURL,
          title: String(localized: "Share Profile", comment: "Profile menu action to share profile URL."),
          systemImage: "square.and.arrow.up"
        )
      )
    }
    items.append(Self.previewLoggedOutItem)
    if context.hasGermAction {
      items.append(
        .action(
          ProfileMenuAction(
            id: .germDM,
            title: String(localized: "Germ DM", comment: "Profile menu action to open Germ DM."),
            image: .asset("GermLogo"),
            accessibilityHint: String(
              localized: "Opens an external app or website to compose a message",
              comment: "Accessibility hint for the Germ DM profile menu action."
            )
          )
        )
      )
    }
    guard !items.isEmpty else { return nil }
    return ProfileMenuSection(id: "top", items: items)
  }

  private static func makeOtherUserAccountSections(
    context: ProfileOtherUserMenuContext
  ) -> [ProfileMenuSection] {
    if context.isLabeler {
      return [Self.makeLabelerSection(isSubscribed: context.isSubscribedToLabeler)]
    }
    var sections: [ProfileMenuSection] = []
    if context.isCopilotAvailable {
      sections.append(
        ProfileMenuSection(
          id: "copilot",
          items: [
            .action(
              ProfileMenuAction(
                id: .askCatbird,
                title: String(localized: "Ask Catbird", comment: "Profile menu action to open Ask Catbird."),
                image: .system("sparkles")
              )
            )
          ]
        )
      )
    }
    sections.append(Self.makeCollectionsSection())
    return sections
  }

  private static func makeLabelerSection(isSubscribed: Bool) -> ProfileMenuSection {
    let title =
      isSubscribed
      ? String(localized: "Unsubscribe from Labeler", comment: "Profile menu action to unsubscribe from labeler.")
      : String(localized: "Subscribe to Labeler", comment: "Profile menu action to subscribe to labeler.")
    return ProfileMenuSection(
      id: "labeler",
      items: [
        .action(
          ProfileMenuAction(
            id: .toggleLabelerSubscription(wasSubscribed: isSubscribed),
            title: title,
            image: .system(isSubscribed ? "checkmark.circle.fill" : "checkmark.circle")
          )
        )
      ]
    )
  }

  private static func makeCollectionsSection() -> ProfileMenuSection {
    ProfileMenuSection(
      id: "collections",
      items: [
        .action(
          ProfileMenuAction(
            id: .addToList,
            title: String(localized: "Add to List", comment: "Profile menu action to add account to a list."),
            image: .system("list.bullet.rectangle")
          )
        ),
        .action(
          ProfileMenuAction(
            id: .addToStarterPacks,
            title: String(localized: "Add to Starter Packs"),
            image: .system("person.3")
          )
        )
      ]
    )
  }

  private static func makeOtherUserFeedSection(
    context: ProfileOtherUserMenuContext
  ) -> ProfileMenuSection {
    let repostsTitle =
      context.areRepostsMuted
      ? String(localized: "Show Reposts", comment: "Profile menu action to show reposts from user.")
      : String(localized: "Hide Reposts", comment: "Profile menu action to hide reposts from user.")
    return ProfileMenuSection(
      id: "feed",
      items: [
        .action(
          ProfileMenuAction(
            id: .searchProfile,
            title: String(localized: "Search This Profile", comment: "Profile menu action to search profile posts."),
            image: .system("magnifyingglass")
          )
        ),
        .action(
          ProfileMenuAction(
            id: .toggleMutedReposts(currentlyMuted: context.areRepostsMuted),
            title: repostsTitle,
            image: .system("arrow.2.squarepath")
          )
        ),
        .timelineAuthorChoices(did: context.did, handle: context.handle)
      ]
    )
  }

  private static func makeOtherUserModerationSection(
    context: ProfileOtherUserMenuContext
  ) -> ProfileMenuSection {
    let reportTitle =
      context.isLabeler
      ? String(localized: "Report Labeler", comment: "Profile menu action to report labeler.")
      : String(localized: "Report User", comment: "Profile menu action to report user.")
    let muteItem: ProfileMenuItem =
      context.isMuting
      ? .action(
        ProfileMenuAction(
          id: .unmuteUser,
          title: String(localized: "Unmute User", comment: "Profile menu action to unmute user."),
          subtitle: context.muteRemainingDescription,
          image: .system("speaker.wave.2")
        )
      )
      : .muteSubmenu(
        title: String(localized: "Mute User", comment: "Profile menu submenu to mute user."),
        systemImage: "speaker.slash",
        durations: TimedMuteDuration.allCases
      )
    let blockTitle =
      context.isBlocking
      ? String(localized: "Unblock User", comment: "Profile menu action to unblock user.")
      : String(localized: "Block User", comment: "Profile menu action to block user.")
    let blockSymbol = context.isBlocking ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.xmark"

    return ProfileMenuSection(
      id: "moderation",
      items: [
        .action(
          ProfileMenuAction(
            id: .reportProfile,
            title: reportTitle,
            image: .system("flag")
          )
        ),
        muteItem,
        .action(
          ProfileMenuAction(
            id: .toggleBlock,
            title: blockTitle,
            image: .system(blockSymbol),
            isDestructive: true
          )
        )
      ]
    )
  }
}
