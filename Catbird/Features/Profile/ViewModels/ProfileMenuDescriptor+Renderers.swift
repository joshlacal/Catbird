import Foundation
import Petrel
import SwiftUI

#if os(iOS)
  import UIKit
#endif

// MARK: - iOS UIKit Menu Builder

#if os(iOS)
  extension ProfileMenuDescriptor {
    @MainActor
    func makeUIMenu(
      appState: AppState,
      deferredVerificationProvider: (@MainActor () -> ProfileVerificationAction?)? = nil,
      onAction: @escaping @MainActor (ProfileMenuActionID) -> Void
    ) -> UIMenu {
      var menuElements: [UIMenuElement] = []
      var insertedDeferred = false

      for section in self.sections {
        let children = section.items.flatMap {
          Self.makeUIMenuElements(for: $0, appState: appState, onAction: onAction)
        }
        if !children.isEmpty {
          menuElements.append(UIMenu(options: .displayInline, children: children))
        }
        if section.id == "top", let provider = deferredVerificationProvider,
          !self.sections.contains(where: { $0.id == "verification" })
        {
          menuElements.append(Self.makeDeferredVerificationElement(provider: provider, onAction: onAction))
          insertedDeferred = true
        }
      }

      if !insertedDeferred, let provider = deferredVerificationProvider,
        !self.sections.contains(where: { $0.id == "verification" })
      {
        menuElements.insert(Self.makeDeferredVerificationElement(provider: provider, onAction: onAction), at: 0)
      }

      return UIMenu(children: menuElements)
    }

    @MainActor
    private static func makeDeferredVerificationElement(
      provider: @escaping @MainActor () -> ProfileVerificationAction?,
      onAction: @escaping @MainActor (ProfileMenuActionID) -> Void
    ) -> UIDeferredMenuElement {
      UIDeferredMenuElement.uncached { complete in
        guard let action = provider() else {
          complete([])
          return
        }
        let descriptorAction = Self.verificationMenuAction(for: action)
        complete([Self.makeUIAction(for: descriptorAction, onAction: onAction)])
      }
    }

    @MainActor
    private static func makeUIMenuElements(
      for item: ProfileMenuItem,
      appState: AppState,
      onAction: @escaping @MainActor (ProfileMenuActionID) -> Void
    ) -> [UIMenuElement] {
      switch item {
      case .action(let action):
        return [Self.makeUIAction(for: action, onAction: onAction)]
      case .shareLink(let url, let title, let systemImage):
        return [
          UIAction(title: title, image: UIImage(systemName: systemImage)) { _ in
            onAction(.shareProfile(url))
          }
        ]
      case .timelineAuthorChoices(let did, let handle):
        return TimelineAuthorChoices.menuElements(did: did, handle: handle, appState: appState)
      case .muteSubmenu(let title, let systemImage, let durations):
        let muteActions = durations.map { duration in
          UIAction(
            title: duration.menuTitle,
            image: UIImage(systemName: duration.systemImage)
          ) { _ in
            onAction(.muteUser(duration))
          }
        }
        return [UIMenu(title: title, image: UIImage(systemName: systemImage), children: muteActions)]
      }
    }

    @MainActor
    private static func makeUIAction(
      for action: ProfileMenuAction,
      onAction: @escaping @MainActor (ProfileMenuActionID) -> Void
    ) -> UIAction {
      var attributes: UIMenuElement.Attributes = []
      if action.isDestructive {
        attributes.insert(.destructive)
      }
      if action.isDisabled {
        attributes.insert(.disabled)
      }
      let image: UIImage?
      switch action.image {
      case .system(let name):
        image = UIImage(systemName: name)
      case .asset(let name):
        image = UIImage(named: name)
      }
      return UIAction(
        title: action.title,
        subtitle: action.subtitle,
        image: image,
        attributes: attributes
      ) { _ in
        onAction(action.id)
      }
    }
  }
#endif

// MARK: - macOS SwiftUI Menu Renderer

#if os(macOS)
  struct ProfileMenuContent: View {
    let descriptor: ProfileMenuDescriptor
    let onAction: @MainActor (ProfileMenuActionID) -> Void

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
    private func itemView(for item: ProfileMenuItem) -> some View {
      switch item {
      case .action(let action):
        self.actionButton(for: action)
      case .shareLink(let url, let title, let systemImage):
        ShareLink(item: url) {
          Label(title, systemImage: systemImage)
        }
      case .timelineAuthorChoices(let did, let handle):
        TimelineAuthorChoiceMenuItems(did: did, handle: handle)
      case .muteSubmenu(let title, let systemImage, let durations):
        Menu {
          ForEach(durations) { duration in
            Button {
              onAction(.muteUser(duration))
            } label: {
              Label(duration.menuTitle, systemImage: duration.systemImage)
            }
          }
        } label: {
          Label(title, systemImage: systemImage)
        }
      }
    }

    @ViewBuilder
    private func actionButton(for action: ProfileMenuAction) -> some View {
      let button = Button(role: action.isDestructive ? .destructive : nil) {
        onAction(action.id)
      } label: {
        self.actionLabel(for: action)
      }
      .disabled(action.isDisabled)

      if let hint = action.accessibilityHint {
        button.accessibilityHint(hint)
      } else {
        button
      }
    }

    @ViewBuilder
    private func actionLabel(for action: ProfileMenuAction) -> some View {
      switch action.image {
      case .system(let name):
        Label(action.title, systemImage: name)
      case .asset(let name):
        Label(action.title, image: name)
      }
      if let subtitle = action.subtitle {
        Text(subtitle)
      }
    }
  }
#endif
