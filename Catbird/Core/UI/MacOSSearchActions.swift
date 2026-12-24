#if os(macOS)
  import SwiftUI

  enum MacOSSearchCommand {
    case focus
    case refresh
  }

  extension EnvironmentValues {
    @Entry var macOSSearchCommand: Binding<MacOSSearchCommand?>?
  }

  /// Route Find into the native toolbar field without discarding the current query or search scope.
  struct MacOSSearchActions: ViewModifier {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var scene
    @Environment(\.displayScale) private var displayScale
    @Environment(\.macOSSearchCommand) private var request
    let viewModel: RefinedSearchViewModel
    let focus: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
      content
        .modifier(
          CatbirdRouteDestinationModifier(appState: appState, path: scene.navigationManager.pathBinding(for: 1))
        )
        .onChange(of: request?.wrappedValue, initial: true) { _, command in
          guard let command else { return }
          request?.wrappedValue = nil
          switch command {
          case .focus:
            focus.wrappedValue = true
          case .refresh:
            guard !scene.navigationManager.hasItems(in: 1), let client = appState.atProtoClient else { return }
            Task { await viewModel.refreshSearch(client: client, displayScale: displayScale) }
          }
        }
    }
  }
#endif
