import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Thread cycle guard and parent-chain collapse")
struct ThreadCycleGuardTests {
  private static func uri(_ name: String, did: String = "did:plc:cycle") -> ATProtocolURI {
    try! ATProtocolURI(uriString: "at://\(did)/app.bsky.feed.post/\(name)")
  }

  private static func id(_ name: String, did: String = "did:plc:cycle") -> String {
    uri(name, did: did).uriString()
  }

  private static func makePost(
    _ name: String,
    parent: String? = nil,
    root: String? = nil,
    did: String = "did:plc:cycle"
  ) -> AppBskyFeedDefs.PostView {
    let replyRef: AppBskyFeedPost.ReplyRef? = parent.map { parentName in
      let parentRef = ComAtprotoRepoStrongRef(
        uri: uri(parentName, did: did),
        cid: CIDString(CID.fromDAGCBOR(Data("\(parentName)-cid".utf8)))
      )
      let rootName = root ?? parentName
      let rootRef = ComAtprotoRepoStrongRef(
        uri: uri(rootName, did: did),
        cid: CIDString(CID.fromDAGCBOR(Data("\(rootName)-cid".utf8)))
      )
      return AppBskyFeedPost.ReplyRef(root: rootRef, parent: parentRef)
    }
    let record = AppBskyFeedPost(
      text: "Post \(name)",
      entities: nil,
      facets: nil,
      reply: replyRef,
      embed: nil,
      langs: nil,
      labels: nil,
      tags: nil,
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
    )
    return PublicPostTestFixtures.makePostView(
      uri: uri(name, did: did),
      authorDID: try! DID(didString: did),
      text: "Post \(name)",
      record: .record(record)
    )
  }

  private static func builderItem(
    _ name: String,
    depth: Int,
    parent: String? = nil,
    moreParents: Bool = false
  ) -> ThreadRowBuilder.Item {
    ThreadRowBuilder.Item(
      uri: uri(name),
      depth: depth,
      content: .post(
        recordParentID: parent.map { id($0) },
        isOpThread: false,
        moreReplies: 0,
        moreParents: moreParents
      )
    )
  }

  // MARK: - ThreadManager.flattenThreadViewPost cycle guard

  @Test("flattenThreadViewPost terminates on self-referential parent and keeps unique anchor")
  func flattenSelfReferentialParent() {
    let postA = Self.makePost("a", parent: "a", root: "a")
    let nestedSelf = AppBskyFeedDefs.ThreadViewPost(post: postA, parent: nil, replies: nil, threadContext: nil)
    let root = AppBskyFeedDefs.ThreadViewPost(
      post: postA,
      parent: .appBskyFeedDefsThreadViewPost(nestedSelf),
      replies: nil,
      threadContext: nil
    )

    let items = ThreadManager.flattenThreadViewPost(root)
    #expect(items.count == 1)
    #expect(items.first?.uri == postA.uri)
    #expect(items.first?.depth == 0)
  }

  @Test("flattenThreadViewPost terminates on repeated parent URIs and cyclic replies")
  func flattenRepeatedParentAndReplyCycle() {
    let postA = Self.makePost("a")
    let postB = Self.makePost("b")
    let postC = Self.makePost("c")

    // Parent chain repeats root ("a") and "b" above "b"
    let grandParentA = AppBskyFeedDefs.ThreadViewPost(post: postA, parent: nil, replies: nil, threadContext: nil)
    let parentB = AppBskyFeedDefs.ThreadViewPost(
      post: postB,
      parent: .appBskyFeedDefsThreadViewPost(grandParentA),
      replies: nil,
      threadContext: nil
    )

    // Reply tree loops back to root ("a") and duplicates "c"
    let loopBackToRoot = AppBskyFeedDefs.ThreadViewPost(post: postA, parent: nil, replies: nil, threadContext: nil)
    let duplicateC = AppBskyFeedDefs.ThreadViewPost(post: postC, parent: nil, replies: nil, threadContext: nil)
    let replyC = AppBskyFeedDefs.ThreadViewPost(
      post: postC,
      parent: nil,
      replies: [
        .appBskyFeedDefsThreadViewPost(loopBackToRoot),
        .appBskyFeedDefsThreadViewPost(duplicateC),
      ],
      threadContext: nil
    )

    let root = AppBskyFeedDefs.ThreadViewPost(
      post: postA,
      parent: .appBskyFeedDefsThreadViewPost(parentB),
      replies: [.appBskyFeedDefsThreadViewPost(replyC)],
      threadContext: nil
    )

    let items = ThreadManager.flattenThreadViewPost(root)
    let uris = items.map { $0.uri.uriString() }
    #expect(uris == [Self.id("b"), Self.id("a"), Self.id("c")])
    #expect(Set(uris).count == uris.count)
    #expect(items.map(\.depth) == [-1, 0, 1])
  }

  // MARK: - ThreadRowBuilder parent-chain cycle collapse

  @Test("Self-URI anchor collapses into a single collapsed-cycle notice plus anchor", arguments: [ThreadLayoutMode.linear, .tree])
  func selfURIAnchorCollapses(mode: ThreadLayoutMode) {
    let items = [
      Self.builderItem("self", depth: 0, parent: "self")
    ]
    #expect(ThreadRowBuilder.hasCyclicParentChain(in: items))

    let rows = ThreadRowBuilder.build(items: items, mode: mode, maxIndentLevels: 5)
    #expect(rows.map(\.kind) == [.collapsedCycle(collapsedCount: 1), .anchor])
    #expect(rows[0].id == ThreadRowBuilder.collapsedCycleID)
    #expect(!rows[0].lineIn && !rows[0].lineOut)
    #expect(rows[1].id == Self.id("self"))
    #expect(!rows[1].lineIn)
  }

  @Test("Repeated self-URI ancestors preserve anchor, suppress readMoreUp, and collapse into one notice")
  func repeatedSelfURIAncestorsPreserveAnchor() {
    let items = [
      Self.builderItem("spam", depth: -3, parent: "spam", moreParents: true),
      Self.builderItem("spam", depth: -2, parent: "spam"),
      Self.builderItem("spam", depth: -1, parent: "spam"),
      Self.builderItem("spam", depth: 0, parent: "spam"),
    ]
    #expect(ThreadRowBuilder.hasCyclicParentChain(in: items))

    let rows = ThreadRowBuilder.build(items: items, mode: .linear, maxIndentLevels: 5)
    #expect(rows.map(\.kind) == [.collapsedCycle(collapsedCount: 3), .anchor])
    #expect(rows.last?.id == Self.id("spam"))
    #expect(!rows.contains { $0.kind == .readMoreUp })
  }

  @Test("Two-node parent cycle collapses into a single notice without dropping anchor")
  func twoNodeParentCycleCollapses() {
    let items = [
      Self.builderItem("a", depth: -3, parent: "b", moreParents: true),
      Self.builderItem("b", depth: -2, parent: "a"),
      Self.builderItem("a", depth: -1, parent: "b"),
      Self.builderItem("anchor", depth: 0, parent: "a"),
    ]
    #expect(ThreadRowBuilder.hasCyclicParentChain(in: items))

    let rows = ThreadRowBuilder.build(items: items, mode: .tree, maxIndentLevels: 5)
    #expect(rows.map(\.kind) == [.collapsedCycle(collapsedCount: 3), .anchor])
    #expect(rows[1].id == Self.id("anchor"))
    #expect(!rows[1].lineIn)
  }

  @Test("Non-duplicate two-node parent pointer cycle collapses both cyclic parents")
  func pointerOnlyParentCycleCollapses() {
    let items = [
      Self.builderItem("b", depth: -2, parent: "a", moreParents: true),
      Self.builderItem("a", depth: -1, parent: "b"),
      Self.builderItem("anchor", depth: 0, parent: "a"),
    ]
    #expect(ThreadRowBuilder.hasCyclicParentChain(in: items))

    let rows = ThreadRowBuilder.build(items: items, mode: .linear, maxIndentLevels: 5)
    #expect(rows.map(\.kind) == [.collapsedCycle(collapsedCount: 2), .anchor])
    #expect(!rows.contains { $0.kind == .readMoreUp })
  }

  @Test("Legitimate intermediate parent below a self-URI spam root stays visible below the collapse notice")
  func legitimateParentBelowCyclicRootSurvives() {
    let items = [
      Self.builderItem("spam", depth: -2, parent: "spam", moreParents: true),
      Self.builderItem("clean", depth: -1, parent: "spam"),
      Self.builderItem("anchor", depth: 0, parent: "clean"),
    ]
    #expect(ThreadRowBuilder.hasCyclicParentChain(in: items))

    let rows = ThreadRowBuilder.build(items: items, mode: .linear, maxIndentLevels: 5)
    #expect(rows.map(\.kind) == [.collapsedCycle(collapsedCount: 1), .ancestor, .anchor])
    #expect(rows[1].id == Self.id("clean"))
    #expect(!rows[1].lineIn)
    #expect(rows[1].lineOut)
    #expect(rows[2].lineIn)
  }

  @Test("Self-URI root on Petrel ThreadItem adapter is detected and prefilledAnchorRow drops self lineIn")
  func selfURIRootAdapterAndPrefill() {
    let selfRootPost = Self.makePost("solo", parent: "other", root: "solo")
    let threadItem = AppBskyUnspeccedGetPostThreadV2.ThreadItem(
      uri: selfRootPost.uri,
      depth: 0,
      value: .appBskyUnspeccedDefsThreadItemPost(
        AppBskyUnspeccedDefs.ThreadItemPost(
          post: selfRootPost,
          moreParents: false,
          moreReplies: 0,
          opThread: false,
          opThreadPostIndex: nil,
          opThreadPostCount: nil,
          hiddenByThreadgate: false,
          mutedByViewer: false
        )
      )
    )

    let builderItem = ThreadRowBuilder.Item(threadItem)
    #expect(builderItem.recordParentID == selfRootPost.uri.uriString())
    #expect(ThreadRowBuilder.hasCyclicParentChain(in: [builderItem]))

    let prefilled = ThreadRowBuilder.prefilledAnchorRow(for: selfRootPost, mode: .linear)
    #expect(prefilled.parentID == nil)
    #expect(!prefilled.lineIn)
  }

  @Test("Valid linear ancestor chain is unaffected by cycle guard")
  func validLinearChainUnaffected() {
    let items = [
      Self.builderItem("root", depth: -2, parent: nil, moreParents: true),
      Self.builderItem("parent", depth: -1, parent: "root"),
      Self.builderItem("anchor", depth: 0, parent: "parent"),
    ]
    #expect(!ThreadRowBuilder.hasCyclicParentChain(in: items))
    let rows = ThreadRowBuilder.build(items: items, mode: .linear, maxIndentLevels: 5)
    #expect(rows.map(\.kind) == [.readMoreUp, .ancestor, .ancestor, .anchor])
  }
}
