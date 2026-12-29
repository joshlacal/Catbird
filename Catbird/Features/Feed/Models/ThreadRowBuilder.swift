//
//  ThreadRowBuilder.swift
//  Catbird
//

import CatbirdShared
import Foundation
import Petrel

private struct TreeNodeVisit {
  let index: Int
  let level: Int
  let isLast: Bool
  let isLinearContinuation: Bool
}

private struct TreeChildrenEmission {
  let visit: TreeNodeVisit
  let children: [Int]
  let hasSingleLinearChild: Bool
  let readMoreCount: Int
}

private struct LinearCollapsedInfo {
  let hiddenCount: Int
  let firstResponderHandle: String?
}

// MARK: - Builder

/// Turns a flat, depth-first `getPostThreadV2` response into display rows.
///
/// The traversal follows social-app's `sortAndAnnotateThreadItems`: parents
/// come from the reply record (falling back to the depth stack for
/// tombstones), OP self-thread branches are pinned first, and the rail of a
/// parent keeps running through its descendants until its last child, where
/// it ends in that child's elbow.
enum ThreadRowBuilder {
  struct Item: Equatable, Sendable {
    enum Content: Equatable, Sendable {
      case post(
        recordParentID: String?,
        isOpThread: Bool,
        moreReplies: Int,
        moreParents: Bool,
        authorHandle: String? = nil
      )
      case tombstone(ThreadRow.TombstoneReason)
    }

    let id: String
    let uri: ATProtocolURI
    let depth: Int
    let content: Content
    /// Whether this reply carries an active, non-exempt `automated-funnel` label
    /// and should sink below normal human replies.
    let isAutomatedFunnel: Bool

    init(
      uri: ATProtocolURI,
      depth: Int,
      content: Content,
      isAutomatedFunnel: Bool = false
    ) {
      self.id = uri.uriString()
      self.uri = uri
      self.depth = depth
      self.content = content
      self.isAutomatedFunnel = isAutomatedFunnel
    }

    var isPost: Bool {
      if case .post = content { return true }
      return false
    }

    var recordParentID: String? {
      if case .post(let parent, _, _, _, _) = content { return parent }
      return nil
    }

    var isOpThread: Bool {
      if case .post(_, let isOpThread, _, _, _) = content { return isOpThread }
      return false
    }

    var moreReplies: Int {
      if case .post(_, _, let moreReplies, _, _) = content { return max(0, moreReplies) }
      return 0
    }

    var moreParents: Bool {
      if case .post(_, _, _, let moreParents, _) = content { return moreParents }
      return false
    }

    var authorHandle: String? {
      if case .post(_, _, _, _, let authorHandle) = content { return authorHandle }
      return nil
    }

    var tombstoneReason: ThreadRow.TombstoneReason? {
      if case .tombstone(let reason) = content { return reason }
      return nil
    }
  }

  static let readMoreUpID = "thread-row|read-more-up"
  static let collapsedCycleID = "thread-row|collapsed-cycle"
  static let showOtherRepliesID = "thread-row|show-other-replies"
  static let automatedFunnelDisclosureID = "thread-row|automated-funnel-disclosure"

  static func readMoreID(after id: String) -> String {
    "thread-row|read-more|\(id)"
  }

  static func collapsedBranchID(for parentID: String) -> String {
    "thread-row|collapsed-branch|\(parentID)"
  }

  /// Collects `rowID` and all of its ancestors up to the thread anchor by walking `parentID`.
  static func ancestorChainIDs(for rowID: String, in rows: [ThreadRow]) -> Set<String> {
    var parentByID: [String: String] = Dictionary(minimumCapacity: rows.count)
    for row in rows {
      if let parentID = row.parentID {
        parentByID[row.id] = parentID
      }
    }
    var chain: Set<String> = [rowID]
    var current = rowID
    while let parent = parentByID[current], chain.insert(parent).inserted {
      current = parent
    }
    // Top-level replies carry no parent row ID, so add the anchor they answer.
    if rows.first(where: { $0.id == current })?.depth == 1,
      let anchor = rows.first(where: { $0.kind == .anchor })
    {
      chain.insert(anchor.id)
    }
    return chain
  }

  /// Returns `true` when the parent/anchor chain in `items` contains a self-referential
  /// post (`reply.parent.uri == post.uri` or `reply.root.uri == post.uri`), repeated
  /// ancestor/anchor URIs, or a multi-hop cycle in parent references.
  static func hasCyclicParentChain(in items: [Item]) -> Bool {
    let anchor = items.first { $0.depth == 0 }
    var indexedAncestors: [(offset: Int, item: Item)] = []
    for (offset, item) in items.enumerated() where item.depth < 0 {
      indexedAncestors.append((offset, item))
    }
    if indexedAncestors.count > 1 {
      indexedAncestors.sort { ($0.item.depth, $0.offset) < ($1.item.depth, $1.offset) }
    }
    return analyzeParentChain(rawAncestors: indexedAncestors.map(\.item), anchor: anchor).hasCollapsedCycle
  }

  /// - Parameters:
  ///   - items: The thread in API order: ancestors, anchor, then replies.
  ///   - otherItems: Replies loaded on request after the main replies.
  ///   - showsOtherRepliesPrompt: Append a `.showOtherReplies` row when
  ///     `otherItems` is empty.
  ///   - isAutomatedFunnelRepliesExpanded: When `true`, reveals sunk `automated-funnel`
  ///     reply branches inline below the disclosure row.
  static func build(
    items: [Item],
    otherItems: [Item] = [],
    mode: ThreadLayoutMode,
    maxIndentLevels: Int,
    showsOtherRepliesPrompt: Bool = false,
    isAutomatedFunnelRepliesExpanded: Bool = false,
    collapsedBranchIDs: Set<String> = []
  ) -> [ThreadRow] {
    var indexedAncestors: [(offset: Int, item: Item)] = []
    var anchor: Item?
    var rawReplies: [Item] = []
    rawReplies.reserveCapacity(items.count)

    for (offset, item) in items.enumerated() {
      if item.depth < 0 {
        indexedAncestors.append((offset, item))
      } else if item.depth == 0 {
        if anchor == nil { anchor = item }
      } else {
        rawReplies.append(item)
      }
    }

    if indexedAncestors.count > 1 {
      indexedAncestors.sort { ($0.item.depth, $0.offset) < ($1.item.depth, $1.offset) }
    }
    let rawAncestors = indexedAncestors.map(\.item)
    let parentAnalysis = analyzeParentChain(rawAncestors: rawAncestors, anchor: anchor)

    // Seed seen with anchor + every ancestor URI (including collapsed cyclic parents)
    // so cyclic or repeated ancestors can never erase the anchor or re-appear as replies.
    var seen = Set<String>(minimumCapacity: items.count + otherItems.count)
    if let anchor {
      seen.insert(anchor.id)
    }
    for ancestor in rawAncestors {
      seen.insert(ancestor.id)
    }

    var replies: [Item] = []
    replies.reserveCapacity(rawReplies.count)
    for item in rawReplies where seen.insert(item.id).inserted {
      replies.append(item)
    }

    var uniqueOther: [Item] = []
    if !otherItems.isEmpty {
      uniqueOther.reserveCapacity(otherItems.count)
      for item in otherItems where item.depth > 0 && seen.insert(item.id).inserted {
        uniqueOther.append(item)
      }
    }

    var rows = ancestorRows(analysis: parentAnalysis, anchor: anchor, mode: mode)
    rows.reserveCapacity(rows.count + replies.count + uniqueOther.count + 4)

    let emitter = BranchEmitter(
      mode: mode,
      maxIndentLevels: max(1, maxIndentLevels),
      collapsedBranchIDs: collapsedBranchIDs
    )
    let mainForest = replies.isEmpty ? nil : Forest(items: replies, anchorID: anchor?.id)
    let otherForest = uniqueOther.isEmpty ? nil : Forest(items: uniqueOther, anchorID: anchor?.id)

    if let mainForest, !mainForest.visibleRoots.isEmpty {
      emitter.appendRows(forRoots: mainForest.visibleRoots, in: mainForest, into: &rows)
    }

    if let otherForest, !otherForest.visibleRoots.isEmpty {
      emitter.appendRows(forRoots: otherForest.visibleRoots, in: otherForest, into: &rows)
    }

    let sunkFunnelCount = (mainForest?.funnelRoots.count ?? 0) + (otherForest?.funnelRoots.count ?? 0)
    if sunkFunnelCount > 0 {
      rows.append(
        ThreadRow(
          id: automatedFunnelDisclosureID,
          kind: .automatedFunnelDisclosure(
            count: sunkFunnelCount,
            isExpanded: isAutomatedFunnelRepliesExpanded
          ),
          depth: 1,
          parentID: anchor?.id,
          indentLevel: 0,
          continuingRails: [],
          lineIn: false,
          lineOut: false,
          isLastSibling: !isAutomatedFunnelRepliesExpanded,
          startsBranch: true,
          mode: mode
        ))

      if isAutomatedFunnelRepliesExpanded {
        if let mainForest, !mainForest.funnelRoots.isEmpty {
          emitter.appendRows(forRoots: mainForest.funnelRoots, in: mainForest, into: &rows)
        }
        if let otherForest, !otherForest.funnelRoots.isEmpty {
          emitter.appendRows(forRoots: otherForest.funnelRoots, in: otherForest, into: &rows)
        }
      }
    }

    if uniqueOther.isEmpty && showsOtherRepliesPrompt {
      rows.append(
        ThreadRow(
          id: showOtherRepliesID,
          kind: .showOtherReplies,
          depth: 1,
          parentID: anchor?.id,
          indentLevel: 0,
          continuingRails: [],
          lineIn: false,
          lineOut: false,
          isLastSibling: true,
          startsBranch: true,
          mode: mode
        ))
    }

    return rows
  }

  /// Places optimistic replies after the last loaded descendant of their
  /// parent. Replies already present, and replies whose parent is not the
  /// anchor or a loaded reply, are left out.
  static func inserting(_ pending: [Item], into items: [Item]) -> [Item] {
    guard !pending.isEmpty else { return items }
    var result = items
    var seenIDs = Set<String>(minimumCapacity: items.count + pending.count)
    for item in items {
      seenIDs.insert(item.id)
    }
    for reply in pending where !seenIDs.contains(reply.id) {
      guard let parentID = reply.recordParentID,
        seenIDs.contains(parentID),
        let parentIndex = result.firstIndex(where: { $0.id == parentID }),
        result[parentIndex].depth >= 0
      else { continue }

      let parentDepth = result[parentIndex].depth
      var insertionIndex = parentIndex + 1
      while insertionIndex < result.count, result[insertionIndex].depth > parentDepth {
        insertionIndex += 1
      }
      result.insert(
        Item(
          uri: reply.uri,
          depth: parentDepth + 1,
          content: reply.content,
          isAutomatedFunnel: reply.isAutomatedFunnel
        ),
        at: insertionIndex
      )
      seenIDs.insert(reply.id)
    }
    return result
  }

  // MARK: Ancestors

  private struct ParentChainAnalysis {
    let ancestors: [Item]
    let collapsedCycleCount: Int

    var hasCollapsedCycle: Bool { collapsedCycleCount > 0 }
  }

  /// Detects self-referential posts (`reply.parent.uri == post.uri` / self-root), repeated
  /// ancestor/anchor URIs, and multi-hop parent cycles, collapsing the cyclic prefix into a
  /// single notice count while preserving any strictly non-cyclic parents below the cycle.
  private static func analyzeParentChain(rawAncestors: [Item], anchor: Item?) -> ParentChainAnalysis {
    if let anchor {
      if anchor.recordParentID == anchor.id || rawAncestors.contains(where: { $0.id == anchor.id }) {
        return ParentChainAnalysis(ancestors: [], collapsedCycleCount: max(1, rawAncestors.count))
      }
    }

    guard !rawAncestors.isEmpty else {
      return ParentChainAnalysis(ancestors: [], collapsedCycleCount: 0)
    }

    // Walk from closest-to-anchor upward so any valid non-cyclic replies below a cyclic root survive.
    var keptReversed: [Item] = []
    keptReversed.reserveCapacity(rawAncestors.count)
    var keptIndexByID: [String: Int] = Dictionary(minimumCapacity: rawAncestors.count)
    let anchorID = anchor?.id

    for idx in stride(from: rawAncestors.count - 1, through: 0, by: -1) {
      let candidate = rawAncestors[idx]

      if candidate.recordParentID == candidate.id {
        let collapsedCount = rawAncestors.count - keptReversed.count
        return ParentChainAnalysis(ancestors: keptReversed.reversed(), collapsedCycleCount: max(1, collapsedCount))
      }

      if let existingIdx = keptIndexByID[candidate.id] {
        keptReversed.removeSubrange(existingIdx...)
        let collapsedCount = rawAncestors.count - keptReversed.count
        return ParentChainAnalysis(ancestors: keptReversed.reversed(), collapsedCycleCount: max(1, collapsedCount))
      }

      if let parentID = candidate.recordParentID {
        if parentID == anchorID {
          return ParentChainAnalysis(ancestors: [], collapsedCycleCount: rawAncestors.count)
        }
        if let targetIdx = keptIndexByID[parentID] {
          keptReversed.removeSubrange(targetIdx...)
          let collapsedCount = rawAncestors.count - keptReversed.count
          return ParentChainAnalysis(ancestors: keptReversed.reversed(), collapsedCycleCount: max(1, collapsedCount))
        }
      }

      keptIndexByID[candidate.id] = keptReversed.count
      keptReversed.append(candidate)
    }

    return ParentChainAnalysis(ancestors: keptReversed.reversed(), collapsedCycleCount: 0)
  }

  private static func ancestorRows(
    analysis: ParentChainAnalysis,
    anchor: Item?,
    mode: ThreadLayoutMode
  ) -> [ThreadRow] {
    var rows: [ThreadRow] = []
    let ancestors = analysis.ancestors
    let hasReadMoreUp = !analysis.hasCollapsedCycle && (ancestors.first?.moreParents ?? false)

    if analysis.hasCollapsedCycle {
      let noticeDepth = (ancestors.first?.depth ?? 0) - 1
      rows.append(
        ThreadRow(
          id: collapsedCycleID,
          kind: .collapsedCycle(collapsedCount: analysis.collapsedCycleCount),
          depth: noticeDepth,
          parentID: nil,
          indentLevel: 0,
          continuingRails: [],
          lineIn: false,
          lineOut: false,
          isLastSibling: true,
          startsBranch: false,
          mode: mode
        ))
    } else if hasReadMoreUp, let first = ancestors.first {
      rows.append(
        ThreadRow(
          id: readMoreUpID,
          kind: .readMoreUp,
          depth: first.depth - 1,
          parentID: nil,
          indentLevel: 0,
          continuingRails: [],
          lineIn: false,
          lineOut: true,
          isLastSibling: true,
          startsBranch: false,
          mode: mode
        ))
    }

    for (index, ancestor) in ancestors.enumerated() {
      let previousIsPost = index == 0 ? hasReadMoreUp : ancestors[index - 1].isPost
      let next = index + 1 < ancestors.count ? ancestors[index + 1] : anchor
      rows.append(
        ThreadRow(
          id: ancestor.id,
          kind: ancestor.tombstoneReason.map(ThreadRow.Kind.tombstone) ?? .ancestor,
          depth: ancestor.depth,
          parentID: index > 0 ? ancestors[index - 1].id : nil,
          indentLevel: 0,
          continuingRails: [],
          lineIn: ancestor.isPost && previousIsPost,
          lineOut: ancestor.isPost && (next?.isPost ?? false),
          isLastSibling: true,
          startsBranch: false,
          mode: mode
        ))
    }

    if let anchor {
      rows.append(
        ThreadRow(
          id: anchor.id,
          kind: .anchor,
          depth: 0,
          parentID: ancestors.last?.id,
          indentLevel: 0,
          continuingRails: [],
          lineIn: anchor.isPost && (ancestors.last?.isPost ?? false),
          lineOut: false,
          isLastSibling: true,
          startsBranch: false,
          mode: mode
        ))
    }

    return rows
  }

  // MARK: Reply forest

  /// Replies arranged by parent, with API order kept among siblings, and
  /// preorder intervals so each subtree is a slice of one shared array.
  fileprivate struct Forest {
    struct Node {
      let item: Item
      let parent: Int?
      let depth: Int
      var children: [Int] = []
    }

    private(set) var nodes: [Node] = []
    /// Normal top-level reply roots (OP self-thread pinned first, then non-funnel replies).
    private(set) var visibleRoots: [Int] = []
    /// Sunk top-level reply roots carrying an active `automated-funnel` label.
    private(set) var funnelRoots: [Int] = []
    /// All top-level roots in DFS order (`visibleRoots + funnelRoots`).
    private(set) var roots: [Int] = []
    /// Pre-order DFS node indices (`dfsOrder[tin[u]..<tout[u]]` is `u` followed by its descendants).
    private(set) var dfsOrder: [Int] = []
    private(set) var tin: [Int] = []
    private(set) var tout: [Int] = []
    init(items: [Item], anchorID: String?) {
      let count = items.count
      guard count > 0 else { return }

      nodes.reserveCapacity(count)
      var indexByID: [String: Int] = Dictionary(minimumCapacity: count)
      // stack[k] is the most recent node at tree depth k + 1.
      var stack: [Int] = []
      stack.reserveCapacity(16)

      var pinnedRoots: [Int] = []
      var normalRoots: [Int] = []
      var sunkRoots: [Int] = []

      for item in items {
        var parent: Int?
        var isRoot = false

        if let recordParent = item.recordParentID, recordParent != item.id {
          if recordParent == anchorID {
            isRoot = true
          } else if let index = indexByID[recordParent] {
            parent = index
          }
        }
        if parent == nil, !isRoot {
          // Tombstones carry no record; recover their parent from depth.
          if item.depth <= 1 || stack.isEmpty {
            isRoot = true
          } else {
            parent = stack[min(item.depth - 2, stack.count - 1)]
          }
        }

        let depth = parent.map { nodes[$0].depth + 1 } ?? 1
        let index = nodes.count
        nodes.append(Node(item: item, parent: parent, depth: depth))
        indexByID[item.id] = index
        if let parent {
          nodes[parent].children.append(index)
        } else if item.isAutomatedFunnel {
          sunkRoots.append(index)
        } else if item.isOpThread {
          pinnedRoots.append(index)
        } else {
          normalRoots.append(index)
        }
        if stack.count > depth - 1 {
          stack.removeSubrange((depth - 1)...)
        }
        stack.append(index)
      }

      // Sink automated-funnel sibling replies below normal replies under every parent
      // while preserving original relative order within each partition.
      for nodeIndex in nodes.indices where nodes[nodeIndex].children.count > 1 {
        let children = nodes[nodeIndex].children
        if children.contains(where: { nodes[$0].item.isAutomatedFunnel }) {
          var normalChildren: [Int] = []
          var funnelChildren: [Int] = []
          normalChildren.reserveCapacity(children.count)
          for child in children {
            if nodes[child].item.isAutomatedFunnel {
              funnelChildren.append(child)
            } else {
              normalChildren.append(child)
            }
          }
          normalChildren.append(contentsOf: funnelChildren)
          nodes[nodeIndex].children = normalChildren
        }
      }

      // OP self-thread branches are pinned above everyone else's replies; automated-funnel
      // top-level replies are sunk into a separate collapsible group at the bottom.
      visibleRoots.reserveCapacity(pinnedRoots.count + normalRoots.count)
      visibleRoots.append(contentsOf: pinnedRoots)
      visibleRoots.append(contentsOf: normalRoots)
      funnelRoots = sunkRoots

      roots.reserveCapacity(visibleRoots.count + funnelRoots.count)
      roots.append(contentsOf: visibleRoots)
      roots.append(contentsOf: funnelRoots)

      dfsOrder.reserveCapacity(count)
      tin = Array(repeating: 0, count: count)
      tout = Array(repeating: 0, count: count)
      var dfsStack: [(node: Int, nextChild: Int)] = []
      dfsStack.reserveCapacity(16)

      var dfsVisited = Array(repeating: false, count: count)
      for root in roots {
        guard !dfsVisited[root] else { continue }
        dfsVisited[root] = true
        tin[root] = dfsOrder.count
        dfsOrder.append(root)
        dfsStack.append((root, 0))

        while let top = dfsStack.last {
          let children = nodes[top.node].children
          if top.nextChild < children.count {
            dfsStack[dfsStack.count - 1].nextChild = top.nextChild + 1
            let child = children[top.nextChild]
            guard !dfsVisited[child] else { continue }
            dfsVisited[child] = true
            tin[child] = dfsOrder.count
            dfsOrder.append(child)
            dfsStack.append((child, 0))
          } else {
            tout[top.node] = dfsOrder.count
            dfsStack.removeLast()
          }
        }
      }

    }

    // Each emitted branch counts a disjoint range of hidden descendants.
    func readMoreCount(for index: Int, hidden: Range<Int>) -> Int {
      var count = nodes[index].item.moreReplies
      for descendant in dfsOrder[hidden] {
        let additional = nodes[descendant].item.moreReplies
        guard additional < Int.max - count else { return .max }
        count += 1 + additional
      }
      return count
    }

    /// Returns the first non-empty author handle among hidden descendants in DFS order.
    func firstResponderHandle(in hidden: Range<Int>) -> String? {
      guard hidden.lowerBound < hidden.upperBound else { return nil }
      for descendant in dfsOrder[hidden] {
        if let handle = nodes[descendant].item.authorHandle?.trimmingCharacters(in: .whitespacesAndNewlines),
          !handle.isEmpty
        {
          return handle
        }
      }
      return nil
    }

    func isLastSibling(_ index: Int) -> Bool {
      if let parent = nodes[index].parent {
        return nodes[parent].children.last == index
      }
      if nodes[index].item.isAutomatedFunnel {
        return funnelRoots.last == index
      }
      return visibleRoots.last == index
    }
  }

  fileprivate struct BranchEmitter {
    let mode: ThreadLayoutMode
    let maxIndentLevels: Int
    let collapsedBranchIDs: Set<String>

    func appendRows(forRoots selectedRoots: [Int], in forest: Forest, into rows: inout [ThreadRow]) {
      var railStack: [(continues: Bool, ownerID: String)] = []
      if mode == .tree {
        railStack.reserveCapacity(min(maxIndentLevels, forest.nodes.count))
      }
      for root in selectedRoots {
        switch mode {
        case .linear:
          appendLinearBranch(root, forest: forest, into: &rows)
        case .tree:
          appendTreeNode(
            TreeNodeVisit(index: root, level: 0, isLast: forest.isLastSibling(root), isLinearContinuation: false),
            railStack: &railStack,
            forest: forest,
            into: &rows
          )
        }
      }
    }

    // MARK: Tree

    private func collapsedTreeBranchRows(
      _ visit: TreeNodeVisit,
      railStack: [(continues: Bool, ownerID: String)],
      forest: Forest
    ) -> [ThreadRow] {
      let node = forest.nodes[visit.index]
      let item = node.item
      let hiddenRange = (forest.tin[visit.index] + 1)..<forest.tout[visit.index]
      let hiddenCount = forest.readMoreCount(for: visit.index, hidden: hiddenRange)
      let firstResponder = forest.firstResponderHandle(in: hiddenRange)
      let isSingleLinear = node.children.count == 1 && item.moreReplies == 0
      let chipLevel = isSingleLinear ? visit.level : visit.level + 1
      let chipRails = isSingleLinear ? railStack : railStack + [(continues: false, ownerID: item.id)]
      let parentRow = ThreadRow(
        id: item.id, kind: item.tombstoneReason.map(ThreadRow.Kind.tombstone) ?? .reply,
        depth: node.depth, parentID: node.parent.map { forest.nodes[$0].item.id },
        indentLevel: visit.level, continuingRails: railStack.map(\.continues),
        railOwnerIDs: railStack.map(\.ownerID), lineIn: node.parent != nil, lineOut: true,
        isLastSibling: visit.isLast, startsBranch: node.parent == nil,
        mode: .tree, isLinearContinuation: visit.isLinearContinuation
      )
      let chipRow = ThreadRow(
        id: ThreadRowBuilder.collapsedBranchID(for: item.id),
        kind: .collapsedBranch(
          parentID: item.id, hiddenCount: max(1, hiddenCount), firstResponderHandle: firstResponder
        ),
        depth: node.depth + 1, parentID: item.id, indentLevel: chipLevel,
        continuingRails: chipRails.map(\.continues), railOwnerIDs: chipRails.map(\.ownerID),
        lineIn: true, lineOut: false, isLastSibling: true, startsBranch: false,
        mode: .tree, isLinearContinuation: isSingleLinear
      )
      return [parentRow, chipRow]
    }

    private func appendTreeNode(
      _ visit: TreeNodeVisit,
      railStack: inout [(continues: Bool, ownerID: String)],
      forest: Forest,
      into rows: inout [ThreadRow]
    ) {
      let node = forest.nodes[visit.index]
      let item = node.item
      let start = forest.tin[visit.index]
      let end = forest.tout[visit.index]

      if ((end - start > 1) || item.moreReplies > 0) && collapsedBranchIDs.contains(item.id) {
        rows.append(contentsOf: collapsedTreeBranchRows(visit, railStack: railStack, forest: forest))
        return
      }

      let hasSingleLinearChild = node.children.count == 1 && item.moreReplies == 0
      let showsChildren = hasSingleLinearChild || (visit.level + 1 <= maxIndentLevels)
      let children = showsChildren ? node.children : []
      let readMoreCount =
        showsChildren ? item.moreReplies : forest.readMoreCount(for: visit.index, hidden: (start + 1)..<end)
      let hasReadMore = readMoreCount > 0

      rows.append(
        ThreadRow(
          id: item.id, kind: item.tombstoneReason.map(ThreadRow.Kind.tombstone) ?? .reply,
          depth: node.depth, parentID: node.parent.map { forest.nodes[$0].item.id },
          indentLevel: visit.level, continuingRails: railStack.map(\.continues),
          railOwnerIDs: railStack.map(\.ownerID), lineIn: node.parent != nil,
          lineOut: !children.isEmpty || hasReadMore, isLastSibling: visit.isLast,
          startsBranch: node.parent == nil, mode: .tree, isLinearContinuation: visit.isLinearContinuation
        ))

      emitTreeChildren(
        TreeChildrenEmission(
          visit: visit, children: children,
          hasSingleLinearChild: hasSingleLinearChild, readMoreCount: readMoreCount
        ),
        railStack: &railStack,
        forest: forest,
        into: &rows
      )
    }

    private func emitTreeChildren(
      _ emission: TreeChildrenEmission,
      railStack: inout [(continues: Bool, ownerID: String)],
      forest: Forest,
      into rows: inout [ThreadRow]
    ) {
      let visit = emission.visit
      let children = emission.children
      let readMoreCount = emission.readMoreCount
      let node = forest.nodes[visit.index]
      let item = node.item
      let hasReadMore = readMoreCount > 0

      if emission.hasSingleLinearChild, let onlyChild = children.first {
        let next = TreeNodeVisit(index: onlyChild, level: visit.level, isLast: true, isLinearContinuation: true)
        appendTreeNode(next, railStack: &railStack, forest: forest, into: &rows)
        return
      }

      let branches = (children.count + (hasReadMore ? 1 : 0)) >= 2
      for (position, child) in children.enumerated() {
        let childIsLast = position == children.count - 1 && !hasReadMore
        if branches {
          railStack.append((continues: !childIsLast, ownerID: item.id))
          let next = TreeNodeVisit(
            index: child, level: visit.level + 1, isLast: childIsLast, isLinearContinuation: false
          )
          appendTreeNode(next, railStack: &railStack, forest: forest, into: &rows)
          railStack.removeLast()
        } else {
          let next = TreeNodeVisit(
            index: child, level: visit.level, isLast: childIsLast, isLinearContinuation: true
          )
          appendTreeNode(next, railStack: &railStack, forest: forest, into: &rows)
        }
      }

      if hasReadMore {
        railStack.append((continues: false, ownerID: item.id))
        rows.append(
          ThreadRow(
            id: ThreadRowBuilder.readMoreID(after: item.id),
            kind: .readMore(count: readMoreCount, target: item.uri),
            depth: node.depth + 1, parentID: item.id, indentLevel: visit.level + 1,
            continuingRails: railStack.map(\.continues), railOwnerIDs: railStack.map(\.ownerID),
            lineIn: true, lineOut: false, isLastSibling: true, startsBranch: false, mode: .tree
          ))
        railStack.removeLast()
      }
    }
  }
}

extension ThreadRowBuilder.BranchEmitter {
  // MARK: Linear

  fileprivate func collectLinearBranch(
    _ root: Int, forest: ThreadRowBuilder.Forest, hiddenStart: inout Int
  ) -> (visible: [Int], collapsedInfo: [Int: LinearCollapsedInfo]) {
    let branchStart = forest.tin[root]
    let branchEnd = forest.tout[root]

    // The OP's own continuation is never truncated; everyone else's
    // replies share the per-branch budget. Collapsing any reply hides its
    // descendants behind a single summary row.
    var visible: [Int] = []
    visible.reserveCapacity(min(branchEnd - branchStart, ThreadReplyGeometry.linearBranchPostLimit + 4))
    var collapsedInfo: [Int: LinearCollapsedInfo] = [:]
    var budget = ThreadReplyGeometry.linearBranchPostLimit
    var cursor = branchStart

    while cursor < branchEnd {
      let index = forest.dfsOrder[cursor]
      let node = forest.nodes[index]
      if node.item.isOpThread {
        visible.append(index)
      } else if budget > 0 {
        visible.append(index)
        budget -= 1
      } else {
        break
      }

      let nodeStart = forest.tin[index]
      let nodeEnd = forest.tout[index]
      let hasDescendants = (nodeEnd - nodeStart > 1) || node.item.moreReplies > 0
      if hasDescendants && collapsedBranchIDs.contains(node.item.id) {
        let hiddenRange = (nodeStart + 1)..<nodeEnd
        let hiddenCount = forest.readMoreCount(for: index, hidden: hiddenRange)
        collapsedInfo[index] = LinearCollapsedInfo(
          hiddenCount: max(1, hiddenCount),
          firstResponderHandle: forest.firstResponderHandle(in: hiddenRange)
        )
        cursor = nodeEnd
      } else {
        cursor += 1
      }
    }

    hiddenStart = cursor
    return (visible, collapsedInfo)
  }

  fileprivate func appendLinearBranch(
    _ root: Int, forest: ThreadRowBuilder.Forest, into rows: inout [ThreadRow]
  ) {
    let branchEnd = forest.tout[root]
    var hiddenStart = branchEnd
    let (visible, collapsedInfoByNode) = collectLinearBranch(
      root, forest: forest, hiddenStart: &hiddenStart)
    let firstHidden = hiddenStart < branchEnd ? forest.dfsOrder[hiddenStart] : nil

    // Read more opens the post whose thread reveals what was left out, and
    // counts only the replies that post's thread shows.
    let readMoreTarget = firstHidden.flatMap { forest.nodes[$0].parent } ?? visible.last
    let readMoreCount: Int
    if let target = readMoreTarget, collapsedInfoByNode[target] == nil {
      let lo = max(hiddenStart, forest.tin[target] + 1)
      let hi = min(branchEnd, forest.tout[target])
      readMoreCount = forest.readMoreCount(for: target, hidden: min(lo, hi)..<hi)
    } else {
      readMoreCount = 0
    }
    let readMoreConnects = readMoreTarget == visible.last && readMoreCount > 0

    for (position, index) in visible.enumerated() {
      let node = forest.nodes[index]
      let isLastVisible = position == visible.count - 1
      let isCollapsed = collapsedInfoByNode[index] != nil
      let prevCollapsed = position > 0 && collapsedInfoByNode[visible[position - 1]] != nil
      let nextIsChild = !isCollapsed && !isLastVisible && forest.nodes[visible[position + 1]].parent == index
      rows.append(
        ThreadRow(
          id: node.item.id,
          kind: node.item.tombstoneReason.map(ThreadRow.Kind.tombstone) ?? .reply,
          depth: node.depth,
          parentID: node.parent.map { forest.nodes[$0].item.id },
          indentLevel: 0,
          continuingRails: [],
          lineIn: position > 0 && !prevCollapsed && node.parent == visible[position - 1],
          lineOut: isCollapsed || nextIsChild || (isLastVisible && readMoreConnects),
          isLastSibling: forest.isLastSibling(index),
          startsBranch: position == 0,
          mode: .linear
        ))

      if let info = collapsedInfoByNode[index] {
        rows.append(
          ThreadRow(
            id: ThreadRowBuilder.collapsedBranchID(for: node.item.id),
            kind: .collapsedBranch(
              parentID: node.item.id,
              hiddenCount: info.hiddenCount,
              firstResponderHandle: info.firstResponderHandle
            ),
            depth: node.depth + 1,
            parentID: node.item.id,
            indentLevel: 0,
            continuingRails: [],
            lineIn: true,
            lineOut: false,
            isLastSibling: true,
            startsBranch: false,
            mode: .linear
          ))
      }
    }

    if readMoreCount > 0, let target = readMoreTarget, let last = visible.last {
      let targetItem = forest.nodes[target].item
      rows.append(
        ThreadRow(
          id: ThreadRowBuilder.readMoreID(after: forest.nodes[last].item.id),
          kind: .readMore(count: readMoreCount, target: targetItem.uri),
          depth: forest.nodes[target].depth + 1,
          parentID: targetItem.id,
          indentLevel: 0,
          continuingRails: [],
          lineIn: readMoreConnects,
          lineOut: false,
          isLastSibling: true,
          startsBranch: false,
          mode: .linear
        ))
    }
  }
}

// MARK: - Prefilled anchor

extension ThreadRowBuilder {
  /// The anchor row for a post shown before its thread has loaded (P080).
  ///
  /// It matches the anchor row `build` makes for the same post once the thread arrives
  /// with the post's parent as a post, so the diffable item keeps its identity and the
  /// anchor cell is updated in place instead of being rebuilt. A parent that loads as a
  /// tombstone ends the line differently and replaces the cell, which is rare.
  static func prefilledAnchorRow(for post: AppBskyFeedDefs.PostView, mode: ThreadLayoutMode) -> ThreadRow {
    var parentID: String?
    if let feedPost = post.record.decoded(AppBskyFeedPost.self) {
      let postURI = post.uri.uriString()
      let candidateParent = feedPost.reply?.parent.uri.uriString()
      let candidateRoot = feedPost.reply?.root.uri.uriString()
      if candidateParent != postURI && candidateRoot != postURI {
        parentID = candidateParent
      }
    }
    return ThreadRow(
      id: post.uri.uriString(),
      kind: .anchor,
      depth: 0,
      parentID: parentID,
      indentLevel: 0,
      continuingRails: [],
      lineIn: parentID != nil,
      lineOut: false,
      isLastSibling: true,
      startsBranch: false,
      mode: mode
    )
  }
}

// MARK: - Petrel adapters

extension ThreadRowBuilder.Item {
  init(_ threadItem: AppBskyUnspeccedGetPostThreadV2.ThreadItem) {
    self.init(threadItem, moderationPolicy: nil)
  }

  init(
    _ threadItem: AppBskyUnspeccedGetPostThreadV2.ThreadItem,
    moderationPolicy: ModerationPolicy?,
    viewerDID: String? = nil,
    now: Date = Date()
  ) {
    let content: Content
    let isAutomatedFunnel: Bool
    switch threadItem.value {
    case .appBskyUnspeccedDefsThreadItemPost(let itemPost):
      var recordParentID: String?
      if let feedPost = itemPost.post.record.decoded(AppBskyFeedPost.self) {
        let postURI = itemPost.post.uri.uriString()
        let parentURI = feedPost.reply?.parent.uri.uriString()
        let rootURI = feedPost.reply?.root.uri.uriString()
        if parentURI == postURI || rootURI == postURI {
          recordParentID = postURI
        } else {
          recordParentID = parentURI
        }
      }
      content = .post(
        recordParentID: recordParentID,
        isOpThread: itemPost.opThread,
        moreReplies: itemPost.moreReplies,
        moreParents: itemPost.moreParents,
        authorHandle: itemPost.post.author.handle.description
      )
      isAutomatedFunnel =
        threadItem.depth > 0
        && AutomatedFunnelLabelPolicy.shouldSinkThreadReply(
          post: itemPost.post,
          policy: moderationPolicy,
          viewerDID: viewerDID,
          now: now
        )
    case .appBskyUnspeccedDefsThreadItemBlocked:
      content = .tombstone(.blocked)
      isAutomatedFunnel = false
    case .appBskyUnspeccedDefsThreadItemNotFound:
      content = .tombstone(.notFound)
      isAutomatedFunnel = false
    case .appBskyUnspeccedDefsThreadItemNoUnauthenticated:
      content = .tombstone(.noUnauthenticated)
      isAutomatedFunnel = false
    case .unexpected:
      content = .tombstone(.unexpected)
      isAutomatedFunnel = false
    }
    self.init(
      uri: threadItem.uri,
      depth: threadItem.depth,
      content: content,
      isAutomatedFunnel: isAutomatedFunnel
    )
  }
}

extension AppBskyUnspeccedGetPostThreadV2.ThreadItem {
  /// Re-expresses a `getPostThreadOtherV2` item in the main thread's item
  /// type so both lists share one rendering path.
  init(otherItem: AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem) {
    let value: AppBskyUnspeccedGetPostThreadV2.ThreadItemValueUnion
    switch otherItem.value {
    case .appBskyUnspeccedDefsThreadItemPost(let itemPost):
      value = .appBskyUnspeccedDefsThreadItemPost(itemPost)
    case .unexpected(let container):
      value = .unexpected(container)
    }
    self.init(uri: otherItem.uri, depth: otherItem.depth, value: value)
  }

  /// A thread item for a reply the viewer just posted, before the AppView
  /// returns it.
  init(optimisticReply post: AppBskyFeedDefs.PostView, depth: Int) {
    self.init(
      uri: post.uri,
      depth: depth,
      value: .appBskyUnspeccedDefsThreadItemPost(
        AppBskyUnspeccedDefs.ThreadItemPost(
          post: post,
          moreParents: false,
          moreReplies: 0,
          opThread: false,
          opThreadPostIndex: nil,
          opThreadPostCount: nil,
          hiddenByThreadgate: false,
          mutedByViewer: false
        ))
    )
  }

  var post: AppBskyFeedDefs.PostView? {
    guard case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = value else { return nil }
    return itemPost.post
  }
}
