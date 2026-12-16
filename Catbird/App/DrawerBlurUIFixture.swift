#if DEBUG && os(iOS)
  import SwiftUI
  import UIKit

  /// Launch with --scene-runtime-ui-fixture --drawer-blur-ui-fixture. Only the
  /// timeline and feed list are synthetic. The overlay and transitions are real.
  struct DrawerBlurUIFixture: UIViewControllerRepresentable {
    let account: AppState
    let scene: SceneNavigationContext

    @MainActor
    final class Coordinator {
      var playback: Task<Void, Never>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
      let host = UIHostingController(rootView: Timeline())
      let drawer = CatbirdSideDrawerController(
        appState: account, appStateManager: .isolatedForTesting(), sceneContext: scene,
        shellEnvironment: CatbirdShellEnvironment(), drawerDefaults: nil
      )
      let feeds = UIHostingController(rootView: FeedList())
      feeds.view.backgroundColor = .clear
      drawer.drawerNavigationController.replaceRootViewController(feeds)
      host.addChild(drawer)
      drawer.view.frame = host.view.bounds
      drawer.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      host.view.addSubview(drawer.view)
      drawer.didMove(toParent: host)
      drawer.attachPanGesture(to: host.view)
      context.coordinator.playback = Task { @MainActor [weak drawer] in
        for delay in [2000, 2000, 1500, 2000, 80] {
          do {
            try await Task.sleep(for: .milliseconds(delay))
          } catch {
            return
          }
          guard let drawer else { return }
          drawer.setOpen(!drawer.isOpen, animated: true)
        }
      }
      return host
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
      coordinator.playback?.cancel()
    }

    private struct Timeline: View {
      @Environment(\.catbirdTheme) private var theme

      var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
          ForEach(0..<8, id: \.self) { _ in
            Text(verbatim: "The coast in winter").appFont(AppTextRole.title2)
            Text(verbatim: "A morning walk along the beach before sunrise.").appFont(AppTextRole.body)
            theme.accentChrome.frame(height: Space.xl)
          }
        }
        .padding(Space.screenMargin)
        .foregroundStyle(theme.text(.primary))
        .background(theme.surface(.canvas))
      }
    }

    private struct FeedList: View {
      var body: some View {
        VStack(alignment: .leading, spacing: Space.xxl) {
          Text(verbatim: "Feeds").appFont(AppTextRole.title1)
          ForEach(["Following", "Discover", "Art", "Photography", "Music", "News"], id: \.self) { name in
            Label(name, systemImage: "square.grid.2x2").appFont(AppTextRole.headline)
          }
        }
        .padding(Space.screenMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
  }
#endif
