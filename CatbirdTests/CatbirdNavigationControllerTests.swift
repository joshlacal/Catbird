#if os(iOS)
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("CatbirdNavigationController", .serialized)
  @MainActor
  struct CatbirdNavigationControllerTests {
    @Test func applyRoutesPreservesLongestCommonPrefixObjectIdentity() {
      let root = UIViewController()
      var routeChangeCallbacks: [[CatbirdRoute]] = []
      var createdControllers: [CatbirdRoute: UIViewController] = [:]

      let nav = CatbirdNavigationController(
        rootViewController: root,
        makeViewController: { route in
          let controller = UIViewController()
          createdControllers[route] = controller
          return controller
        },
        onRoutesChanged: { updated in
          routeChangeCallbacks.append(updated)
        }
      )

      let route1 = CatbirdRoute.destination(.profile("did:plc:alice"))
      let route2 = CatbirdRoute.destination(.bookmarks)
      let route3 = CatbirdRoute.destination(.hashtag("swift"))

      nav.apply(routes: [route1, route2], animated: false)
      #expect(nav.renderedRoutes == [route1, route2])
      #expect(nav.viewControllers.count == 3)
      let vc1 = nav.viewControllers[1]
      let vc2 = nav.viewControllers[2]

      // Push a third route: vc1 and vc2 must keep exact object identity.
      nav.apply(routes: [route1, route2, route3], animated: false)
      #expect(nav.viewControllers.count == 4)
      #expect(nav.viewControllers[0] === root)
      #expect(nav.viewControllers[1] === vc1)
      #expect(nav.viewControllers[2] === vc2)

      // Pop one level programmatically: vc1 and vc2 still keep exact object identity.
      nav.apply(routes: [route1, route2], animated: false)
      #expect(nav.viewControllers.count == 3)
      #expect(nav.viewControllers[1] === vc1)
      #expect(nav.viewControllers[2] === vc2)

      // Replace tail ([route1, route2] -> [route1, route3]): vc1 stays identical, tail is replaced.
      nav.apply(routes: [route1, route3], animated: false)
      #expect(nav.viewControllers.count == 3)
      #expect(nav.viewControllers[1] === vc1)
      #expect(nav.viewControllers[2] !== vc2)
      #expect(nav.viewControllers[2] === createdControllers[route3])

      // Re-entrancy guard: zero redundant onRoutesChanged callbacks from programmatic mutations.
      #expect(routeChangeCallbacks.isEmpty)
    }

    @Test func userPopSynchronizesRenderedRoutesAndInvokesCallback() {
      let root = UIViewController()
      var routeChangeCallbacks: [[CatbirdRoute]] = []

      let nav = CatbirdNavigationController(
        rootViewController: root,
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { updated in
          routeChangeCallbacks.append(updated)
        }
      )

      let route1 = CatbirdRoute.destination(.profile("did:plc:alice"))
      let route2 = CatbirdRoute.destination(.bookmarks)
      nav.apply(routes: [route1, route2], animated: false)
      #expect(routeChangeCallbacks.isEmpty)

      // Simulate user popping one controller and UIKit notifying didShow.
      let popped = nav.popViewController(animated: false)
      #expect(popped != nil)
      if let top = nav.topViewController {
        nav.navigationController(nav, didShow: top, animated: false)
      }

      #expect(nav.renderedRoutes == [route1])
      #expect(routeChangeCallbacks == [[route1]])
    }

    @Test func cancelledInteractivePopDoesNotTrimRoutesAndDetachInstallPreservesIdentity() {
      let root = UIViewController()
      var routeChangeCallbacks: [[CatbirdRoute]] = []

      let nav = CatbirdNavigationController(
        rootViewController: root,
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { updated in
          routeChangeCallbacks.append(updated)
        }
      )

      let route1 = CatbirdRoute.destination(.profile("did:plc:alice"))
      let route2 = CatbirdRoute.destination(.bookmarks)
      nav.apply(routes: [route1, route2], animated: false)
      let vc1 = nav.viewControllers[1]
      let vc2 = nav.viewControllers[2]

      // Review Focus #1: Simulate a cancelled interactive pop where UIKit reports didShow
      // on the original top VC with all 2 pushed VCs still on the stack.
      nav.navigationController(nav, didShow: vc2, animated: true)
      #expect(nav.renderedRoutes == [route1, route2])
      #expect(routeChangeCallbacks.isEmpty)

      // Detach pushed stack and install onto a second navigation controller preserving identity.
      let detached = nav.detachPushedStack()
      #expect(detached.routes == [route1, route2])
      #expect(detached.controllers.count == 2)
      #expect(detached.controllers[0] === vc1)
      #expect(detached.controllers[1] === vc2)
      #expect(nav.renderedRoutes.isEmpty)
      #expect(nav.viewControllers == [root])
      #expect(routeChangeCallbacks.isEmpty)

      let destinationRoot = UIViewController()
      let destinationNav = CatbirdNavigationController(
        rootViewController: destinationRoot,
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in Issue.record("installPushedStack must not invoke onRoutesChanged") }
      )
      destinationNav.installPushedStack(
        routes: detached.routes,
        controllers: detached.controllers,
        animated: false
      )
      #expect(destinationNav.renderedRoutes == [route1, route2])
      #expect(destinationNav.viewControllers == [destinationRoot, vc1, vc2])
    }
  }
#endif
