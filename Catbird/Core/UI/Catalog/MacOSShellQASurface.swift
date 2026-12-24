//
//  MacOSShellQASurface.swift
//  Catbird
//
//  DEBUG-only offline macOS visual QA host rendering the real `MacOSMainView`
//  (unified sidebar, profile masthead, toolbar, theme surfaces, and detail router)
//  against `CatbirdCatalogEnvironment` with zero live auth or network calls.
//

#if DEBUG && os(macOS)
  import Petrel
  import SwiftData
  import SwiftUI

  enum MacOSShellQAActivation {
    static var isEnabled: Bool {
      let args = ProcessInfo.processInfo.arguments
      return args.contains("-CatbirdMacShellQA") || args.contains("--macos-shell-qa")
    }
  }

  @MainActor
  struct MacOSShellQAWindowLease {
    let session: CatbirdCatalogSession
    let sceneContext: SceneNavigationContext
    let isPrimaryWindow: Bool
  }

  /// Shares one offline `AppState` and `ModelContainer` across every open `--macos-shell-qa`
  /// window while giving each window its own `SceneNavigationContext` (`sceneID`, `FeedViewportStore`,
  /// and `AppNavigationManager`). Prevents `Cmd+N` from evicting Window 1's `FeedStateManager` or
  /// uninstalling `OfflineFixtureURLProtocol` while another QA window is still open.
  @MainActor
  final class MacOSShellQASharedSessionStore {
    static let shared = MacOSShellQASharedSessionStore()

    private var sharedSession: CatbirdCatalogSession?
    private var bootstrapTask: Task<CatbirdCatalogSession, Error>?
    private var activeSceneIDs: Set<UUID> = []
    private var hasClaimedPrimaryWindow = false

    var activeWindowCount: Int { activeSceneIDs.count }
    var hasSharedSession: Bool { sharedSession != nil }

    func acquireWindowLease(
      for config: CatbirdCatalogLaunchConfig,
      configureSession: @MainActor @escaping (CatbirdCatalogSession) async throws -> Void =
        MacOSShellQASharedSessionStore.installStandardPreviewSetup
    ) async throws -> MacOSShellQAWindowLease {
      let session = try await resolveSession(for: config, configureSession: configureSession)
      let sceneContext = SceneNavigationContext(appState: session.appState, sceneID: UUID())
      activeSceneIDs.insert(sceneContext.sceneID)
      let isPrimary = !hasClaimedPrimaryWindow
      hasClaimedPrimaryWindow = true
      return MacOSShellQAWindowLease(
        session: session,
        sceneContext: sceneContext,
        isPrimaryWindow: isPrimary
      )
    }

    func releaseWindowLease(_ lease: MacOSShellQAWindowLease) {
      guard activeSceneIDs.remove(lease.sceneContext.sceneID) != nil else { return }
      lease.sceneContext.invalidate()
      guard activeSceneIDs.isEmpty, bootstrapTask == nil else { return }
      hasClaimedPrimaryWindow = false
      if sharedSession === lease.session {
        sharedSession = nil
        lease.session.cleanup()
      }
    }

    private func resolveSession(
      for config: CatbirdCatalogLaunchConfig,
      configureSession: @MainActor @escaping (CatbirdCatalogSession) async throws -> Void
    ) async throws -> CatbirdCatalogSession {
      if let sharedSession {
        return sharedSession
      }
      if let bootstrapTask {
        return try await bootstrapTask.value
      }
      let task = Task<CatbirdCatalogSession, Error> { @MainActor in
        let created = try await CatbirdCatalogEnvironment.makeSession(for: config, strictOffline: true)
        do {
          try await configureSession(created)
          return created
        } catch {
          created.cleanup()
          throw error
        }
      }
      bootstrapTask = task
      do {
        let created = try await task.value
        sharedSession = created
        bootstrapTask = nil
        return created
      } catch {
        bootstrapTask = nil
        throw error
      }
    }

    /// The shared preview corpus predates grouped notifications. Use its actors and
    /// posts without opting out of the default experience or touching account preferences.
    static func installNotificationPreview(viewer: String) throws {
      typealias API = AppBskyNotificationGetGroupedNotifications
      guard let entries = PreviewFixtures.timeline?.feed,
        let event = entries.first(where: { $0.post.author.did.didString() != viewer })?.post,
        let post = entries.first(where: { $0.post.author.did.didString() == viewer })?.post
      else { throw CocoaError(.fileReadCorruptFile) }
      let actor = event.author
      let page = API.Output(
        groups: [
          .init(
            id: "qa-like", isRead: false, indexedAt: event.indexedAt, count: 1,
            kind: .appBskyNotificationGetGroupedNotificationsLikeGroup(
              .init(post: post.uri, items: [.init(actor: actor.did)]))),
          .init(
            id: "qa-follow", isRead: true, indexedAt: event.indexedAt, count: 1,
            kind: .appBskyNotificationGetGroupedNotificationsFollowGroup(.init(items: [.init(actor: actor.did)])))
        ],
        relatedViews: [.appBskyActorDefsProfileViewBasic(actor), .appBskyFeedDefsPostView(post)]
      )
      OfflineFixtureURLProtocol.setResponse(
        try JSONEncoder().encode(page), forXRPCMethod: "app.bsky.notification.getGroupedNotifications"
      )
    }

    static func installStandardPreviewSetup(for session: CatbirdCatalogSession) async throws {
      // The sidebar can open Notifications from any initial destination.
      try installNotificationPreview(viewer: session.appState.userDID)
      try await MacOSFeedFixture.seedIfRequested(in: session.appState)
    }
  }

  @MainActor
  struct MacOSShellQAHost: View {
    @State private var config = CatbirdCatalogLaunchConfig.fromProcessArguments()
    @State private var lease: MacOSShellQAWindowLease?
    @State private var failureMessage: String?

    private var showsSettingsSurface: Bool {
      ProcessInfo.processInfo.arguments.contains("--macos-shell-tab=settings")
    }

    private var initialSelection: SidebarItem {
      let args = ProcessInfo.processInfo.arguments
      if let arg = args.first(where: { $0.hasPrefix("--macos-shell-tab=") }) {
        let value = String(arg.dropFirst("--macos-shell-tab=".count)).lowercased()
        switch value {
        case "chat": return .chat
        case "search": return .search
        case "notifications": return .notifications
        case "profile": return .profile
        case "bookmarks": return .bookmarks
        default: return .feed(.timeline)
        }
      }
      return .feed(.timeline)
    }

    var body: some View {
      Group {
        if let lease {
          Group {
            if showsSettingsSurface {
              MacOSSettingsView()
            } else {
              MacOSMainView(initialSelection: initialSelection)
                .task {
                  if lease.isPrimaryWindow {
                    await MacOSFeedScrollSample().runIfRequested()
                  }
                }
            }
          }
          .environment(lease.session.appState)
          .environment(lease.sceneContext)
          .environment(AppStateManager.shared)
          .modelContainer(lease.session.modelContainer)
          .applyAppStateEnvironment(lease.session.appState)
          .applyTheme(lease.session.appState.themeManager)
          .fontManager(lease.session.appState.fontManager)
          .toastContainer(using: lease.session.appState.toastManager)
          .environment(\.isPreviewMode, true)
          .environment(\.previewNetworkMode, .mock)
          .environment(\.dynamicTypeSize, config.dynamicType)
          .environment(\.layoutDirection, config.layoutDirection)
          .preferredColorScheme(config.preferredColorScheme)
        } else if let failureMessage {
          ContentUnavailableView {
            Label("macOS QA Host Failed", systemImage: "exclamationmark.triangle")
          } description: {
            Text(verbatim: failureMessage)
          }
        } else {
          ProgressView("Preparing macOS Shell QA…")
        }
      }
      .task {
        await bootstrapIfNeeded()
      }
      .onDisappear {
        if let currentLease = lease {
          lease = nil
          MacOSShellQASharedSessionStore.shared.releaseWindowLease(currentLease)
        }
      }
    }

    private func bootstrapIfNeeded() async {
      guard lease == nil else { return }
      do {
        lease = try await MacOSShellQASharedSessionStore.shared.acquireWindowLease(for: config)
      } catch {
        failureMessage = error.localizedDescription
      }
    }
  }

  /// Offline Settings window host for `--macos-shell-qa` so `Cmd+,` and the sidebar Settings
  /// action open the real `MacOSSettingsView` against the shared QA session.
  @MainActor
  struct MacOSShellQASettingsHost: View {
    @State private var config = CatbirdCatalogLaunchConfig.fromProcessArguments()
    @State private var lease: MacOSShellQAWindowLease?
    @State private var failureMessage: String?

    var body: some View {
      Group {
        if let lease {
          MacOSSettingsView()
            .environment(lease.session.appState)
            .environment(lease.sceneContext)
            .environment(AppStateManager.shared)
            .modelContainer(lease.session.modelContainer)
            .applyAppStateEnvironment(lease.session.appState)
            .applyTheme(lease.session.appState.themeManager)
            .fontManager(lease.session.appState.fontManager)
            .toastContainer(using: lease.session.appState.toastManager)
            .macOSThemedWindowSurface()
            .environment(\.isPreviewMode, true)
            .environment(\.previewNetworkMode, .mock)
            .environment(\.dynamicTypeSize, config.dynamicType)
            .environment(\.layoutDirection, config.layoutDirection)
            .preferredColorScheme(config.preferredColorScheme)
        } else if let failureMessage {
          ContentUnavailableView {
            Label("macOS QA Settings Failed", systemImage: "exclamationmark.triangle")
          } description: {
            Text(verbatim: failureMessage)
          }
        } else {
          ProgressView("Preparing macOS Settings QA…")
        }
      }
      .task {
        await bootstrapIfNeeded()
      }
      .onDisappear {
        if let currentLease = lease {
          lease = nil
          MacOSShellQASharedSessionStore.shared.releaseWindowLease(currentLease)
        }
      }
    }

    private func bootstrapIfNeeded() async {
      guard lease == nil else { return }
      do {
        lease = try await MacOSShellQASharedSessionStore.shared.acquireWindowLease(for: config)
      } catch {
        failureMessage = error.localizedDescription
      }
    }
  }
#endif
