//
//  LaneBDockedThreadPillTests.swift
//  CatbirdTests
//
//  Unit tests for Lane B1 — Ephemeral Docked Thread Pill, draft coexistence, and gesture disambiguation.
//

import CoreGraphics
import Foundation
import Petrel
import SwiftUI
import Testing

@testable import Catbird

@Suite("Lane B1 — Ephemeral Docked Thread Pill")
@MainActor
struct LaneBDockedThreadPillTests {
  private static func postURI(_ rkey: String) -> ATProtocolURI {
    // swiftlint:disable:next force_try
    try! ATProtocolURI(uriString: "at://did:plc:lanebdock/app.bsky.feed.post/\(rkey)")
  }

  @Test("DockedThreadState maintains single ephemeral slot, restores cached ThreadManager once, and dismisses cleanly")
  func dockedThreadLifecycleAndSingleSlotReplacement() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:lanebdock", client: client)
    defer { appState.cleanup() }

    let state = DockedThreadState()
    let uri1 = Self.postURI("first")
    let uri2 = Self.postURI("second")
    let manager1 = ThreadManager(appState: appState)
    let manager2 = ThreadManager(appState: appState)

    state.dock(
      postURI: uri1,
      authorHandle: "@alice.bsky.social",
      sourceTabIndex: 0,
      threadManager: manager1,
      scrollState: DockedThreadScrollState(
        collapsedBranchIDs: ["branch-1"],
        hasLoadedHiddenReplies: true,
        isAutomatedFunnelRepliesExpanded: false,
        hasReachedTopOfThread: true
      )
    )
    #expect(state.isDocked)
    #expect(state.descriptor?.pillTitle == "Return to alice.bsky.social's thread")

    state.dock(postURI: uri2, authorHandle: "bob.bsky.social", sourceTabIndex: 2, threadManager: manager2)
    #expect(state.descriptor?.postURI == uri2)
    #expect(state.descriptor?.pillTitle == "Return to bob.bsky.social's thread")

    let restoredDescriptor = state.beginRestore()
    #expect(restoredDescriptor?.postURI == uri2 && !state.isDocked)
    #expect(state.consumeRestorePayload(for: uri1, visibilityContext: .public) == nil)

    let consumed = state.consumeRestorePayload(for: uri2, visibilityContext: .public)
    #expect(consumed?.threadManager === manager2)
    #expect(state.consumeRestorePayload(for: uri2, visibilityContext: .public) == nil)

    state.dock(postURI: uri1, authorHandle: "alice.bsky.social")
    state.dismiss()
    #expect(!state.isDocked && state.descriptor == nil)
  }

  @Test("FAB supports simultaneous coexistence of minimized composer draft and docked thread pill")
  func fabCoexistsWithMinimizedDraftAndDockedThread() {
    var restoreCount = 0
    var dismissCount = 0

    let coexistingFAB = FAB(
      composeAction: {},
      feedsAction: {},
      showFeedsButton: false,
      hasMinimizedComposer: true,
      newPostAction: {},
      showDraftsAction: {},
      takePhotoAction: {},
      recordVideoAction: {},
      dockedThreadTitle: "Return to alice.bsky.social's thread",
      restoreDockedThreadAction: { restoreCount += 1 },
      dismissDockedThreadAction: { dismissCount += 1 }
    )

    #expect(coexistingFAB.hasMinimizedComposer && coexistingFAB.showsDockedThreadPill)
    #expect(FAB.composeAccessibilityLabel(hasMinimizedComposer: true) == "Resume draft")

    coexistingFAB.restoreDockedThreadAction?()
    coexistingFAB.dismissDockedThreadAction?()
    #expect(restoreCount == 1 && dismissCount == 1)

    let draftOnlyFAB = FAB(
      composeAction: {},
      feedsAction: {},
      showFeedsButton: false,
      hasMinimizedComposer: true,
      newPostAction: {},
      showDraftsAction: {},
      takePhotoAction: {},
      recordVideoAction: {}
    )
    #expect(draftOnlyFAB.hasMinimizedComposer && !draftOnlyFAB.showsDockedThreadPill)
  }

  @Test("Pull-down-to-dock disambiguates vertical top pulls from interactive edge back-pop")
  func pullDownDockGestureDisambiguatesFromBackPop() {
    let leadingEdgeLTR = ThreadDockPanSample(
      locationX: 20, containerWidth: 390, isRTL: false,
      velocity: CGPoint(x: 0, y: 600), isAtTopOfScrollView: true, isInteractivePopActive: false
    )
    let leadingEdgeRTL = ThreadDockPanSample(
      locationX: 370, containerWidth: 390, isRTL: true,
      velocity: CGPoint(x: 0, y: 600), isAtTopOfScrollView: true, isInteractivePopActive: false
    )
    let activePop = ThreadDockPanSample(
      locationX: 180, containerWidth: 390, isRTL: false,
      velocity: CGPoint(x: 0, y: 600), isAtTopOfScrollView: true, isInteractivePopActive: true
    )
    let diagonal = ThreadDockPanSample(
      locationX: 180, containerWidth: 390, isRTL: false,
      velocity: CGPoint(x: 400, y: 400), isAtTopOfScrollView: true, isInteractivePopActive: false
    )
    let scrolledMidThread = ThreadDockPanSample(
      locationX: 180, containerWidth: 390, isRTL: false,
      velocity: CGPoint(x: 0, y: 600), isAtTopOfScrollView: false, isInteractivePopActive: false
    )
    let validVerticalPull = ThreadDockPanSample(
      locationX: 180, containerWidth: 390, isRTL: false,
      velocity: CGPoint(x: 30, y: 500), isAtTopOfScrollView: true, isInteractivePopActive: false
    )

    #expect(!ThreadDockGesturePolicy.shouldBeginVerticalDockPan(leadingEdgeLTR))
    #expect(!ThreadDockGesturePolicy.shouldBeginVerticalDockPan(leadingEdgeRTL))
    #expect(!ThreadDockGesturePolicy.shouldBeginVerticalDockPan(activePop))
    #expect(!ThreadDockGesturePolicy.shouldBeginVerticalDockPan(diagonal))
    #expect(!ThreadDockGesturePolicy.shouldBeginVerticalDockPan(scrolledMidThread))
    #expect(ThreadDockGesturePolicy.shouldBeginVerticalDockPan(validVerticalPull))

    #expect(!ThreadDockGesturePolicy.shouldCommitDock(pullDistance: 64, velocityY: 200))
    #expect(ThreadDockGesturePolicy.shouldCommitDock(pullDistance: 136, velocityY: 100))
    #expect(ThreadDockGesturePolicy.shouldCommitDock(pullDistance: 80, velocityY: 1000))
  }

  #if os(macOS)
    @Test("macOS DockedThreadScrollState round-trips row anchor ID, fallback offset, and expansion flags")
    func macOSScrollAnchorStateRoundTrips() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: "did:plc:lanebdock", client: client)
      defer { appState.cleanup() }

      let state = DockedThreadState()
      let uri = Self.postURI("macos-scroll")
      let manager = ThreadManager(appState: appState)
      let captured = DockedThreadScrollState(
        anchorRowID: "at://did:plc:lanebdock/app.bsky.feed.post/reply-42",
        fallbackContentOffsetY: 640,
        collapsedBranchIDs: ["branch-a", "branch-b"],
        hasLoadedHiddenReplies: true,
        isAutomatedFunnelRepliesExpanded: true,
        hasReachedTopOfThread: true
      )

      state.dock(
        postURI: uri,
        authorHandle: "alice.bsky.social",
        sourceTabIndex: 1,
        threadManager: manager,
        scrollState: captured
      )

      let descriptor = state.beginRestore()
      #expect(descriptor?.postURI == uri)
      #expect(!state.isDocked)

      let restored = state.consumeRestorePayload(for: uri, visibilityContext: .public)
      #expect(restored?.threadManager === manager)
      #expect(restored?.scrollState.anchorRowID == "at://did:plc:lanebdock/app.bsky.feed.post/reply-42")
      #expect(restored?.scrollState.fallbackContentOffsetY == 640)
      #expect(restored?.scrollState.collapsedBranchIDs == ["branch-a", "branch-b"])
      #expect(restored?.scrollState.hasLoadedHiddenReplies == true)
      #expect(restored?.scrollState.isAutomatedFunnelRepliesExpanded == true)
      #expect(restored?.scrollState.hasReachedTopOfThread == true)
      #expect(state.consumeRestorePayload(for: uri, visibilityContext: .public) == nil)
    }

    @Test("macOS DockedThreadScrollState preserves fallbackContentOffsetY when anchorRowID is nil")
    func macOSFallbackScrollOffsetRoundTrips() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: "did:plc:lanebdock", client: client)
      defer { appState.cleanup() }

      let state = DockedThreadState()
      let uri = Self.postURI("macos-fallback-scroll")
      let manager = ThreadManager(appState: appState)
      let fallbackOnly = DockedThreadScrollState(
        anchorRowID: nil,
        fallbackContentOffsetY: 320,
        collapsedBranchIDs: [],
        hasLoadedHiddenReplies: false,
        isAutomatedFunnelRepliesExpanded: false,
        hasReachedTopOfThread: false
      )
      state.dock(postURI: uri, authorHandle: "alice.bsky.social", threadManager: manager, scrollState: fallbackOnly)
      _ = state.beginRestore()
      let restoredFallback = state.consumeRestorePayload(for: uri, visibilityContext: .public)
      #expect(restoredFallback?.scrollState.anchorRowID == nil)
      #expect(restoredFallback?.scrollState.fallbackContentOffsetY == 320)
    }

    @Test("Docking a root pinned thread unpins MacOSPinnedDetailColumn and syncs sceneContext")
    func macOSPinnedRootDismissalUnpinsAndSyncs() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: "did:plc:lanebdock", client: client)
      defer { appState.cleanup() }

      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer { sceneContext.invalidate() }

      let rootURI = Self.postURI("pinned-root")
      let rootRoute: CatbirdRoute = .destination(.post(rootURI))
      sceneContext.pinnedDetailState.updateGeometry(width: 1100)
      sceneContext.pinnedDetailState.pin(route: rootRoute, authorHandle: "alice.bsky.social")
      sceneContext.isDetailPanePinned = true

      #expect(sceneContext.pinnedDetailState.isPinned)
      #expect(sceneContext.pinnedDetailState.pinnedRoutes.count == 1)
      #expect(sceneContext.pinnedDetailState.pinnedSubstackPathBinding.wrappedValue.isEmpty)

      MacOSPinnedDetailColumn.dismissPinnedRoot(
        pinnedState: sceneContext.pinnedDetailState,
        sceneContext: sceneContext
      )

      #expect(!sceneContext.pinnedDetailState.isPinned)
      #expect(sceneContext.pinnedDetailState.pinnedRoutes.isEmpty)
      #expect(!sceneContext.isDetailPanePinned)
    }

    @Test("Docking a pinned substack thread pops only the substack and leaves pinned root open")
    func macOSPinnedSubstackPopPreservesRoot() {
      let pinnedState = PinnedDetailPaneState()
      let rootRoute: CatbirdRoute = .destination(.post(Self.postURI("pinned-root")))
      let childRoute: CatbirdRoute = .destination(.post(Self.postURI("pinned-child")))
      pinnedState.updateGeometry(width: 1100)
      pinnedState.pin(routes: [rootRoute, childRoute], authorHandle: "alice.bsky.social")

      let substackBinding = pinnedState.pinnedSubstackPathBinding
      #expect(!substackBinding.wrappedValue.isEmpty)

      var updatedSubstack = substackBinding.wrappedValue
      updatedSubstack.removeLast()
      substackBinding.wrappedValue = updatedSubstack

      #expect(pinnedState.isPinned)
      #expect(pinnedState.pinnedRoutes == [rootRoute])
    }

    @Test("MacOSMainView restore guard avoids appending duplicate top thread routes")
    func macOSRestoreHandlerGuardsDuplicateTopRoute() {
      let uri = Self.postURI("dedupe-thread")
      let otherURI = Self.postURI("other-thread")
      let descriptor = DockedThreadDescriptor(postURI: uri, authorHandle: "alice.bsky.social")
      let route = MacOSMainView.restoredRoute(for: descriptor)
      let otherRoute: CatbirdRoute = .destination(.post(otherURI))

      var routes: [CatbirdRoute] = []
      #expect(MacOSMainView.appendRestoredRouteIfNeeded(route, to: &routes))
      #expect(routes == [route])

      #expect(!MacOSMainView.appendRestoredRouteIfNeeded(route, to: &routes))
      #expect(routes == [route])

      routes.append(otherRoute)
      #expect(MacOSMainView.appendRestoredRouteIfNeeded(route, to: &routes))
      #expect(routes == [route, otherRoute, route])
    }
  #endif
}

extension DockedThreadScrollState {
  fileprivate init(
    collapsedBranchIDs: Set<String>,
    hasLoadedHiddenReplies: Bool,
    isAutomatedFunnelRepliesExpanded: Bool,
    hasReachedTopOfThread: Bool
  ) {
    #if os(iOS)
      self.init(
        preciseAnchor: nil,
        fallbackContentOffsetY: 0,
        collapsedBranchIDs: collapsedBranchIDs,
        hasLoadedHiddenReplies: hasLoadedHiddenReplies,
        isAutomatedFunnelRepliesExpanded: isAutomatedFunnelRepliesExpanded,
        hasReachedTopOfThread: hasReachedTopOfThread
      )
    #else
      self.init(
        anchorRowID: nil,
        fallbackContentOffsetY: 0,
        collapsedBranchIDs: collapsedBranchIDs,
        hasLoadedHiddenReplies: hasLoadedHiddenReplies,
        isAutomatedFunnelRepliesExpanded: isAutomatedFunnelRepliesExpanded,
        hasReachedTopOfThread: hasReachedTopOfThread
      )
    #endif
  }
}
