#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Navigation Chrome, FAB & Sheets

  extension FeedScreenViewController {
    var resolvedNavigationTitle: String {
      switch self.fetchType {
      case .timeline:
        return String(localized: "Timeline", comment: "Navigation destination title for the home timeline.")
      case .feed:
        return self.metadata.resolvedTitle
      case .list:
        if let name = self.listContext.listDetails?.name, !name.isEmpty {
          return name
        }
        if let initialTitle = self.metadata.initialTitle, !initialTitle.isEmpty {
          return initialTitle
        }
        return String(localized: "List", comment: "Fallback display name for an unnamed list feed.")
      default:
        return self.fetchType.displayName
      }
    }

    private var hasActiveFilters: Bool {
      QuickFilterSheet.hasAnyActiveFeedFilters(
        appState: self.appState,
        syncedFeedViewPref: self.syncedFeedViewPref
      )
    }

    private var hasOverflowMenuItems: Bool {
      self.metadata.generator != nil || self.onShowInHome != nil || CopilotAvailability.isAvailable
    }

    func configureRightBarButtonItems(on navigationItem: UINavigationItem) {
      #if targetEnvironment(macCatalyst)
        navigationItem.rightBarButtonItems = nil
      #else
        if self.showsSettingsAvatar {
          let settingsItem = self.makeSettingsAvatarBarButtonItem()
          let filterItem = self.makeQuickFilterHostBarButtonItem()
          navigationItem.rightBarButtonItems = [settingsItem, filterItem]
          return
        }

        switch self.fetchType {
        case .feed(let uri):
          var items: [UIBarButtonItem] = []
          if self.hasOverflowMenuItems {
            let overflow = self.makeOverflowBarButtonItem()
            self.overflowBarButtonItem = overflow
            items.append(overflow)
          }
          let filterItem = self.makePushedQuickFilterBarButtonItem()
          self.quickFilterBarButtonItem = filterItem
          items.append(filterItem)
          if !ClusterTrendItem.isClusterTrendFeedURI(uri) {
            items.append(self.makeLibraryBarButtonItem(uri: uri))
          }
          navigationItem.rightBarButtonItems = items

        case .timeline, .list, .author, .likes:
          navigationItem.rightBarButtonItems = nil
        }
      #endif
    }

    // MARK: - FAB Host

    func installFABHost() {
      #if !targetEnvironment(macCatalyst)
        let host = CatbirdFABHostView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment
        ) {
          MainComposeOverlayView(
            selectedFeed: self.fetchType,
            currentFeedName: self.resolvedNavigationTitle,
            matchedSourceID: "compose",
            embedsInUIKitHost: true
          )
        }
        host.install(in: self, trailingInset: Space.xl, bottomInset: Space.xl)
        self.fabHostView = host
        self.updateFABVisibility()
      #endif
    }

    func updateFABVisibility() {
      self.fabHostView?.isHidden = !self.showsComposeFAB || !self.pathBinding.wrappedValue.isEmpty
    }

    // MARK: - Navigation Bar Items & Menus

    func makeSidebarTitleMenuProvider(isList: Bool) -> (([UIMenuElement]) -> UIMenu?) {
      { [weak self] _ in
        let title =
          isList
          ? String(localized: "List Info", comment: "Navigation title menu action to open List Info sheet.")
          : String(localized: "Feed Info", comment: "Navigation title menu action to open Feed Info sheet.")
        let action = UIAction(title: title, image: UIImage(systemName: "info.circle")) { [weak self] _ in
          self?.presentFeedInfoSheet()
        }
        action.accessibilityIdentifier = "home.feedInfo"
        return UIMenu(children: [action])
      }
    }

    private func makeLibraryBarButtonItem(uri: ATProtocolURI) -> UIBarButtonItem {
      let buttonView = FeedLibraryButton(
        uri: uri,
        displayName: self.metadata.resolvedTitle,
        presentation: .toolbar,
        showsEducation: true
      )
      if let existing = self.libraryButtonHost {
        existing.rootView = CatbirdLeafRootView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          content: buttonView
        )
        let size = existing.sizeThatFits(in: CGSize(width: 160, height: ControlHeight.minHitTarget))
        existing.view.frame = CGRect(origin: .zero, size: size)
        return UIBarButtonItem(customView: existing.view)
      }
      let host = self.makeToolbarHostingController(rootView: buttonView, maxWidth: 160)
      self.libraryButtonHost = host
      return UIBarButtonItem(customView: host.view)
    }

    private func makePushedQuickFilterBarButtonItem() -> UIBarButtonItem {
      let active = self.hasActiveFilters
      let imageName = active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
      let item = UIBarButtonItem(
        image: UIImage(systemName: imageName),
        primaryAction: UIAction { [weak self] _ in
          self?.presentQuickFilterSheet()
        }
      )
      item.tintColor =
        active
        ? UIColor(self.shellEnvironment.catbirdTheme.accentChrome)
        : UIColor(self.shellEnvironment.catbirdTheme.text(.secondary))
      item.accessibilityLabel =
        active
        ? String(
          localized: "Feed Filters (Active)",
          comment: "Accessibility label for the feed filter toolbar button when filters are enabled"
        )
        : String(
          localized: "Feed Filters",
          comment: "Accessibility label for the feed filter toolbar button"
        )
      item.accessibilityIdentifier = "feedScreen.quickFilters"
      return item
    }

    private func makeOverflowBarButtonItem() -> UIBarButtonItem {
      let item = UIBarButtonItem(
        image: UIImage(systemName: "ellipsis"),
        menu: self.buildOverflowMenu()
      )
      item.accessibilityLabel = String(
        localized: "Feed Options",
        comment: "Accessibility label for the custom feed overflow menu button."
      )
      return item
    }

    private func buildOverflowMenu() -> UIMenu {
      var groups: [UIMenu] = []

      if let onShowInHome = self.onShowInHome {
        let showAction = UIAction(
          title: String(localized: "Show in Home", comment: "Menu action to open a custom feed in the Home tab."),
          image: UIImage(systemName: "house")
        ) { _ in
          onShowInHome()
        }
        showAction.accessibilityIdentifier = "feed.discovery.showInHome"
        groups.append(UIMenu(options: .displayInline, children: [showAction]))
      }

      if CopilotAvailability.isAvailable {
        let askAction = UIAction(
          title: String(localized: "Ask Catbird", comment: "Menu action to open Ask Catbird for the current feed."),
          image: UIImage(systemName: "sparkles")
        ) { [weak self] _ in
          self?.openFeedCopilot()
        }
        groups.append(UIMenu(options: .displayInline, children: [askAction]))
      }

      if let generator = self.metadata.generator, case .feed(let uri) = self.fetchType {
        groups.append(contentsOf: self.makeGeneratorOverflowMenuGroups(generator: generator, uri: uri))
      }

      return UIMenu(children: groups)
    }

    private func makeGeneratorOverflowMenuGroups(
      generator: AppBskyFeedDefs.GeneratorView,
      uri: ATProtocolURI
    ) -> [UIMenu] {
      var primaryActions: [UIAction] = []
      let likeAction = UIAction(
        title: self.metadata.likeMenuTitle,
        image: UIImage(systemName: self.metadata.isLiked ? "heart.fill" : "heart"),
        attributes: self.metadata.isLiking ? [.disabled] : []
      ) { [weak self] _ in
        guard let self, !self.isTornDown else { return }
        self.likeTask?.cancel()
        self.likeTask = Task { @MainActor [weak self] in
          guard let self, !self.isTornDown else { return }
          await self.metadata.toggleLike(uri: uri, appState: self.appState, logger: Self.logger)
        }
      }
      primaryActions.append(likeAction)

      if self.metadata.displayedLikeCount > 0 {
        let likedByAction = UIAction(
          title: String(localized: "Liked By", comment: "Menu action to view accounts who liked this feed."),
          image: UIImage(systemName: "person.2")
        ) { [weak self] _ in
          self?.pathBinding.wrappedValue.append(NavigationDestination.postLikes(generator.uri.uriString()))
        }
        primaryActions.append(likedByAction)
      }

      if let shareURL = self.metadata.shareURL {
        let shareAction = UIAction(
          title: String(localized: "Share Feed", comment: "Menu action to share a link to this feed."),
          image: UIImage(systemName: "square.and.arrow.up")
        ) { [weak self] _ in
          self?.presentShareSheet(url: shareURL)
        }
        primaryActions.append(shareAction)
      }

      let reportAction = UIAction(
        title: String(localized: "Report Feed", comment: "Destructive menu action to report a custom feed."),
        image: UIImage(systemName: "exclamationmark.circle"),
        attributes: .destructive
      ) { [weak self] _ in
        PlatformHaptics.light()
        self?.presentFeedReportSheet()
      }
      return [
        UIMenu(options: .displayInline, children: primaryActions),
        UIMenu(options: .displayInline, children: [reportAction])
      ]
    }

    private func makeQuickFilterHostBarButtonItem() -> UIBarButtonItem {
      if let existing = self.quickFilterToolbarHost {
        let size = existing.sizeThatFits(in: CGSize(width: 120, height: ControlHeight.minHitTarget))
        existing.view.frame = CGRect(origin: .zero, size: size)
        return UIBarButtonItem(customView: existing.view)
      }
      let view = HomeQuickFilterToolbarButton { [weak self] in
        self?.presentQuickFilterSheet()
      }
      let host = self.makeToolbarHostingController(rootView: view)
      self.quickFilterToolbarHost = host
      return UIBarButtonItem(customView: host.view)
    }

    private func makeSettingsAvatarBarButtonItem() -> UIBarButtonItem {
      if let existing = self.settingsAvatarToolbarHost {
        let size = existing.sizeThatFits(in: CGSize(width: 120, height: ControlHeight.minHitTarget))
        existing.view.frame = CGRect(origin: .zero, size: size)
        return UIBarButtonItem(customView: existing.view)
      }
      let view = SettingsAvatarToolbarButton { [weak self] in
        self?.sceneContext.presentSettings(.home)
      }
      let host = self.makeToolbarHostingController(rootView: view)
      self.settingsAvatarToolbarHost = host
      return UIBarButtonItem(customView: host.view)
    }

    private func makeToolbarHostingController<Content: View>(
      rootView: Content,
      maxWidth: CGFloat = 120
    ) -> UIHostingController<CatbirdLeafRootView<Content>> {
      let leaf = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: rootView
      )
      let host = UIHostingController(rootView: leaf)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.backgroundColor = .clear
      let size = host.sizeThatFits(in: CGSize(width: maxWidth, height: ControlHeight.minHitTarget))
      host.view.frame = CGRect(origin: .zero, size: size)
      return host
    }
  }
#endif
