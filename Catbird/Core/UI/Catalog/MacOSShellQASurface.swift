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

  private func bootstrapIfNeeded() async {
    guard session == nil else { return }
    do {
      let created = try await CatbirdCatalogEnvironment.makeSession(for: config, strictOffline: true)
      if let bot = PreviewFixtures.profileBot {
        AppStateManager.shared.authentication.cacheProfileData(
          for: created.appState.userDID,
          handle: bot.handle.description,
          displayName: bot.displayName,
          avatarURL: bot.finalAvatarURL()
        )
      }
      session = created
    } catch {
      failureMessage = error.localizedDescription
    }
  }
}
#endif
