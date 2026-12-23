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

  @MainActor
  struct MacOSShellQAHost: View {
    @State private var config = CatbirdCatalogLaunchConfig.fromProcessArguments()
    @State private var session: CatbirdCatalogSession?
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
        if let session {
          Group {
            if showsSettingsSurface {
              MacOSSettingsView()
            } else {
              MacOSMainView(initialSelection: initialSelection)
                .task { await MacOSFeedScrollSample().runIfRequested() }
            }
          }
          .environment(session.appState)
          .environment(session.sceneContext)
          .environment(AppStateManager.shared)
          .modelContainer(session.modelContainer)
          .applyAppStateEnvironment(session.appState)
          .applyTheme(session.appState.themeManager)
          .fontManager(session.appState.fontManager)
          .toastContainer(using: session.appState.toastManager)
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
        session?.cleanup()
      }
    }

    /// The shared preview corpus predates grouped notifications. Use its actors and
    /// posts without opting out of the default experience or touching account preferences.
    private func installNotificationPreview(viewer: String) throws {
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

    private func bootstrapIfNeeded() async {
      guard session == nil else { return }
      do {
        let created = try await CatbirdCatalogEnvironment.makeSession(for: config, strictOffline: true)
        do {
          // The sidebar can open Notifications from any initial destination.
          try installNotificationPreview(viewer: created.appState.userDID)
          try await MacOSFeedFixture.seedIfRequested(in: created.appState)
          session = created
        } catch {
          created.cleanup()
          throw error
        }
      } catch {
        failureMessage = error.localizedDescription
      }
    }
  }
#endif
