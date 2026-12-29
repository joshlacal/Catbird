//
//  LaneBSpatialContextTests.swift
//  CatbirdTests
//
//  Unit tests for Lane B3 — Thread Tree De-Indent & Collapsible Rails.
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

@Suite("Lane B3 — Thread De-Indent & Collapsible Rails")
struct LaneBThreadErgonomicsTests {
  private static func uri(_ name: String) -> ATProtocolURI {
    // swiftlint:disable:next force_try
    try! ATProtocolURI(uriString: "at://did:plc:lanebthread/app.bsky.feed.post/\(name)")
  }

  private static func id(_ name: String) -> String {
    Self.uri(name).uriString()
  }

  private func post(
    _ name: String,
    depth: Int,
    parent: String?,
    handle: String? = nil,
    isOpThread: Bool = false,
    moreReplies: Int = 0
  ) -> ThreadRowBuilder.Item {
    ThreadRowBuilder.Item(
      uri: Self.uri(name),
      depth: depth,
      content: .post(
        recordParentID: parent.map(Self.id),
        isOpThread: isOpThread,
        moreReplies: moreReplies,
        moreParents: false,
        authorHandle: handle
      )
    )
  }

  private var anchor: ThreadRowBuilder.Item {
    self.post("anchor", depth: 0, parent: nil, handle: "op.bsky.social")
  }

  private func row(_ name: String, in rows: [ThreadRow]) throws -> ThreadRow {
    try #require(rows.first { $0.id == Self.id(name) })
  }

  @Test("Single-child linear chains (self-threads & 1-on-1 back-and-forth) stay at indentLevel 0")
  func singleChildLinearChainsStayAtIndentZero() throws {
    let items = [
      self.anchor,
      self.post("reply1", depth: 1, parent: "anchor", handle: "alice.bsky.social"),
      self.post("reply2", depth: 2, parent: "reply1", handle: "bob.bsky.social"),
      self.post("reply3", depth: 3, parent: "reply2", handle: "alice.bsky.social"),
      self.post("reply4", depth: 4, parent: "reply3", handle: "bob.bsky.social")
    ]

    let rows = ThreadRowBuilder.build(items: items, mode: .tree, maxIndentLevels: 2)
    #expect(rows.map(\.id) == ["anchor", "reply1", "reply2", "reply3", "reply4"].map(Self.id))

    let firstReply = try self.row("reply1", in: rows)
    #expect(firstReply.indentLevel == 0 && firstReply.startsBranch && !firstReply.lineIn && firstReply.lineOut)
    #expect(!firstReply.isLinearContinuation)

    for (index, name) in ["reply2", "reply3", "reply4"].enumerated() {
      let current = try self.row(name, in: rows)
      #expect(current.indentLevel == 0 && !current.startsBranch && current.lineIn)
      #expect(current.isLinearContinuation && current.continuingRails.isEmpty)
      #expect(current.lineOut == (index < 2))

      let metrics = ThreadRowMetrics(row: current)
      #expect(metrics.incomingLineX == ThreadReplyGeometry.railX(level: 0))
      #expect(!metrics.incomingLineBends)
    }
  }

  @Test("Branching nodes (>= 2 children) increment indentLevel and cap cleanly at maxIndentLevels")
  func branchingNodesIncrementAndCapAtMaxDepth() throws {
    let items = [
      self.anchor,
      self.post("alpha", depth: 1, parent: "anchor", handle: "alice.bsky.social"),
      self.post("bravo", depth: 2, parent: "alpha", handle: "bob.bsky.social"),
      self.post("child1", depth: 3, parent: "bravo", handle: "carol.bsky.social"),
      self.post("child2", depth: 3, parent: "bravo", handle: "dan.bsky.social"),
      self.post("child1-linear", depth: 4, parent: "child1", handle: "erin.bsky.social"),
      self.post("deep1", depth: 5, parent: "child1-linear", handle: "frank.bsky.social"),
      self.post("deep2", depth: 5, parent: "child1-linear", handle: "grace.bsky.social"),
      self.post("overflow1", depth: 6, parent: "deep1", handle: "heidi.bsky.social"),
      self.post("overflow2", depth: 6, parent: "deep1", handle: "ivan.bsky.social")
    ]

    let rows = ThreadRowBuilder.build(items: items, mode: .tree, maxIndentLevels: 2)

    #expect(try self.row("alpha", in: rows).indentLevel == 0)
    #expect(try self.row("bravo", in: rows).indentLevel == 0)
    #expect(try self.row("bravo", in: rows).isLinearContinuation)

    let branchChildOne = try self.row("child1", in: rows)
    #expect(branchChildOne.indentLevel == 1 && !branchChildOne.isLinearContinuation)
    #expect(branchChildOne.continuingRails == [true])

    let linearUnderBranch = try self.row("child1-linear", in: rows)
    #expect(linearUnderBranch.indentLevel == 1 && linearUnderBranch.isLinearContinuation)
    #expect(linearUnderBranch.continuingRails == [true])
    let linearMetrics = ThreadRowMetrics(row: linearUnderBranch)
    #expect(linearMetrics.incomingLineX == ThreadReplyGeometry.railX(level: 1))
    #expect(!linearMetrics.incomingLineBends)

    let deepOne = try self.row("deep1", in: rows)
    let deepTwo = try self.row("deep2", in: rows)
    #expect(deepOne.indentLevel == 2 && deepOne.continuingRails == [true, true])
    #expect(deepTwo.indentLevel == 2 && deepTwo.continuingRails == [true, false])

    #expect(!rows.contains { $0.id == Self.id("overflow1") || $0.id == Self.id("overflow2") })
    #expect(rows.contains { $0.kind == .readMore(count: 2, target: Self.uri("deep1")) })
    #expect(rows.filter(\.isPost).allSatisfy { $0.indentLevel <= 2 })
  }

  @Test("Collapsing and expanding a branch hides/restores exact descendants and builds accurate summary")
  func collapseAndExpandBranchBuildsAccurateSummary() throws {
    let items = [
      self.anchor,
      self.post("alpha", depth: 1, parent: "anchor", handle: "alice.bsky.social"),
      self.post("bravo", depth: 2, parent: "alpha", handle: "bob.bsky.social"),
      self.post("bravo1", depth: 3, parent: "bravo", handle: "carol.bsky.social"),
      self.post("bravo1a", depth: 4, parent: "bravo1", handle: "dan.bsky.social"),
      self.post("bravo2", depth: 3, parent: "bravo", handle: "erin.bsky.social"),
      self.post("charlie", depth: 2, parent: "alpha", handle: "frank.bsky.social")
    ]

    let collapsed = ThreadRowBuilder.build(
      items: items,
      mode: .tree,
      maxIndentLevels: 5,
      collapsedBranchIDs: [Self.id("bravo")]
    )
    #expect(
      collapsed.map(\.id) == [
        Self.id("anchor"), Self.id("alpha"), Self.id("bravo"),
        ThreadRowBuilder.collapsedBranchID(for: Self.id("bravo")), Self.id("charlie")
      ]
    )

    let summaryRow = try #require(
      collapsed.first { $0.id == ThreadRowBuilder.collapsedBranchID(for: Self.id("bravo")) }
    )
    #expect(
      summaryRow.kind
        == .collapsedBranch(parentID: Self.id("bravo"), hiddenCount: 3, firstResponderHandle: "carol.bsky.social")
    )
    #expect(
      ThreadCollapsedBranchSummary.text(hiddenCount: 3, firstResponderHandle: "carol.bsky.social")
        == "+3 replies · @carol.bsky.social…"
    )
    #expect(
      ThreadCollapsedBranchSummary.text(hiddenCount: 1, firstResponderHandle: "@carol.bsky.social")
        == "+1 reply · @carol.bsky.social"
    )
    #expect(ThreadCollapsedBranchSummary.text(hiddenCount: 4, firstResponderHandle: nil) == "+4 replies")

    let expanded = ThreadRowBuilder.build(items: items, mode: .tree, maxIndentLevels: 5)
    #expect(expanded.map(\.id) == ["anchor", "alpha", "bravo", "bravo1", "bravo1a", "bravo2", "charlie"].map(Self.id))
  }

  @Test("Rail hit geometry yields to avatar and post body links while keeping 44pt gutter strips")
  @MainActor
  func railHitGeometryYieldsToAvatarAndBody() throws {
    let items = [
      self.anchor,
      self.post("alpha", depth: 1, parent: "anchor", handle: "alice.bsky.social"),
      self.post("bravo", depth: 2, parent: "alpha", handle: "bob.bsky.social"),
      self.post("bravo1", depth: 3, parent: "bravo", handle: "carol.bsky.social"),
      self.post("charlie", depth: 2, parent: "alpha", handle: "dan.bsky.social")
    ]
    let rows = ThreadRowBuilder.build(items: items, mode: .tree, maxIndentLevels: 5)
    let metrics = ThreadRowMetrics(row: try self.row("bravo", in: rows))
    let zones = ThreadRailHitGeometry.zones(for: metrics, rowHeight: 160, rowWidth: 390, isRTL: false)

    let continuingPoint = CGPoint(x: ThreadReplyGeometry.railX(level: 0), y: 80)
    let outgoingPoint = CGPoint(x: metrics.outgoingLineX, y: metrics.markerTop + metrics.markerSize + 24)
    let avatarCenter = CGPoint(
      x: metrics.markerLeading + metrics.markerSize / 2,
      y: metrics.markerTop + metrics.markerSize / 2
    )
    let bodyPoint = CGPoint(x: ThreadRailHitGeometry.bodyColumnLeadingX(for: metrics) + 20, y: 80)

    #expect(ThreadRailHitGeometry.hitZone(at: continuingPoint, in: zones)?.ownerID == Self.id("alpha"))
    #expect(ThreadRailHitGeometry.hitZone(at: outgoingPoint, in: zones)?.ownerID == Self.id("bravo"))
    #expect(ThreadRailHitGeometry.hitZone(at: avatarCenter, in: zones) == nil)
    #expect(ThreadRailHitGeometry.hitZone(at: bodyPoint, in: zones) == nil)

    #if os(iOS)
      let overlay = ThreadRailTouchOverlayView(frame: CGRect(x: 0, y: 0, width: 390, height: 160))
      overlay.configure(metrics: metrics, onToggleBranchCollapse: { _ in }, onHighlightBranch: nil)
      #expect(overlay.point(inside: continuingPoint, with: nil))
      #expect(overlay.point(inside: outgoingPoint, with: nil))
      #expect(!overlay.point(inside: avatarCenter, with: nil))
      #expect(!overlay.point(inside: bodyPoint, with: nil))
    #endif
  }
}
