#if os(macOS)
  import SwiftUI

  struct MacOSDeepLinkHandlers: ViewModifier {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Binding var selectedItem: SidebarItem?

    func body(content: Content) -> some View {
      content
        .onChange(of: sceneContext.navigationManager.targetConversationId) { _, newValue in
          if newValue != nil {
            selectedItem = .chat
          }
        }
        .onChange(of: sceneContext.navigationManager.targetMLSConversationId) { _, newValue in
          if newValue != nil {
            selectedItem = .chat
          }
        }
    }
  }
#endif
