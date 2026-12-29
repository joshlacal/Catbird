//
//  LaneBPinnedDetailPaneTests.swift
//  CatbirdTests
//
//  Unit tests for Lane B2 — 1-Tap Pinned Detail Pane (>= 800pt split, < 800pt memory preservation).
//

import CoreGraphics
import Foundation
import Petrel
import SwiftUI
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@Suite("Lane B2 — Pinned Detail Pane")
@MainActor
struct LaneBPinnedDetailPaneTests {
  private static func postRoute(_ rkey: String) -> CatbirdRoute {
    // swiftlint:disable:next force_try
    let uri = try! ATProtocolURI(uriString: "at://did:plc:lanebpin/app.bsky.feed.post/\(rkey)")
    return .destination(.post(uri))
  }

  @Test("Width >= 800pt enables split; width < 800pt preserves pinned state in memory and restores on re-expand")
  func pinnedPaneWidthLifecyclePreservesStateInMemory() {
    let state = PinnedDetailPaneState()
    let threadRoute = Self.postRoute("pinned-1")
    let nestedRoute = CatbirdRoute.destination(.profile("did:plc:nested"))

    state.updateGeometry(width: 799, isRegularHorizontalSizeClass: true)
    #expect(!state.canSplitForCurrentWidth)
    #expect(!state.togglePin(currentDetailRoutes: [threadRoute], authorHandle: "alice.bsky.social"))
    #expect(!state.isPinned)

    state.updateGeometry(width: 800, isRegularHorizontalSizeClass: true)
    #expect(state.canSplitForCurrentWidth)
    #expect(state.togglePin(currentDetailRoutes: [threadRoute], authorHandle: "@alice.bsky.social"))
    #expect(state.isPinned && state.isShowingPinnedSplit && !state.isCollapsedBelowThreshold)
    #expect(state.pinnedRoutes == [threadRoute] && state.pinnedAuthorHandle == "alice.bsky.social")

    state.pinnedSubstackPathBinding.wrappedValue = CatbirdNavigationPath([nestedRoute])
    #expect(state.pinnedRoutes == [threadRoute, nestedRoute])

    // Stage Manager / narrow window (< 800pt): collapses to single column while preserving stack in memory.
    state.updateGeometry(width: 640, isRegularHorizontalSizeClass: true)
    #expect(state.isPinned && !state.isShowingPinnedSplit && state.isCollapsedBelowThreshold)
    #expect(state.pinnedRoutes == [threadRoute, nestedRoute])

    // Re-expanding to >= 800pt restores the pinned split with preserved stack.
    state.updateGeometry(width: 1024, isRegularHorizontalSizeClass: true)
    #expect(state.isPinned && state.isShowingPinnedSplit && !state.isCollapsedBelowThreshold)
    #expect(state.pinnedRoutes == [threadRoute, nestedRoute])

    #expect(state.popPinnedSubstack())
    #expect(state.pinnedRoutes == [threadRoute])
    #expect(!state.popPinnedSubstack())
    state.unpin()
    #expect(!state.isPinned && !state.isShowingPinnedSplit && state.pinnedRoutes.isEmpty)
  }

  #if os(iOS)
    @Test("UIKit split controller isolates primary vs pinned stacks and collapses/restores across 800pt")
    func adaptiveSplitControllerPinRoutingAndCollapseRestore() {
      let dockedState = DockedThreadState()
      let primaryRoot = UIViewController()
      var reportedPrimaryRoutes: [[CatbirdRoute]] = []

      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: primaryRoot,
        dockedThreadState: dockedState,
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { reportedPrimaryRoutes.append($0) }
      )
      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
      split.view.layoutIfNeeded()

      let pinnedThread = Self.postRoute("thread-a")
      let pinnedLink = CatbirdRoute.destination(.profile("did:plc:inside-pinned"))
      let primaryPost = Self.postRoute("thread-b")

      split.navigateFromPrimary(pinnedThread, animated: false)
      #expect(split.pinCurrentDetail(animated: false))
      #expect(split.isDetailPanePinned && split.showsDetailPane)
      #expect(split.primaryNavigationController.viewControllers == [primaryRoot])

      // Tapping a new post in primary pushes locally in primary stack without clobbering pinned pane.
      split.navigateFromPrimary(primaryPost, animated: false)
      #expect(split.primaryNavigationController.renderedRoutes == [primaryPost])
      #expect(split.detailNavigationController?.renderedRoutes == [pinnedThread])
      #expect(reportedPrimaryRoutes.last == [primaryPost])

      // Tapping links inside the pinned pane pushes onto the pinned column's stack.
      split.navigateInDetail(pinnedLink, animated: false)
      #expect(split.detailNavigationController?.renderedRoutes == [pinnedThread, pinnedLink])
      #expect(split.primaryNavigationController.renderedRoutes == [primaryPost])

      // Dropping below 800pt preserves pinned stack, collapses to single column, and offers docked pill.
      split.view.frame = CGRect(x: 0, y: 0, width: 680, height: 768)
      split.view.layoutIfNeeded()
      #expect(!split.isSplitActive && !split.showsDetailPane && split.isDetailPanePinned)
      #expect(split.pinnedDetailState.isCollapsedBelowThreshold)
      #expect(dockedState.isDocked && dockedState.descriptor?.isFromCollapsedPinnedPane == true)

      // Re-expanding >= 800pt restores pinned column and clears the automatic collapsed fallback pill.
      split.view.frame = CGRect(x: 0, y: 0, width: 920, height: 768)
      split.view.layoutIfNeeded()
      #expect(split.isSplitActive && split.showsDetailPane && split.isDetailPanePinned)
      #expect(split.detailNavigationController?.renderedRoutes == [pinnedThread, pinnedLink])
      #expect(!dockedState.isDocked)
    }
  #endif
}
