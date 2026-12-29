//
//  ThreadReplyLayout.swift
//  Catbird
//

import CoreGraphics
import Petrel

// MARK: - Layout Mode

/// The two thread presentations offered by the thread options menu.
enum ThreadLayoutMode: String, Hashable, Sendable {
  /// Every post sits at the same indent and each top-level reply shows a
  /// single short chain beneath it.
  case linear
  /// Replies indent under their parent and hang off the parent's rail.
  case tree

  init(threadedReplies: Bool) {
    self = threadedReplies ? .tree : .linear
  }

  /// `below` for `getPostThreadV2`.
  var fetchDepth: Int {
    switch self {
    case .linear: 10
    case .tree: 6
    }
  }

  /// `branchingFactor` for `getPostThreadV2`; `nil` keeps the AppView default.
  var fetchBranchingFactor: Int? {
    switch self {
    case .linear: 1
    case .tree: nil
    }
  }
}

// MARK: - Geometry

/// Every length used to place avatars and draw thread connectors.
///
/// Rows never measure each other: each row derives its avatar frame from
/// these constants and draws only its own connector pieces, so lines meet
/// across cell boundaries by construction.
enum ThreadReplyGeometry {
  /// Leading distance from the row edge to a depth-0 avatar.
  static let rowInset: CGFloat = Space.lg
  static let lineWidth: CGFloat = Space.hairline
  /// Gap between a connector's end and the avatar it points at.
  static let lineGap: CGFloat = Space.xs
  /// Top/bottom padding of a row that neither connects upward nor starts a branch.
  static let rowSpacing: CGFloat = Space.sm
  /// Top padding of a row that connects upward or starts a branch. For a
  /// connected row this is the band the incoming line crosses.
  static let connectedTopSpacing: CGFloat = Space.md

  static let linearAvatarSize: CGFloat = AvatarSize.lg
  static let treeAvatarSize: CGFloat = AvatarSize.sm
  /// Horizontal distance from a parent's rail to its child's avatar edge.
  static let elbowRun: CGFloat = AvatarSize.sm / 2
  static let indentStep: CGFloat = treeAvatarSize
  static let elbowRadius: CGFloat = Radius.sm.value

  /// Posts shown per linear branch before a "Show more replies" row.
  static let linearBranchPostLimit = 3
  static let compactMaxIndentLevels = 5
  static let regularMaxIndentLevels = 8

  /// `PostView` centres its avatar in a column `Space.xs` wider than the avatar and
  /// pads that column by `Space.hairline`, so the avatar sits `Space.xs` (`4pt`) in from the view's edge.
  static let postAvatarLeadingInset: CGFloat = Space.xs
  /// Distance from an avatar's trailing edge to `PostView`'s text column.
  static let postTextSpacing: CGFloat = Space.md
  /// Distance from an avatar's trailing edge to `PostView`'s name and text.
  static let postNameSpacing: CGFloat = Space.md
  /// `PostView` pads its header, options button included, by this much on both sides.
  static let postHeaderInset: CGFloat = Space.xs
  /// Padding around `PostView`'s options glyph.
  static let postOptionsGlyphPadding: CGFloat = Space.sm
  /// Height of the label area in read-more rows.
  static let readMoreHeight: CGFloat = ControlHeight.sm
  /// Visual height of a collapsed branch summary strip.
  static let collapsedBranchHeight: CGFloat = ControlHeight.md

  /// x of the vertical line through every linear-mode avatar.
  static var linearLineX: CGFloat { rowInset + linearAvatarSize / 2 }

  /// Top of the anchor post's avatar inside its cell.
  static let anchorAvatarTop: CGFloat = connectedTopSpacing

  static func maxIndentLevels(isRegularWidth: Bool) -> Int {
    isRegularWidth ? regularMaxIndentLevels : compactMaxIndentLevels
  }

  /// x of the rail drawn beneath the avatar of a tree row at `level`.
  static func railX(level: Int) -> CGFloat {
    rowInset + CGFloat(level) * indentStep + elbowRun
  }
}

// MARK: - Rows

/// One visible item in a thread: a post, a tombstone, or a control row.
///
/// Rows carry their full connector state, so a cell renders from its row
/// alone. `mode` participates in equality so a layout change reconfigures
/// every cell.
struct ThreadRow: Hashable, Sendable, Identifiable {
  enum TombstoneReason: Hashable, Sendable {
    case blocked
    case notFound
    case noUnauthenticated
    case unexpected
  }

  enum Kind: Hashable, Sendable {
    /// Ancestors above the first loaded one exist but were not fetched.
    case readMoreUp
    /// Cyclic or self-referential parent chain collapsed into a single notice.
    case collapsedCycle(collapsedCount: Int)
    case ancestor
    case anchor
    case reply
    case tombstone(TombstoneReason)
    /// Replies that are not rendered inline; `target` is the post that shows them.
    case readMore(count: Int, target: ATProtocolURI)
    /// Replies the AppView ranks as low quality, available on request.
    case showOtherReplies
    /// Sunk replies from `automated-funnel` accounts, collapsed behind a tappable disclosure row.
    case automatedFunnelDisclosure(count: Int, isExpanded: Bool)
    /// Descendants of a user-collapsed reply branch, rendered as a compact semantic summary chip.
    case collapsedBranch(parentID: String, hiddenCount: Int, firstResponderHandle: String? = nil)
  }

  let id: String
  let kind: Kind
  /// API depth: negative for ancestors, 0 for the anchor, 1+ for replies.
  let depth: Int
  let parentID: String?
  /// Tree: `depth - 1`, bounded by the indent cap (read-more rows sit one
  /// level below their parent). Linear: always 0.
  let indentLevel: Int
  /// Tree: one entry per ancestor level; `true` when that level's rail runs
  /// the full height of this row because a later sibling still hangs off it.
  let continuingRails: [Bool]
  /// Tree: parallel to `continuingRails`; row ID of the ancestor owning each level's rail.
  let railOwnerIDs: [String]
  /// A connector enters this row from its parent.
  let lineIn: Bool
  /// A connector leaves this row towards the next row.
  let lineOut: Bool
  let isLastSibling: Bool
  /// First row of a top-level reply branch; drawn with a divider above it.
  let startsBranch: Bool
  /// Tree: `true` when this row is a single-child linear continuation kept at its
  /// parent's `indentLevel` (`indentLevel + 0`) connected by a straight vertical rail.
  let isLinearContinuation: Bool
  let mode: ThreadLayoutMode
  private let cachedHash: Int

  init(
    id: String,
    kind: Kind,
    depth: Int,
    parentID: String?,
    indentLevel: Int,
    continuingRails: [Bool],
    railOwnerIDs: [String] = [],
    lineIn: Bool,
    lineOut: Bool,
    isLastSibling: Bool,
    startsBranch: Bool,
    mode: ThreadLayoutMode,
    isLinearContinuation: Bool = false
  ) {
    self.id = id
    self.kind = kind
    self.depth = depth
    self.parentID = parentID
    self.indentLevel = indentLevel
    self.continuingRails = continuingRails
    self.railOwnerIDs = railOwnerIDs
    self.lineIn = lineIn
    self.lineOut = lineOut
    self.isLastSibling = isLastSibling
    self.startsBranch = startsBranch
    self.isLinearContinuation = isLinearContinuation
    self.mode = mode

    var hasher = Hasher()
    hasher.combine(id)
    hasher.combine(kind)
    hasher.combine(depth)
    hasher.combine(parentID)
    hasher.combine(indentLevel)
    hasher.combine(continuingRails)
    hasher.combine(railOwnerIDs)
    hasher.combine(lineIn)
    hasher.combine(lineOut)
    hasher.combine(startsBranch)
    hasher.combine(isLinearContinuation)
    hasher.combine(mode)
    self.cachedHash = hasher.finalize()
  }

  var isPost: Bool {
    switch kind {
    case .ancestor, .anchor, .reply: true
    case .readMoreUp, .collapsedCycle, .tombstone, .readMore, .showOtherReplies,
      .automatedFunnelDisclosure, .collapsedBranch:
      false
    }
  }

  /// Reply-side rows in tree mode use the compact avatar and indentation;
  /// ancestors and the anchor keep the linear geometry in both modes.
  var usesTreeGeometry: Bool {
    guard mode == .tree, depth > 0 else { return false }
    switch kind {
    case .reply, .tombstone, .readMore, .collapsedBranch: return true
    case .readMoreUp, .collapsedCycle, .ancestor, .anchor, .showOtherReplies, .automatedFunnelDisclosure: return false
    }
  }

  static func == (lhs: ThreadRow, rhs: ThreadRow) -> Bool {
    lhs.cachedHash == rhs.cachedHash
      && lhs.id == rhs.id
      && lhs.kind == rhs.kind
      && lhs.depth == rhs.depth
      && lhs.parentID == rhs.parentID
      && lhs.indentLevel == rhs.indentLevel
      && lhs.continuingRails == rhs.continuingRails
      && lhs.railOwnerIDs == rhs.railOwnerIDs
      && lhs.lineIn == rhs.lineIn
      && lhs.lineOut == rhs.lineOut
      && lhs.startsBranch == rhs.startsBranch
      && lhs.isLinearContinuation == rhs.isLinearContinuation
      && lhs.mode == rhs.mode
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(cachedHash)
  }
}

/// Frames and connector endpoints for one row, derived once from its `ThreadRow`.
struct ThreadRowMetrics: Equatable, Sendable {
  let row: ThreadRow
  let topPadding: CGFloat
  let bottomPadding: CGFloat
  /// Diameter of the avatar, or height of the box a connector points at in
  /// rows without an avatar.
  let markerSize: CGFloat
  /// Leading edge of the avatar (or of the label/card in non-post rows).
  let markerLeading: CGFloat
  let markerTop: CGFloat
  let markerCenterY: CGFloat
  /// Leading edge of the row's content view. `PostView` insets its own avatar,
  /// so post rows start that much earlier.
  let contentLeading: CGFloat
  /// x of the line that leaves this row towards its children.
  let outgoingLineX: CGFloat
  /// x of the line that enters this row from its parent.
  let incomingLineX: CGFloat
  /// Whether the incoming line bends into the marker instead of dropping
  /// straight onto it.
  let incomingLineBends: Bool
  /// Tombstone cards span the row, so linear lines meet their top edge.
  private let isCardRow: Bool

  init(row: ThreadRow) {
    self.row = row
    let isPost = row.isPost
    let usesTree = row.usesTreeGeometry
    let topPad = (row.lineIn || row.startsBranch)
      ? ThreadReplyGeometry.connectedTopSpacing
      : ThreadReplyGeometry.rowSpacing
    self.topPadding = topPad
    self.bottomPadding = ThreadReplyGeometry.rowSpacing

    let mSize = Self.resolvedMarkerSize(for: row.kind, usesTree: usesTree)
    let mLeading = Self.resolvedMarkerLeading(for: row, usesTree: usesTree)
    self.markerSize = mSize
    self.markerLeading = mLeading

    let avatarScale: PostAvatarScale = usesTree ? .tree : .regular
    let mTop = isPost ? topPad + avatarScale.columnTopPadding : topPad
    self.markerTop = mTop
    self.markerCenterY = mTop + mSize / 2
    self.contentLeading = isPost ? mLeading - avatarScale.avatarLeadingInset : mLeading
    self.outgoingLineX = usesTree
      ? ThreadReplyGeometry.railX(level: row.indentLevel)
      : ThreadReplyGeometry.linearLineX
    let inLineX: CGFloat
    if usesTree {
      if row.isLinearContinuation {
        inLineX = ThreadReplyGeometry.railX(level: row.indentLevel)
      } else if row.indentLevel > 0 {
        inLineX = ThreadReplyGeometry.railX(level: row.indentLevel - 1)
      } else {
        inLineX = ThreadReplyGeometry.railX(level: 0)
      }
    } else {
      inLineX = ThreadReplyGeometry.linearLineX
    }
    self.incomingLineX = inLineX
    self.incomingLineBends = !row.isLinearContinuation && abs(inLineX - (mLeading + mSize / 2)) > 0.5
    self.isCardRow = Self.isCardKind(row.kind)
  }

  private static func resolvedMarkerSize(for kind: ThreadRow.Kind, usesTree: Bool) -> CGFloat {
    switch kind {
    case .readMore, .readMoreUp, .showOtherReplies:
      return ThreadReplyGeometry.readMoreHeight
    case .collapsedBranch:
      return ThreadReplyGeometry.collapsedBranchHeight
    case .ancestor, .anchor, .reply, .tombstone, .collapsedCycle, .automatedFunnelDisclosure:
      return usesTree ? ThreadReplyGeometry.treeAvatarSize : ThreadReplyGeometry.linearAvatarSize
    }
  }

  private static func resolvedMarkerLeading(for row: ThreadRow, usesTree: Bool) -> CGFloat {
    if usesTree {
      return ThreadReplyGeometry.rowInset + CGFloat(row.indentLevel) * ThreadReplyGeometry.indentStep
    }
    switch row.kind {
    case .readMore, .readMoreUp, .collapsedBranch:
      return ThreadReplyGeometry.rowInset + ThreadReplyGeometry.linearAvatarSize
        + ThreadReplyGeometry.postTextSpacing
    case .ancestor, .anchor, .reply, .tombstone, .collapsedCycle, .showOtherReplies, .automatedFunnelDisclosure:
      return ThreadReplyGeometry.rowInset
    }
  }

  private static func isCardKind(_ kind: ThreadRow.Kind) -> Bool {
    switch kind {
    case .tombstone, .collapsedCycle, .automatedFunnelDisclosure:
      return true
    default:
      return false
    }
  }

  /// y where the outgoing line starts, given the row's rendered height.
  func outgoingLineStartY(rowHeight: CGFloat) -> CGFloat {
    if isCardRow {
      return rowHeight - bottomPadding + ThreadReplyGeometry.lineGap
    }
    return markerTop + markerSize + ThreadReplyGeometry.lineGap
  }
}
