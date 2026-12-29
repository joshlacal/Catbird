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
    #expect(coexistingFAB.coexistsWithMinimizedDraft)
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
    #expect(!draftOnlyFAB.coexistsWithMinimizedDraft)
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
        fallbackContentOffsetY: 0,
        collapsedBranchIDs: collapsedBranchIDs,
        hasLoadedHiddenReplies: hasLoadedHiddenReplies,
        isAutomatedFunnelRepliesExpanded: isAutomatedFunnelRepliesExpanded,
        hasReachedTopOfThread: hasReachedTopOfThread
      )
    #endif
  }
}
