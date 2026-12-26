import Foundation
import SwiftUI

#if os(iOS)
  import UIKit
#endif

// MARK: - Feed Menu Action Identifiers

enum FeedMenuActionID: Hashable, Sendable {
  case showInHome
  case askCatbird
  case toggleLike
  case likedBy(feedURI: String)
  case shareFeed(URL)
  case reportFeed
}

struct FeedMenuAction: Equatable, Sendable {
  let id: FeedMenuActionID
  let title: String
  let systemImage: String
  let isDestructive: Bool
  let isDisabled: Bool
  let accessibilityIdentifier: String?

  init(
    id: FeedMenuActionID,
    title: String,
    systemImage: String,
    isDestructive: Bool = false,
    isDisabled: Bool = false,
    accessibilityIdentifier: String? = nil
  ) {
    self.id = id
    self.title = title
    self.systemImage = systemImage
    self.isDestructive = isDestructive
    self.isDisabled = isDisabled
    self.accessibilityIdentifier = accessibilityIdentifier
  }
}

enum FeedMenuItem: Equatable, Sendable {
  case action(FeedMenuAction)
  case shareLink(url: URL, title: String, systemImage: String)
}

struct FeedMenuSection: Equatable, Sendable, Identifiable {
  let id: String
  let items: [FeedMenuItem]
}

struct FeedMenuContext: Sendable {
  let hasShowInHome: Bool
  let isCopilotAvailable: Bool
  let generatorURI: String?
  let likeMenuTitle: String
  let isLiked: Bool
  let isLiking: Bool
  let displayedLikeCount: Int
  let shareURL: URL?
}

// MARK: - FeedMenuDescriptor

/// Declarative overflow menu specification shared between iOS `FeedScreenViewController`
/// and macOS `FeedScreen`.
struct FeedMenuDescriptor: Equatable, Sendable {
  let sections: [FeedMenuSection]

  var isEmpty: Bool {
    self.sections.isEmpty
  }

  var flattenedActionIDs: [FeedMenuActionID] {
    self.sections.flatMap { section in
      section.items.map { item in
        switch item {
        case .action(let action):
          return action.id
        case .shareLink(let url, _, _):
          return .shareFeed(url)
        }
      }
    }
  }

  static func overflowMenu(context: FeedMenuContext) -> FeedMenuDescriptor {
    var sections: [FeedMenuSection] = []
    if let homeSection = Self.makeHomeSection(context: context) {
      sections.append(homeSection)
    }
    if let copilotSection = Self.makeCopilotSection(context: context) {
      sections.append(copilotSection)
    }
    sections.append(contentsOf: Self.makeGeneratorSections(context: context))
    return FeedMenuDescriptor(sections: sections)
  }

  private static func makeHomeSection(context: FeedMenuContext) -> FeedMenuSection? {
    guard context.hasShowInHome else { return nil }
    return FeedMenuSection(
      id: "home",
      items: [
        .action(
          FeedMenuAction(
            id: .showInHome,
            title: String(localized: "Show in Home", comment: "Menu action to open a custom feed in the Home tab."),
            systemImage: "house",
            accessibilityIdentifier: "feed.discovery.showInHome"
          )
        )
      ]
    )
  }

  private static func makeCopilotSection(context: FeedMenuContext) -> FeedMenuSection? {
    guard context.isCopilotAvailable else { return nil }
    return FeedMenuSection(
      id: "copilot",
      items: [
        .action(
          FeedMenuAction(
            id: .askCatbird,
            title: String(
              localized: "Ask Catbird",
              comment: "Menu action to open Ask Catbird for the current feed."
            ),
            systemImage: "sparkles"
          )
        )
      ]
    )
  }

  private static func makeGeneratorSections(context: FeedMenuContext) -> [FeedMenuSection] {
    guard let generatorURI = context.generatorURI else { return [] }
    var primaryItems: [FeedMenuItem] = [
      .action(
        FeedMenuAction(
          id: .toggleLike,
          title: context.likeMenuTitle,
          systemImage: context.isLiked ? "heart.fill" : "heart",
          isDisabled: context.isLiking
        )
      )
    ]

    if context.displayedLikeCount > 0 {
      primaryItems.append(
        .action(
          FeedMenuAction(
            id: .likedBy(feedURI: generatorURI),
            title: String(localized: "Liked By", comment: "Menu action to view accounts who liked this feed."),
            systemImage: "person.2"
          )
        )
      )
    }

    if let shareURL = context.shareURL {
      primaryItems.append(
        .shareLink(
          url: shareURL,
          title: String(localized: "Share Feed", comment: "Menu action to share a link to this feed."),
          systemImage: "square.and.arrow.up"
        )
      )
    }

    let moderationSection = FeedMenuSection(
      id: "generatorModeration",
      items: [
        .action(
          FeedMenuAction(
            id: .reportFeed,
            title: String(
              localized: "Report Feed",
              comment: "Destructive menu action to report a custom feed."
            ),
            systemImage: "exclamationmark.circle",
            isDestructive: true
          )
        )
      ]
    )
    return [FeedMenuSection(id: "generatorPrimary", items: primaryItems), moderationSection]
  }
}

// MARK: - iOS UIKit Menu Builder

#if os(iOS)
  extension FeedMenuDescriptor {
    @MainActor
    func makeUIMenu(onAction: @escaping @MainActor (FeedMenuActionID) -> Void) -> UIMenu {
      let groups = self.sections.map { section in
        let children = section.items.map { item -> UIAction in
          switch item {
          case .action(let action):
            return Self.makeUIAction(for: action, onAction: onAction)
          case .shareLink(let url, let title, let systemImage):
            return UIAction(title: title, image: UIImage(systemName: systemImage)) { _ in
              onAction(.shareFeed(url))
            }
          }
        }
        return UIMenu(options: .displayInline, children: children)
      }
      return UIMenu(children: groups)
    }

    @MainActor
    private static func makeUIAction(
      for action: FeedMenuAction,
      onAction: @escaping @MainActor (FeedMenuActionID) -> Void
    ) -> UIAction {
      var attributes: UIMenuElement.Attributes = []
      if action.isDestructive {
        attributes.insert(.destructive)
      }
      if action.isDisabled {
        attributes.insert(.disabled)
      }
      let uiAction = UIAction(
        title: action.title,
        image: UIImage(systemName: action.systemImage),
        attributes: attributes
      ) { _ in
        onAction(action.id)
      }
      if let identifier = action.accessibilityIdentifier {
        uiAction.accessibilityIdentifier = identifier
      }
      return uiAction
    }
  }
#endif

// MARK: - macOS SwiftUI Menu Renderer

#if os(macOS)
  struct FeedOverflowMenuContent: View {
    let descriptor: FeedMenuDescriptor
    let onAction: @MainActor (FeedMenuActionID) -> Void

    var body: some View {
      ForEach(Array(descriptor.sections.enumerated()), id: \.element.id) { index, section in
        if index > 0 {
          Divider()
        }
        ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
          self.itemView(for: item)
        }
      }
    }

    @ViewBuilder
    private func itemView(for item: FeedMenuItem) -> some View {
      switch item {
      case .action(let action):
        let button = Button(role: action.isDestructive ? .destructive : nil) {
          onAction(action.id)
        } label: {
          Label(action.title, systemImage: action.systemImage)
        }
        .disabled(action.isDisabled)

        if let identifier = action.accessibilityIdentifier {
          button.accessibilityIdentifier(identifier)
        } else {
          button
        }
      case .shareLink(let url, let title, let systemImage):
        ShareLink(item: url) {
          Label(title, systemImage: systemImage)
        }
      }
    }
  }
#endif
