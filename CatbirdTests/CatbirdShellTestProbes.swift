#if os(iOS)
  import SwiftUI
  import UIKit
  @testable import Catbird

  @MainActor
  final class ScenePhaseProbeBox {
    var lastPhase: ScenePhase?
  }

  struct ScenePhaseProbeView: View {
    @Environment(\.scenePhase) private var scenePhase
    let box: ScenePhaseProbeBox

    var body: some View {
      Color.clear
        .frame(width: 44, height: 44)
        .onAppear { self.box.lastPhase = self.scenePhase }
        .onChange(of: self.scenePhase) { _, phase in self.box.lastPhase = phase }
    }
  }

  @MainActor
  final class ScrollProbeViewController: UIViewController {
    let scrollView = UIScrollView()

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.addSubview(self.scrollView)
      self.setContentScrollView(self.scrollView, for: .all)
    }
  }

  @MainActor
  final class ShellChildProbeViewController: UIViewController, CatbirdShellChildController {
    let scrollView = UIScrollView()
    let probeTitleView = UIView()
    let probeSearchController = UISearchController()
    var didConfigureShellNavItem = false

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.addSubview(self.scrollView)
      self.navigationItem.title = "Child Initial Title"
      self.navigationItem.largeTitleDisplayMode = .never
      self.navigationItem.titleView = self.probeTitleView
      self.navigationItem.titleMenuProvider = { _ in UIMenu(children: []) }
      self.navigationItem.leftBarButtonItems = [UIBarButtonItem(systemItem: .close)]
      self.navigationItem.rightBarButtonItems = [UIBarButtonItem(systemItem: .done)]
      self.navigationItem.searchController = self.probeSearchController
      self.navigationItem.hidesSearchBarWhenScrolling = false
      self.navigationItem.preferredSearchBarPlacement = .stacked
      self.navigationItem.backAction = UIAction(title: "Back Probe") { _ in }
      self.navigationItem.style = .browser
      self.setShellContentScrollView(self.scrollView, for: .all)
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      self.didConfigureShellNavItem = true
      navigationItem.title = "Shell Child Title"
    }
  }

  /// Stands in for a UIKit page that embeds a SwiftUI page with a toolbar.
  @MainActor
  final class HostedToolbarProbeViewController: UIViewController, CatbirdShellChildController {
    let hostedItem = UINavigationItem(title: "Hosted Title")
    var hostedToolbarItem: UINavigationItem? { self.hostedItem }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = "Page Title"
    }
  }
#endif
