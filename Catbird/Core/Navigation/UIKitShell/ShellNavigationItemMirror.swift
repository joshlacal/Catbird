#if os(iOS)
  import UIKit

  // MARK: - ShellNavigationItemMirror

  /// Keeps a container's `UINavigationItem` in step with the item of the child it embeds.
  ///
  /// `AgeProtectedContainerViewController` is what sits on the navigation stack, so the
  /// navigation bar reads the container's item, not the child's. SwiftUI writes `.toolbar`,
  /// `.navigationTitle` and `.searchable` into the hosting child's own item (toolbar items as
  /// leading, center and trailing item groups), and it does so again whenever those modifiers
  /// change, for example when a toolbar is gated on a model that loads after the screen
  /// appears. A one-time copy at embed time misses those later writes, so this mirror
  /// observes the child's item with KVO and copies each change.
  ///
  /// A value the child clears is cleared on the container only if the container still shows
  /// the value this mirror copied.
  ///
  /// A UIKit `CatbirdShellChildController` writes the container's item itself through
  /// `shellNavigationItem`, and UIKit can rewrite that child's own item afterwards (a search
  /// controller moves to the item that shows it). Those children get the one-time copy only,
  /// with `tracksChanges` false, so later writes to their own item cannot undo that setup.
  ///
  /// Such a child may embed a SwiftUI page of its own. A second mirror then follows that page's
  /// item, `trailingItems` only: the child sets the title and controls, SwiftUI the buttons.
  @MainActor
  final class ShellNavigationItemMirror {
    enum Content {
      case everything
      case trailingItems
    }

    private let source: UINavigationItem
    private let content: Content
    private weak var target: UINavigationItem?
    private var observations: [NSKeyValueObservation] = []

    private var mirroredTitle: String?
    private var mirroredTitleView: UIView?
    private var mirroredLeftItems: [UIBarButtonItem]?
    private var mirroredRightItems: [UIBarButtonItem]?
    private var mirroredLeadingGroups: [UIBarButtonItemGroup] = []
    private var mirroredCenterGroups: [UIBarButtonItemGroup] = []
    private var mirroredTrailingGroups: [UIBarButtonItemGroup] = []
    private var mirroredSearchController: UISearchController?
    private var mirroredTitleMenu = false

    init(
      source: UINavigationItem,
      target: UINavigationItem,
      tracksChanges: Bool,
      content: Content = .everything
    ) {
      self.source = source
      self.target = target
      self.content = content
      self.sync()
      guard tracksChanges else { return }
      self.observations = [
        self.observeChanges(of: \.rightBarButtonItems),
        self.observeChanges(of: \.trailingItemGroups)
      ]
      guard content == .everything else { return }
      self.observations += [
        self.observeChanges(of: \.title),
        self.observeChanges(of: \.titleView),
        self.observeChanges(of: \.titleMenuProvider),
        self.observeChanges(of: \.leftBarButtonItems),
        self.observeChanges(of: \.searchController),
        self.observeChanges(of: \.largeTitleDisplayMode),
        self.observeChanges(of: \.style),
        self.observeChanges(of: \.leadingItemGroups),
        self.observeChanges(of: \.centerItemGroups)
      ]
    }

    isolated deinit {
      self.stop()
    }

    func stop() {
      for observation in self.observations {
        observation.invalidate()
      }
      self.observations = []
    }

    private func observeChanges<Value>(
      of keyPath: KeyPath<UINavigationItem, Value>
    ) -> NSKeyValueObservation {
      self.source.observe(keyPath, options: []) { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.sync()
        }
      }
    }

    private func sync() {
      guard let target = self.target else { return }
      let source = self.source
      self.syncTrailingItems(from: source, to: target)
      guard self.content == .everything else { return }
      self.syncTitle(from: source, to: target)
      self.syncTitleView(from: source, to: target)
      self.syncTitleMenu(from: source, to: target)
      self.syncLeadingAndCenterItems(from: source, to: target)
      self.syncSearch(from: source, to: target)
      self.syncPresentation(from: source, to: target)
    }

    private func syncTitle(from source: UINavigationItem, to target: UINavigationItem) {
      if let title = source.title {
        if target.title != title { target.title = title }
        self.mirroredTitle = title
      } else if let mirrored = self.mirroredTitle {
        if target.title == mirrored { target.title = nil }
        self.mirroredTitle = nil
      }
    }

    private func syncTitleView(from source: UINavigationItem, to target: UINavigationItem) {
      if let titleView = source.titleView {
        if target.titleView !== titleView { target.titleView = titleView }
        self.mirroredTitleView = titleView
      } else if let mirrored = self.mirroredTitleView {
        if target.titleView === mirrored { target.titleView = nil }
        self.mirroredTitleView = nil
      }
    }

    private func syncTitleMenu(from source: UINavigationItem, to target: UINavigationItem) {
      if let titleMenuProvider = source.titleMenuProvider {
        target.titleMenuProvider = titleMenuProvider
        self.mirroredTitleMenu = true
      } else if self.mirroredTitleMenu {
        target.titleMenuProvider = nil
        self.mirroredTitleMenu = false
      }
    }

    /// SwiftUI places `.toolbar` items in item groups rather than in the bar button item arrays.
    private func syncTrailingItems(from source: UINavigationItem, to target: UINavigationItem) {
      self.mirroredRightItems = Self.syncItems(
        source.rightBarButtonItems,
        on: target,
        at: \.rightBarButtonItems,
        previouslyMirrored: self.mirroredRightItems
      )
      self.mirroredTrailingGroups = Self.syncGroups(
        source.trailingItemGroups,
        on: target,
        at: \.trailingItemGroups,
        previouslyMirrored: self.mirroredTrailingGroups
      )
    }

    private func syncLeadingAndCenterItems(from source: UINavigationItem, to target: UINavigationItem) {
      self.mirroredLeftItems = Self.syncItems(
        source.leftBarButtonItems,
        on: target,
        at: \.leftBarButtonItems,
        previouslyMirrored: self.mirroredLeftItems
      )
      self.mirroredLeadingGroups = Self.syncGroups(
        source.leadingItemGroups,
        on: target,
        at: \.leadingItemGroups,
        previouslyMirrored: self.mirroredLeadingGroups
      )
      self.mirroredCenterGroups = Self.syncGroups(
        source.centerItemGroups,
        on: target,
        at: \.centerItemGroups,
        previouslyMirrored: self.mirroredCenterGroups
      )
    }

    private func syncSearch(from source: UINavigationItem, to target: UINavigationItem) {
      if let searchController = source.searchController {
        if target.searchController !== searchController { target.searchController = searchController }
        target.hidesSearchBarWhenScrolling = source.hidesSearchBarWhenScrolling
        self.mirroredSearchController = searchController
      } else {
        if let mirrored = self.mirroredSearchController, target.searchController === mirrored {
          target.searchController = nil
        }
        self.mirroredSearchController = nil
        if !source.hidesSearchBarWhenScrolling {
          target.hidesSearchBarWhenScrolling = false
        }
      }
      if source.preferredSearchBarPlacement != .automatic {
        target.preferredSearchBarPlacement = source.preferredSearchBarPlacement
      }
    }

    private func syncPresentation(from source: UINavigationItem, to target: UINavigationItem) {
      if source.largeTitleDisplayMode != .automatic, target.largeTitleDisplayMode != source.largeTitleDisplayMode {
        target.largeTitleDisplayMode = source.largeTitleDisplayMode
      }
      if let backAction = source.backAction {
        target.backAction = backAction
      }
      if source.style != .navigator, target.style != source.style {
        target.style = source.style
      }
    }

    /// Copies non-empty `items` to `target`, or clears what this mirror copied before when the
    /// source has none. Returns the items now mirrored.
    private static func syncItems(
      _ items: [UIBarButtonItem]?,
      on target: UINavigationItem,
      at keyPath: ReferenceWritableKeyPath<UINavigationItem, [UIBarButtonItem]?>,
      previouslyMirrored: [UIBarButtonItem]?
    ) -> [UIBarButtonItem]? {
      if let items, !items.isEmpty {
        if !Self.isSameItems(target[keyPath: keyPath], items) {
          target[keyPath: keyPath] = items
        }
        return items
      }
      if let previouslyMirrored, Self.isSameItems(target[keyPath: keyPath], previouslyMirrored) {
        target[keyPath: keyPath] = nil
      }
      return nil
    }

    /// Copies non-empty `groups` to `target`, or clears what this mirror copied before when the
    /// source has none. Returns the groups now mirrored.
    private static func syncGroups(
      _ groups: [UIBarButtonItemGroup],
      on target: UINavigationItem,
      at keyPath: ReferenceWritableKeyPath<UINavigationItem, [UIBarButtonItemGroup]>,
      previouslyMirrored: [UIBarButtonItemGroup]
    ) -> [UIBarButtonItemGroup] {
      if !groups.isEmpty {
        if !Self.isSameObjects(target[keyPath: keyPath], groups) {
          target[keyPath: keyPath] = groups
        }
        return groups
      }
      if !previouslyMirrored.isEmpty, Self.isSameObjects(target[keyPath: keyPath], previouslyMirrored) {
        target[keyPath: keyPath] = []
      }
      return []
    }

    private static func isSameItems(_ lhs: [UIBarButtonItem]?, _ rhs: [UIBarButtonItem]) -> Bool {
      guard let lhs else { return false }
      return Self.isSameObjects(lhs, rhs)
    }

    private static func isSameObjects<Element: AnyObject>(_ lhs: [Element], _ rhs: [Element]) -> Bool {
      lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0 === $1 }
    }
  }
#endif
