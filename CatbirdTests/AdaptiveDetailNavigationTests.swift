#if os(iOS)
import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@Suite(.serialized)
@MainActor
struct AdaptiveDetailNavigationTests {
  // MARK: - AdaptiveDetailLayout

  @Test func narrowWidthsDoNotFitTwoPanes() {
    for width: CGFloat in [0, 320, 390, 430, 669, 799] {
      let layout = AdaptiveDetailLayout(width: width)
      #expect(!layout.fitsTwoPanes)
      #expect(layout.foldWidth == 0)
    }
  }

  @Test func wideWidthsSplitEquallyWithoutFold() {
    let exactThreshold = AdaptiveDetailLayout(width: 800)
    #expect(exactThreshold.fitsTwoPanes)
    #expect(exactThreshold.listWidth == 400)
    #expect(exactThreshold.foldWidth == 0)

    let oddWidth = AdaptiveDetailLayout(width: 867)
    #expect(oddWidth.fitsTwoPanes)
    #expect(oddWidth.listWidth == 433)
    #expect(oddWidth.foldWidth == 0)

    let ipadLandscape = AdaptiveDetailLayout(width: 1194)
    #expect(ipadLandscape.fitsTwoPanes)
    #expect(ipadLandscape.listWidth == 597)
    #expect(ipadLandscape.foldWidth == 0)
  }

  @Test func inactiveDivisionWithMarginsCollapsesToFoldCentreline() {
    // On a flat unfolded iPhone Duo, `reservedRegions(kind: .division, options: .includeInactive)`
    // reports `isActive == false` with a 41pt `frame` (including interactive margins) centred at
    // x = 475.5pt. The split must align to the centreline with a hairline (0pt fold gap).
    let flatDuoDivision = AdaptiveDetailDivision(
      frame: CGRect(x: 455, y: 0, width: 41, height: 669),
      isActive: false
    )
    let layout = AdaptiveDetailLayout(width: 867, division: flatDuoDivision)

    #expect(layout.fitsTwoPanes)
    #expect(layout.listWidth == 475)
    #expect(layout.foldWidth == 0)
  }

  @Test func activeDivisionReservesCurvedHingeWidth() {
    // When the iPhone Duo is partly folded, `isActive == true` and the full 41pt
    // division strip is reserved between the two panes.
    let bentDuoDivision = AdaptiveDetailDivision(
      frame: CGRect(x: 455, y: 0, width: 41, height: 669),
      isActive: true
    )
    let layout = AdaptiveDetailLayout(width: 867, division: bentDuoDivision)

    #expect(layout.fitsTwoPanes)
    #expect(layout.listWidth == 455)
    #expect(layout.foldWidth == 41)
  }

  @Test func flatCentredFoldOnHalfPointPreservesZeroFoldWidth() {
    let rawFlatFold = CGRect(x: 475.5, y: 0, width: 0, height: 669)
    let layout = AdaptiveDetailLayout(width: 867, fold: rawFlatFold)

    #expect(layout.fitsTwoPanes)
    #expect(layout.listWidth == 475)
    #expect(layout.foldWidth == 0)
  }

  @Test func partlyFoldedCentredHingeRoundsOutward() {
    let rawCurvedFold = CGRect(x: 468.2, y: 0, width: 14.6, height: 669)
    let layout = AdaptiveDetailLayout(width: 867, fold: rawCurvedFold)

    #expect(layout.fitsTwoPanes)
    #expect(layout.listWidth == 468)
    #expect(layout.foldWidth == 15)
  }

  @Test func offCentreVerticalFoldFallsBackToEqualSplit() {
    let leadingEdgeFold = CGRect(x: 200, y: 0, width: 12, height: 669)
    let trailingEdgeFold = CGRect(x: 680, y: 0, width: 12, height: 669)

    let leadingLayout = AdaptiveDetailLayout(width: 867, fold: leadingEdgeFold)
    #expect(leadingLayout.listWidth == 433)
    #expect(leadingLayout.foldWidth == 0)

    let trailingLayout = AdaptiveDetailLayout(width: 867, fold: trailingEdgeFold)
    #expect(trailingLayout.listWidth == 433)
    #expect(trailingLayout.foldWidth == 0)
  }

  @Test func horizontalFoldIsIgnored() {
    let flatHorizontal = AdaptiveDetailDivision(frame: CGRect(x: 0, y: 475.5, width: 867, height: 0), isActive: false)
    let curvedHorizontal = AdaptiveDetailDivision(frame: CGRect(x: 0, y: 470, width: 867, height: 14), isActive: true)

    #expect(AdaptiveDetailLayout.selectVerticalFold(from: [flatHorizontal, curvedHorizontal], containerWidth: 867) == nil)

    let layout = AdaptiveDetailLayout(width: 867, division: curvedHorizontal)
    #expect(layout.listWidth == 433)
    #expect(layout.foldWidth == 0)
  }

  @Test func selectVerticalFoldPrefersCentredDivision() {
    let offCentre = AdaptiveDetailDivision(frame: CGRect(x: 120, y: 0, width: 8, height: 669), isActive: true)
    let horizontal = AdaptiveDetailDivision(frame: CGRect(x: 0, y: 330, width: 867, height: 8), isActive: true)
    let centred = AdaptiveDetailDivision(frame: CGRect(x: 455, y: 0, width: 41, height: 669), isActive: false)

    let chosen = AdaptiveDetailLayout.selectVerticalFold(
      from: [offCentre, horizontal, centred],
      containerWidth: 867
    )

    #expect(chosen == CGRect(x: 475, y: 0, width: 0, height: 669))
  }

  @Test func nonFiniteAndBoundaryInputsStaySafe() {
    let nanLayout = AdaptiveDetailLayout(
      width: CGFloat.nan,
      fold: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 600)
    )
    #expect(!nanLayout.fitsTwoPanes)
    #expect(nanLayout.listWidth == 0)
    #expect(nanLayout.foldWidth == 0)

    let fullWidthFold = CGRect(x: 0, y: 0, width: 867, height: 900)
    let boundaryLayout = AdaptiveDetailLayout(width: 867, fold: fullWidthFold)
    #expect(boundaryLayout.listWidth == 433)
    #expect(boundaryLayout.foldWidth == 0)
  }

  // MARK: - AdaptiveDetailListPathRelay

  @Test func compactModeReadsAppendsAndClearsBackingPath() {
      var path = CatbirdNavigationPath()
    let backing = Binding(get: { path }, set: { path = $0 })
    let relay = AdaptiveDetailListPathRelay()
    let listPath = relay.update(splitsDetail: false, backing: backing)

    #expect(listPath.wrappedValue.isEmpty)

    listPath.wrappedValue.append(NavigationDestination.profile("did:plc:alice"))
    #expect(path.count == 1)
    #expect(listPath.wrappedValue.count == 1)

    listPath.wrappedValue.append(NavigationDestination.profile("did:plc:bob"))
    #expect(path.count == 2)

      listPath.wrappedValue = CatbirdNavigationPath()
    #expect(path.isEmpty)
  }

  @Test func splitModeReadsEmptyReplacesDetailAndIgnoresEmptyWrites() {
      var path = CatbirdNavigationPath()
    path.append(NavigationDestination.profile("did:plc:alice"))
    path.append(NavigationDestination.profile("did:plc:bob"))
    let backing = Binding(get: { path }, set: { path = $0 })
    let relay = AdaptiveDetailListPathRelay()
    let listPath = relay.update(splitsDetail: true, backing: backing)

    // Leading stack always stays at root while split.
    #expect(listPath.wrappedValue.isEmpty)

    // Spurious empty write (e.g. compact→split stack teardown) must not wipe detail.
      listPath.wrappedValue = CatbirdNavigationPath()
    #expect(path.count == 2)

    // Navigating from the leading pane replaces the entire detail stack.
    listPath.wrappedValue.append(NavigationDestination.profile("did:plc:charlie"))
    #expect(path.count == 1)
    #expect(listPath.wrappedValue.isEmpty)
  }

  @Test func preCapturedBindingFollowsCompactSplitCompactTransitions() {
      var path = CatbirdNavigationPath()
    let backing = Binding(get: { path }, set: { path = $0 })
    let relay = AdaptiveDetailListPathRelay()

    // Simulate a UIKit controller capturing `listPath` once while compact.
    let captured = relay.update(splitsDetail: false, backing: backing)

    captured.wrappedValue.append(NavigationDestination.profile("did:plc:first"))
    #expect(path.count == 1)
    #expect(captured.wrappedValue.count == 1)

    // Unfold to split mode without re-creating the captured binding.
    _ = relay.update(splitsDetail: true, backing: backing)
    #expect(captured.wrappedValue.isEmpty)
    #expect(path.count == 1)

    // Deep navigation inside the detail pane appends directly to the backing path.
    path.append(NavigationDestination.hashtag("duo"))
    #expect(path.count == 2)

    // A tap in the leading feed (via the pre-captured binding) replaces the detail stack.
    captured.wrappedValue.append(NavigationDestination.profile("did:plc:second"))
    #expect(path.count == 1)

    // Leading teardown writing empty while split leaves the detail intact.
      captured.wrappedValue = CatbirdNavigationPath()
    #expect(path.count == 1)

    // Fold back to compact: the pre-captured binding sees the active detail path again.
    _ = relay.update(splitsDetail: false, backing: backing)
    #expect(captured.wrappedValue.count == 1)

    // Popping in compact clears the backing path.
      captured.wrappedValue = CatbirdNavigationPath()
    #expect(path.isEmpty)
  }

  @Test func rebindingBackingPathRoutesCapturedRelayToNewPath() {
      var firstPath = CatbirdNavigationPath()
      var secondPath = CatbirdNavigationPath()
    let relay = AdaptiveDetailListPathRelay()
    let captured = relay.update(
      splitsDetail: true,
      backing: Binding(get: { firstPath }, set: { firstPath = $0 })
    )

    captured.wrappedValue.append(NavigationDestination.hashtag("first"))
    #expect(firstPath.count == 1)
    #expect(secondPath.isEmpty)

    _ = relay.update(
      splitsDetail: true,
      backing: Binding(get: { secondPath }, set: { secondPath = $0 })
    )
    captured.wrappedValue.append(NavigationDestination.hashtag("second"))
    #expect(firstPath.count == 1)
    #expect(secondPath.count == 1)
  }

  // MARK: - Container Integration

  @Test func adaptiveContainerPreservesPathAndPublishesRootEnvironmentAcrossSizeChanges() async throws {
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )

    let manager = AppNavigationManager()
    manager.navigate(to: .hashtag("catbird"), in: 0)

      var capturedEnvironmentPath: Binding<CatbirdNavigationPath>?
    let probe = AdaptiveNavigationTestHost(
      navigationManager: manager,
      onRootEnvironment: { envPath in capturedEnvironmentPath = envPath }
    )

    let controller = UIHostingController(rootView: probe)
    controller.traitOverrides.horizontalSizeClass = .compact
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    window.rootViewController = controller
    window.isHidden = false
    controller.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(100))

    #expect(manager.tabPaths[0]?.count == 1)
    #expect(capturedEnvironmentPath != nil)

    // Unfold to iPhone Duo landscape dimensions with regular horizontal size class.
    controller.traitOverrides.horizontalSizeClass = .regular
    window.frame = CGRect(x: 0, y: 0, width: 951, height: 669)
    controller.view.setNeedsLayout()
    controller.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(150))

    // Path must survive compact → split transition untouched.
    #expect(manager.tabPaths[0]?.count == 1)

    // Root environment path should behave in split mode: tapping a second item replaces.
    manager.navigate(to: .hashtag("nested"), in: 0)
    #expect(manager.tabPaths[0]?.count == 2)
    capturedEnvironmentPath?.wrappedValue.append(NavigationDestination.hashtag("replacement"))
    #expect(manager.tabPaths[0]?.count == 1)

    // Fold back to compact: path must survive split → compact transition untouched.
    controller.traitOverrides.horizontalSizeClass = .compact
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    controller.view.setNeedsLayout()
    controller.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(150))

    #expect(manager.tabPaths[0]?.count == 1)
  }
}

private struct AdaptiveNavigationTestHost: View {
  let navigationManager: AppNavigationManager
    let onRootEnvironment: (Binding<CatbirdNavigationPath>?) -> Void

  var body: some View {
    AdaptiveDetailNavigationStack(path: navigationManager.pathBinding(for: 0)) { _ in
      RootEnvironmentReader(onRead: onRootEnvironment)
    } destination: { destination, _ in
      Text(verbatim: String(describing: destination))
    }
  }
}

private struct RootEnvironmentReader: View {
  @Environment(\.tabRootNavigationPath) private var tabRootNavigationPath
    let onRead: (Binding<CatbirdNavigationPath>?) -> Void

  var body: some View {
    let _ = onRead(tabRootNavigationPath)
    Color.clear
  }
}
#endif
