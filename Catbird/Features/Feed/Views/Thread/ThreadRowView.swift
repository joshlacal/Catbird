//
//  ThreadRowView.swift
//  Catbird
//

import CatbirdShared
import Petrel
import SwiftUI

// MARK: - Row

/// Renders one `ThreadRow` (everything except the anchor post) together with
/// the connector pieces that row owns. Shared by the iOS collection view cells
/// and the macOS SwiftUI thread.
///
/// Thread items and profiles are several KB inline, and Debug builds reserve a
/// stack slot for every view temporary a body builds. So the row keeps them in
/// `EquatableBox`es and renders posts and tombstones through small child views,
/// which keeps every value this body handles to a few hundred bytes.
struct ThreadRowView: View {
  let row: ThreadRow
  /// The thread item behind tombstone rows. Post items never become tombstones
  /// (`ThreadRowBuilder`), so for them only `itemPost` is kept.
  private let threadItem: EquatableBox<AppBskyUnspeccedGetPostThreadV2.ThreadItem>?
  /// The item's post, extracted once so the post row borrows it instead of
  /// copying it out of the item's union on every render.
  private let itemPost: EquatableBox<AppBskyUnspeccedDefs.ThreadItemPost>?
  /// Author of the row's parent, shown as "in reply to" when the parent is not
  /// the row directly above.
  private let parentAuthor: EquatableBox<AppBskyActorDefs.ProfileViewBasic>?
  @Binding var path: CatbirdNavigationPath
  let appState: AppState
  let visibilityContext: PostVisibilityContext
  let measureRole: MeasureRole?
  /// Loading state of the action behind `.readMoreUp` / `.showOtherReplies`.
  let isActionLoading: Bool
  let onAction: (() -> Void)?
  @Environment(\.catbirdTheme) private var theme

  init(
    row: ThreadRow,
    threadItem: AppBskyUnspeccedGetPostThreadV2.ThreadItem?,
    parentAuthor: AppBskyActorDefs.ProfileViewBasic?,
    path: Binding<CatbirdNavigationPath>,
    appState: AppState,
    visibilityContext: PostVisibilityContext = .public,
    measureRole: MeasureRole? = nil,
    isActionLoading: Bool = false,
    onAction: (() -> Void)? = nil
  ) {
    self.row = row
    if let threadItem {
      if case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = threadItem.value {
        self.itemPost = EquatableBox(itemPost)
        self.threadItem = nil
      } else {
        self.itemPost = nil
        self.threadItem = EquatableBox(threadItem)
      }
    } else {
      self.threadItem = nil
      self.itemPost = nil
    }
    self.parentAuthor = parentAuthor.map { EquatableBox($0) }
    self._path = path
    self.appState = appState
    self.visibilityContext = visibilityContext
    self.measureRole = measureRole
    self.isActionLoading = isActionLoading
    self.onAction = onAction
  }

  private var metrics: ThreadRowMetrics { ThreadRowMetrics(row: row) }

  var body: some View {
    VStack(spacing: 0) {
      if row.startsBranch {
        Divider()
      }
      rowContent
        .modifier(ThreadRowMeasureModifier(role: measureRole))
    }
  }

  private var rowContent: some View {
    let metrics = metrics
    return content
      .padding(.leading, metrics.contentLeading)
      .padding(
        .trailing,
        row.isPost
          ? ThreadReplyGeometry.rowInset - ThreadReplyGeometry.postAvatarLeadingInset
          : ThreadReplyGeometry.rowInset
      )
      .padding(.top, metrics.topPadding)
      .padding(.bottom, metrics.bottomPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(alignment: .topLeading) {
        ThreadRowConnectors(metrics: metrics)
      }
  }

  @ViewBuilder
  private var content: some View {
    switch row.kind {
    case .ancestor, .reply:
      if let itemPost {
        ThreadReplyPostRow(
          itemPost: itemPost,
          parentAuthor: parentAuthor,
          // A connected parent is visible right above; otherwise name it.
          showsReplyTarget: !(row.lineIn || row.depth <= 1),
          isReply: row.kind == .reply,
          usesTreeGeometry: row.usesTreeGeometry,
          indentLevel: row.indentLevel,
          path: $path,
          appState: appState,
          visibilityContext: visibilityContext
        )
      } else {
        tombstoneContent
      }

    case .tombstone:
      tombstoneContent

    case .collapsedCycle(let collapsedCount):
      CatbirdNotice(
        tone: .warning,
        title: Text(
          "Circular reply chain collapsed",
          comment: "Notice title when a cyclic or self-referential parent chain in a thread is collapsed."
        ),
        message: collapsedCycleMessage(count: collapsedCount)
      )
      .accessibilityIdentifier("thread.collapsedCycleNotice")

    case .readMore(let count, let target):
      Button {
        switch visibilityContext {
        case .public:
          path.append(NavigationDestination.post(target))
        case .circle(let circle):
          path.append(NavigationDestination.circlePost(target, circle))
        }
      } label: {
        HStack(spacing: 6) {
          Text("Show \(count) More Replies", comment: "Button to expand nested replies in a thread — variable is the number of additional replies.")
            .appFont(AppTextRole.subheadline)
          Image(systemName: "chevron.forward")
            .appFont(AppTextRole.caption)
        }
        .foregroundStyle(theme.accentText)
        .frame(minHeight: ThreadReplyGeometry.readMoreHeight, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Extend the hit area into the row's padding to reach 44pt without
        // changing the row's height or its connector geometry.
        .contentShape(Rectangle().inset(by: -Self.hitAreaOutset))
      }
      .buttonStyle(.plain)
      .accessibilityHint("Opens this conversation to show more replies")

    case .readMoreUp:
      actionButton(title: "Show Earlier Posts", loadingTitle: "Loading earlier posts…", alignment: .leading)

    case .showOtherReplies:
      actionButton(title: "Show More Replies", loadingTitle: "Loading replies…", alignment: .center)
        .frame(maxWidth: .infinity)

    case .automatedFunnelDisclosure(let count, let isExpanded):
      ThreadAutomatedFunnelDisclosureRow(
        count: count,
        isExpanded: isExpanded,
        onToggle: { onAction?() }
      )

    case .anchor:
      EmptyView()
    }
  }

  private var tombstoneContent: ThreadTombstoneRow {
    ThreadTombstoneRow(threadItem: threadItem, path: $path, appState: appState)
  }

  private func collapsedCycleMessage(count: Int) -> Text {
    if count <= 1 {
      return Text(
        "A self-referential parent post was collapsed so this thread can be viewed safely.",
        comment: "Notice body when a single self-referential parent post in a thread is collapsed."
      )
    }
    return Text(
      "\(count) circular parent posts were collapsed so this thread can be viewed safely.",
      comment: "Notice body when multiple cyclic parent posts in a thread are collapsed."
    )
  }

  /// Extra hit area around compact text controls so they reach the 44pt minimum.
  private static let hitAreaOutset: CGFloat = max(0, (44 - ThreadReplyGeometry.readMoreHeight) / 2)

  private func actionButton(title: LocalizedStringResource, loadingTitle: LocalizedStringResource, alignment: Alignment) -> some View {
    Button {
      onAction?()
    } label: {
      HStack(spacing: 8) {
        Text(isActionLoading ? loadingTitle : title)
          .appFont(AppTextRole.subheadline)
          .fontWeight(.medium)
        if isActionLoading {
          ProgressView()
            .controlSize(.small)
        }
      }
      .foregroundStyle(theme.accentText)
      .frame(minHeight: ThreadReplyGeometry.readMoreHeight)
      .frame(maxWidth: .infinity, alignment: alignment)
      .contentShape(Rectangle().inset(by: -Self.hitAreaOutset))
    }
    .buttonStyle(.plain)
    .disabled(isActionLoading || onAction == nil)
  }
}

/// Applies `.catbirdMeasure(_:)` when a row constrains its own column (iOS collection cells),
/// or expands to fill a parent-constrained container (macOS SwiftUI thread).
private struct ThreadRowMeasureModifier: ViewModifier {
  let role: MeasureRole?

  func body(content: Content) -> some View {
    if let role {
      content.catbirdMeasure(role)
    } else {
      content.frame(maxWidth: .infinity)
    }
  }
}

/// Root post URI for a thread item: the record's reply root, else the post itself.
private func threadRootURI(for post: AppBskyFeedDefs.PostView) -> ATProtocolURI? {
  if let feedPost = post.record.decoded(AppBskyFeedPost.self),
    let root = feedPost.reply?.root.uri {
    return root
  }
  return post.uri
}

// MARK: - Row content

/// A post row's `PostView`. Its own view, so the row's body only holds these
/// few fields; the post view and its modifiers are built in this body alone.
private struct ThreadReplyPostRow: View {
  let itemPost: EquatableBox<AppBskyUnspeccedDefs.ThreadItemPost>
  let parentAuthor: EquatableBox<AppBskyActorDefs.ProfileViewBasic>?
  /// Names the parent as "in reply to" because it is not the row directly above.
  let showsReplyTarget: Bool
  let isReply: Bool
  let usesTreeGeometry: Bool
  let indentLevel: Int
  @Binding var path: CatbirdNavigationPath
  let appState: AppState
  let visibilityContext: PostVisibilityContext
  @Environment(\.isReadOnlyPostPreview) private var isReadOnlyPreview
  @Environment(\.moderationPolicy) private var moderationPolicy

  private var activeSpamWarningLabels: [String] {
    guard isReply else { return [] }
    return AutomatedFunnelLabelPolicy.activeThreadSpamLabels(
      post: itemPost.value.post,
      policy: moderationPolicy,
      viewerDID: appState.userDID
    )
  }

  var body: some View {
    let rootURI = threadRootURI(for: itemPost.value.post)
    let spamLabels = activeSpamWarningLabels
    return VStack(alignment: .leading, spacing: Space.xs) {
      if !spamLabels.isEmpty {
        HStack(spacing: Space.xs) {
          ForEach(spamLabels.prefix(2), id: \.self) { labelVal in
            CatbirdBadge(
              Text(AccountLabelPresentation.builtInName(labelVal)),
              systemImage: "shield.lefthalf.filled",
              tone: .warning
            )
          }
        }
        .padding(.leading, ThreadReplyGeometry.postAvatarLeadingInset)
        .accessibilityIdentifier("thread.replySpamWarningBadge")
      }
      PostView(
        post: itemPost.value.post,
        grandparentAuthor: showsReplyTarget ? parentAuthor?.value : nil,
        isParentPost: false,
        isSelectable: false,
        path: $path,
        appState: appState,
        hasVisibleThreadContext: true,
        avatarScale: usesTreeGeometry ? .tree : .regular,
        visibilityContext: visibilityContext,
        rootPostURI: rootURI,
        rootAuthorDID: rootURI?.authority,
        isReplyHiddenByThreadgate: itemPost.value.hiddenByThreadgate,
        opThreadPostIndex: itemPost.value.opThreadPostIndex,
        opThreadPostCount: itemPost.value.opThreadPostCount
      )
    }
    .catbirdAccessibleContainerAction(
      CatbirdAccessibilityCopy.openPost,
      isEnabled: !isReadOnlyPreview
    ) {
      switch visibilityContext {
      case .public:
        path.append(NavigationDestination.post(itemPost.value.post.uri))
      case .circle(let circle):
        path.append(NavigationDestination.circlePost(itemPost.value.post.uri, circle))
      }
    }
    .accessibilityCustomContent(AccessibilityCustomContentKey("Replying to"), replyingTo, importance: .high)
    .accessibilityCustomContent(AccessibilityCustomContentKey("Reply level"), replyLevel)
  }

  /// Nesting is only drawn with rails, so describe it for VoiceOver.
  private var replyingTo: Text? {
    isReply ? parentAuthor.map { Text(verbatim: "@\($0.value.handle.description)") } : nil
  }

  private var replyLevel: Text? {
    usesTreeGeometry ? Text(indentLevel + 1, format: .number) : nil
  }
}

/// A blocked, missing or unreadable thread item in place of a post.
private struct ThreadTombstoneRow: View {
  let threadItem: EquatableBox<AppBskyUnspeccedGetPostThreadV2.ThreadItem>?
  @Binding var path: CatbirdNavigationPath
  let appState: AppState

  var body: some View {
    if let threadItem {
      switch Self.tombstone(for: threadItem) {
      case .blocked(let relationship, let authorDID):
        ThreadBlockedTombstone(
          relationship: relationship,
          authorDID: authorDID,
          threadItem: threadItem,
          path: $path,
          appState: appState
        )

      case .notFound:
        ThreadNotFoundTombstone(threadItem: threadItem, path: $path, appState: appState)

      case .noUnauthenticated:
        Text("Only visible to signed-in users")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)

      case .circlePlaceholder(let placeholder):
        CircleEncryptedStatusRow(state: placeholder.state, ownerHandle: placeholder.ownerHandle)

      case .unexpected:
        Text("This post can’t be displayed")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
      }
    }
  }

  private enum Tombstone {
    case blocked(BlockRelationship, authorDID: String)
    case notFound
    case noUnauthenticated
    /// An encrypted Circle post that cannot be shown (`CircleThreadOpening`).
    case circlePlaceholder(CircleThreadPlaceholder)
    case unexpected
  }

  /// Reads the item's union in a plain function, so the builder above only
  /// switches over these small values.
  private static func tombstone(
    for threadItem: EquatableBox<AppBskyUnspeccedGetPostThreadV2.ThreadItem>
  ) -> Tombstone {
    switch threadItem.value.value {
    case .appBskyUnspeccedDefsThreadItemBlocked(let blocked):
      return .blocked(BlockRelationship(threadItemBlocked: blocked), authorDID: blocked.author.did.didString())
    case .appBskyUnspeccedDefsThreadItemNotFound, .appBskyUnspeccedDefsThreadItemPost:
      return .notFound
    case .appBskyUnspeccedDefsThreadItemNoUnauthenticated:
      return .noUnauthenticated
    case .unexpected:
      if let placeholder = CircleThreadOpening.placeholder(in: threadItem.value.value) {
        return .circlePlaceholder(placeholder)
      }
      return .unexpected
    }
  }
}

/// The blocked-post card, in its own view so the tombstone's branches stay small.
private struct ThreadBlockedTombstone: View {
  let relationship: BlockRelationship
  let authorDID: String
  let threadItem: EquatableBox<AppBskyUnspeccedGetPostThreadV2.ThreadItem>
  @Binding var path: CatbirdNavigationPath
  let appState: AppState

  var body: some View {
    BlockedContentCard(
      relationship: relationship,
      authorDid: authorDID,
      postUri: threadItem.value.uri,
      variant: .thread,
      path: $path
    )
    .applyAppStateEnvironment(appState)
  }
}

/// The not-found tombstone, in its own view so the tombstone's branches stay small.
private struct ThreadNotFoundTombstone: View {
  let threadItem: EquatableBox<AppBskyUnspeccedGetPostThreadV2.ThreadItem>
  @Binding var path: CatbirdNavigationPath
  let appState: AppState

  var body: some View {
    PostNotFoundView(uri: threadItem.value.uri, reason: .notFound, path: $path)
      .applyAppStateEnvironment(appState)
  }
}

// MARK: - Connectors

/// The connector pieces one row owns: rails of ancestors that continue past
/// it, the line or elbow entering it, and the line leaving it. Every x is a
/// fixed geometry value, so neighbouring rows meet without measuring each other.
struct ThreadRowConnectors: View {
  let metrics: ThreadRowMetrics

  var body: some View {
    ThreadRowConnectorShape(metrics: metrics)
      .stroke(
        Color.secondary.opacity(0.4),
        style: StrokeStyle(lineWidth: ThreadReplyGeometry.lineWidth, lineCap: .butt, lineJoin: .round)
      )
      .flipsForRightToLeftLayoutDirection(true)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

private struct ThreadRowConnectorShape: Shape {
  let metrics: ThreadRowMetrics

  func path(in rect: CGRect) -> Path {
    let height = rect.height
    let row = metrics.row
    var path = Path()

    for (level, continues) in row.continuingRails.enumerated() where continues {
      let railX = ThreadReplyGeometry.railX(level: level)
      path.move(to: CGPoint(x: railX, y: 0))
      path.addLine(to: CGPoint(x: railX, y: height))
    }

    if row.lineIn {
      let lineX = metrics.incomingLineX
      if metrics.incomingLineBends {
        let elbowY = metrics.markerCenterY
        let endX = metrics.markerLeading - ThreadReplyGeometry.lineGap
        let radius = min(ThreadReplyGeometry.elbowRadius, max(0, endX - lineX), elbowY)
        path.move(to: CGPoint(x: lineX, y: 0))
        path.addLine(to: CGPoint(x: lineX, y: elbowY - radius))
        path.addQuadCurve(to: CGPoint(x: lineX + radius, y: elbowY), control: CGPoint(x: lineX, y: elbowY))
        path.addLine(to: CGPoint(x: endX, y: elbowY))
      } else {
        path.move(to: CGPoint(x: lineX, y: 0))
        path.addLine(to: CGPoint(x: lineX, y: max(0, metrics.markerTop - ThreadReplyGeometry.lineGap)))
      }
    }

    if row.lineOut {
      let lineX = metrics.outgoingLineX
      let startY = metrics.outgoingLineStartY(rowHeight: height)
      if startY < height {
        path.move(to: CGPoint(x: lineX, y: startY))
        path.addLine(to: CGPoint(x: lineX, y: height))
      }
    }

    return path
  }
}

// MARK: - Anchor

/// The anchor post with the line entering its avatar from the ancestor above.
///
/// The main post view pins its avatar to its top edge, 6pt in from its leading
/// edge, so this padding puts the avatar on the linear line x and at
/// `ThreadReplyGeometry.anchorAvatarTop`. Replies below draw their own branch
/// divider, so the anchor has none.
struct ThreadAnchorPostView: View {
  /// Boxed: the post is about 3 KB inline, and this view and its body would
  /// otherwise carry a copy of it.
  private let post: EquatableBox<AppBskyFeedDefs.PostView>
  let showsLineFromParent: Bool
  @Binding var path: CatbirdNavigationPath
  let appState: AppState
  let visibilityContext: PostVisibilityContext
  let opThreadPostIndex: Int?
  let opThreadPostCount: Int?

  init(
    post: AppBskyFeedDefs.PostView,
    showsLineFromParent: Bool,
    path: Binding<CatbirdNavigationPath>,
    appState: AppState,
    visibilityContext: PostVisibilityContext = .public,
    opThreadPostIndex: Int? = nil,
    opThreadPostCount: Int? = nil
  ) {
    self.post = EquatableBox(post)
    self.showsLineFromParent = showsLineFromParent
    self._path = path
    self.appState = appState
    self.visibilityContext = visibilityContext
    self.opThreadPostIndex = opThreadPostIndex
    self.opThreadPostCount = opThreadPostCount
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ThreadViewMainPostView(
        post: post,
        showLine: false,
        path: $path,
        appState: appState,
        visibilityContext: visibilityContext,
        opThreadPostIndex: opThreadPostIndex,
        opThreadPostCount: opThreadPostCount
      )

      AskCatbirdThreadDigestCard(
        post: post.value,
        visibilityContext: visibilityContext,
        opThreadPostCount: opThreadPostCount,
        path: $path
      )
    }
    .padding(.horizontal, ThreadReplyGeometry.rowInset - ThreadReplyGeometry.postAvatarLeadingInset)
    .padding(.top, ThreadReplyGeometry.anchorAvatarTop)
    .padding(.bottom, ThreadReplyGeometry.postAvatarLeadingInset)
    .background(alignment: .topLeading) {
      ThreadAnchorLineIn(isVisible: showsLineFromParent)
    }
  }
}

/// The line that enters the anchor post's avatar from the ancestor above.
struct ThreadAnchorLineIn: View {
  let isVisible: Bool

  var body: some View {
    if isVisible {
      Path { path in
        let lineX = ThreadReplyGeometry.linearLineX
        path.move(to: CGPoint(x: lineX, y: 0))
        path.addLine(
          to: CGPoint(x: lineX, y: ThreadReplyGeometry.anchorAvatarTop - ThreadReplyGeometry.lineGap))
      }
      .stroke(Color.secondary.opacity(0.4), lineWidth: ThreadReplyGeometry.lineWidth)
      .frame(height: ThreadReplyGeometry.anchorAvatarTop, alignment: .top)
      .flipsForRightToLeftLayoutDirection(true)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
}
