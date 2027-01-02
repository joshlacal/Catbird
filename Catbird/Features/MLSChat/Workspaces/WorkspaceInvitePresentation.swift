import SwiftUI

/// Presents the join screen, filled in from a workspace invite link. Opening a link never joins:
/// the person still confirms with the sheet's Join button.
struct WorkspaceInvitePresentation: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @State private var request: Request?

  private struct Request: Identifiable {
    let id = UUID()
    let identifier: String
  }

  func body(content: Content) -> some View {
    content
      .onChange(of: sceneContext.navigationManager.pendingWorkspaceInvite, initial: true) { _, identifier in
        guard let identifier else { return }
        sceneContext.navigationManager.pendingWorkspaceInvite = nil
        request = Request(identifier: identifier)
      }
      .sheet(item: $request) { request in
        PlatformAgeProtectedContent(operation: .directMessaging) {
          WorkspaceCreateJoinSheet(
            store: appState.workspaceStore,
            initialTab: .join,
            initialIdentifier: request.identifier
          )
        }
        .environment(appState)
        .applyTheme(appState.themeManager, appSettings: appState.appSettings)
        .fontManager(appState.fontManager)
        .modifier(WorkspaceInviteSheetFrame())
      }
  }
}

private struct WorkspaceInviteSheetFrame: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 480, minHeight: 560)
    #else
      content
    #endif
  }
}
