#if os(iOS)
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("CatbirdAdaptiveSplitController", .serialized)
  @MainActor
  struct CatbirdAdaptiveSplitControllerTests {
    @Test func wideAdaptiveSplitsAt800AndTransfersControllersWithoutRecreation() {
      let primaryRoot = UIViewController()
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: primaryRoot,
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in }
      )

      // Start compact at 799pt: stays single-pane and pushes onto primaryNavigationController.
      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: 799, height: 900)
      split.view.layoutIfNeeded()
      #expect(!split.isSplitActive)
      #expect(!split.showsDetailPane)

      let route1 = CatbirdRoute.destination(.profile("did:plc:alice"))
      let route2 = CatbirdRoute.destination(.bookmarks)
      split.apply(routes: [route1, route2], animated: false)
      #expect(split.primaryNavigationController.viewControllers.count == 3)
      let vc1 = split.primaryNavigationController.viewControllers[1]
      let vc2 = split.primaryNavigationController.viewControllers[2]

      // Expand to 800pt regular: transfers VCs into detailNavigationController with identical identity.
      split.view.frame = CGRect(x: 0, y: 0, width: 800, height: 900)
      split.view.layoutIfNeeded()
      #expect(split.isSplitActive)
      #expect(split.showsDetailPane)
      #expect(split.primaryNavigationController.viewControllers == [primaryRoot])
      #expect(split.detailNavigationController?.viewControllers.count == 3)
      #expect(split.detailNavigationController?.viewControllers[1] === vc1)
      #expect(split.detailNavigationController?.viewControllers[2] === vc2)

      // Shrink back to 390pt compact: moves detail VCs back onto primaryNavigationController with identical identity.
      split.traitOverrides.horizontalSizeClass = .compact
      split.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      split.view.layoutIfNeeded()
      #expect(!split.isSplitActive)
      #expect(!split.showsDetailPane)
      #expect(split.primaryNavigationController.viewControllers == [primaryRoot, vc1, vc2])
    }

    @Test func wideAdaptiveFoldDivisionReserves24ptSeparatorAndSets400ptPrimaryWidth() {
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: UIViewController(),
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in }
      )
      split.testDivisionsOverride = [
        AdaptiveDetailDivision(frame: CGRect(x: 400, y: 0, width: 24, height: 900), isActive: true)
      ]

      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: 867, height: 900)
      split.apply(routes: [.destination(.bookmarks)], animated: false)
      split.view.layoutIfNeeded()

      #expect(split.showsDetailPane)
      #expect(split.currentPrimaryWidth == 400)
      #expect(split.currentSeparatorWidth == 24)
      #expect(split.primaryNavigationController.view.frame.width == 400)
      #expect(split.separatorView.frame.width == 24)
      #expect(split.detailNavigationController?.view.frame.minX == 424)
    }

    @Test func regularSplitActivatesAt768ClampsPrimaryWidthAndKeepsEmptyPlaceholderVisible() {
      let placeholder = UIViewController()
      let split = CatbirdAdaptiveSplitController(
        policy: .regularSplit(minPrimaryWidth: 320, idealPrimaryWidth: 360, maxPrimaryWidth: 400),
        primaryRootViewController: UIViewController(),
        detailPlaceholderViewController: placeholder,
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in }
      )

      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
      split.view.layoutIfNeeded()

      #expect(split.isSplitActive)
      #expect(split.showsDetailPane)
      #expect(split.currentPrimaryWidth == 320)
      #expect(split.detailNavigationController?.viewControllers == [placeholder])

      // Wide screen clamps primary column at 400pt.
      split.view.frame = CGRect(x: 0, y: 0, width: 1366, height: 1024)
      split.view.layoutIfNeeded()
      #expect(split.currentPrimaryWidth == 400)
    }

    @Test func primaryNavigationReplacesDetailStackWhileDetailNavigationAppends() {
      var reportedRoutes: [[CatbirdRoute]] = []
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: UIViewController(),
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { reportedRoutes.append($0) }
      )

      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
      split.view.layoutIfNeeded()

      let route1 = CatbirdRoute.destination(.profile("did:plc:alice"))
      let route2 = CatbirdRoute.destination(.bookmarks)
      let route3 = CatbirdRoute.destination(.hashtag("swift"))

      // Primary navigation starts detail stack at [route1].
      split.navigateFromPrimary(route1, animated: false)
      #expect(split.detailNavigationController?.renderedRoutes == [route1])

      // Detail navigation appends route2 -> [route1, route2].
      split.navigateInDetail(route2, animated: false)
      #expect(split.detailNavigationController?.renderedRoutes == [route1, route2])

      // Tapping a new item in primary replaces the entire detail stack -> [route3].
      split.navigateFromPrimary(route3, animated: false)
      #expect(split.detailNavigationController?.renderedRoutes == [route3])
      #expect(reportedRoutes.last == [route3])
    }
  }
#endif
