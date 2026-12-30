//
//  FeedPostRow.swift
//  Catbird
//
//  Created by Claude on 7/18/25.
//
//  SwiftUI view for individual feed posts within UIKit collection view
//

import SwiftUI
import Petrel
import os

extension EnvironmentValues {
    @Entry var invalidateFeedRowHeight: (() -> Void)? = nil
  /// A translation the reader already asked for in the native feed row. `Post` starts it.
  @Entry var requestedPostTranslation: PostTranslationRequest?
  /// A player the reader already tapped in the native feed row. `ExternalEmbedView` opens it.
  @Entry var requestedExternalMedia: ExternalMediaRequest?
}

/// One tap on a playable link card in a native feed row, for the SwiftUI row that replaces it. A row can
/// hold several cards, so the request names the link and the post's author, and it is used up once.
@MainActor
final class ExternalMediaRequest {
  private let url: URL
  private let authorDID: String
  private var isPending = true

  init(url: URL, authorDID: String) {
    self.url = url
    self.authorDID = authorDID
  }

  func consume(url: URL, authorDID: String?) -> Bool {
    guard isPending, self.url == url, self.authorDID == authorDID else { return false }
    isPending = false
    return true
  }
}

/// One tap on "Translate from" in a native feed row, for the SwiftUI row that replaces it. The row can
/// show two posts, so the request names the post, and only that post's `Post` view starts it, once.
@MainActor
final class PostTranslationRequest {
  private let post: AppBskyFeedPost
  private var isPending = true

  init(post: AppBskyFeedPost) {
    self.post = post
  }

  /// Whether `post` should start translating now. Answers `true` only the first time, so scrolling
  /// the row away and back does not undo "Show original".
  func consume(for post: AppBskyFeedPost) -> Bool {
    guard isPending, post == self.post else { return false }
    isPending = false
    return true
  }
}

/// A feed post row that works with FeedPostViewModel for persistent state management
struct FeedPostRow: View, Identifiable {
    var id: String {
        viewModel.post.id
    }
    
    // MARK: - Properties
    
    var viewModel: FeedPostViewModel
  @Binding var navigationPath: CatbirdNavigationPath
    var feedTypeIdentifier: String
    var tracksVisibilityForFeedback: Bool = true
    var visibilityContext: PostVisibilityContext = .public
    var onHeightInvalidated: (() -> Void)? = nil
    @Environment(AppState.self) private var appState
    @Environment(\.feedInteractionTarget) private var feedInteractionTarget
    @Environment(\.invalidateFeedRowHeight) private var inheritedInvalidateFeedRowHeight
  @Environment(\.isReadOnlyPostPreview) private var isReadOnlyPreview
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
    @State private var isSmartFilterRevealed = false

    private var effectiveInvalidateHeight: (() -> Void)? {
        onHeightInvalidated ?? inheritedInvalidateFeedRowHeight
    }

  private var effectiveReduceMotion: Bool {
    AccessibilityAccommodationPolicy.isEnabled(
      system: systemReduceMotion,
      app: accessibilityPolicy.reduceMotion
    )
  }

  private var smartFilterAuthorName: String {
    guard let author = (try? viewModel.post.feedViewPost)?.post.author else { return "" }
    if let displayName = author.displayName, !displayName.isEmpty {
      return displayName
    }
    return "@\(author.handle.description)"
  }

    init(
    viewModel: FeedPostViewModel,
    navigationPath: Binding<CatbirdNavigationPath>,
    feedTypeIdentifier: String,
    tracksVisibilityForFeedback: Bool = true,
    visibilityContext: PostVisibilityContext = .public,
    onHeightInvalidated: (() -> Void)? = nil
  ) {
        self.viewModel = viewModel
        self._navigationPath = navigationPath
        self.feedTypeIdentifier = feedTypeIdentifier
        self.tracksVisibilityForFeedback = tracksVisibilityForFeedback
        self.visibilityContext = visibilityContext
        self.onHeightInvalidated = onHeightInvalidated
    }
    // MARK: - Body
    
    var body: some View {
        VStack(spacing: 0) {
            if let ruleID = viewModel.post.smartFilterCollapseRuleID, !isSmartFilterRevealed {
                SmartFilterCollapsedCard(
                    ruleID: ruleID,
                    authorName: smartFilterAuthorName
                ) {
                    Motion.withAnimation(MotionIntent.enter, reduceMotion: effectiveReduceMotion) {
                        isSmartFilterRevealed = true
                    }
                    effectiveInvalidateHeight?()
                }
                .catbirdTransition(.opacity)
            } else {
                EnhancedFeedPost(
                    cachedPost: viewModel.post,
                    path: $navigationPath
                )
                .environment(\.invalidateFeedRowHeight, effectiveInvalidateHeight)
        .catbirdAccessibleContainerAction(
          CatbirdAccessibilityCopy.openPost,
          isEnabled: !isReadOnlyPreview
        ) {
                    if let fvp = try? viewModel.post.feedViewPost {
                        ThreadManager.storePrefillPost(fvp.post, userDID: appState.userDID)
                    }
                    viewModel.navigateToPost(navigationPath: $navigationPath)
                }
                .overlay(alignment: .topTrailing) {
                    if viewModel.post.isSmartFilterPending {
                        SmartFilterPendingIndicator().id(viewModel.post.id)
                    }
                }
                .catbirdTransition(.opacity)
            }
            
            // Full-width divider
            Rectangle()
                .fill(Color.separator)
                .frame(height: 0.5)
        }
        #if os(macOS)
      // Feed generators use a native List so these swipe actions remain available.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let feedInteractionTarget {
                VStack {
                        Button {
                            guard let item = try? viewModel.post.feedViewPost else { return }
                            let postURI = item.post.uri
                            appState.feedFeedbackManager.sendShowMore(postURI: postURI, target: feedInteractionTarget,
                                feedContext: item.feedContext, reqId: item.reqId)
                            logger.debug("Sent 'show more' feedback for post: \(postURI)")
                            
                            // Show confirmation toast
                            appState.toastManager.show(
                                ToastItem(
                                    message: String(localized: "Feedback sent", comment: "Toast confirming feed Show More/Less preference feedback was sent"),
                                    icon: "checkmark.circle.fill"
                                )
                            )
                        } label: {
                            Label("Show More Like This", systemImage: "hand.thumbsup.fill")
                                .imageScale(.large)
                                .labelStyle(.iconOnly)

                        }
                        .tint(catbirdTheme.semantic(.success))
                    
                    
                    Button {
                        guard let item = try? viewModel.post.feedViewPost else { return }
                        let postURI = item.post.uri
                        appState.feedFeedbackManager.sendShowLess(postURI: postURI, target: feedInteractionTarget,
                            feedContext: item.feedContext, reqId: item.reqId)
                        logger.debug("Sent 'show less' feedback for post: \(postURI)")
                        
                        // Show confirmation toast
                        appState.toastManager.show(
                            ToastItem(
                                message: String(localized: "Feedback sent", comment: "Toast confirming feed Show More/Less preference feedback was sent"),
                                icon: "checkmark.circle.fill"
                            )
                        )
                    } label: {
                        Label("Show Less Like This", systemImage: "hand.thumbsdown.fill")
                            .imageScale(.large)
                            .labelStyle(.iconOnly)
                    }
                    .tint(catbirdTheme.semantic(.danger))
                }
            }
            
        }
        #endif
        .platformIgnoresSafeArea(.container, edges: .horizontal)
        .fixedSize(horizontal: false, vertical: true)
        .transition(.identity)
        .modifier(FeedRowVisibilityModifier(tracks: tracksVisibilityForFeedback) { isVisible in
            if isVisible {
                if let item = try? viewModel.post.feedViewPost {
                    appState.feedFeedbackManager.trackPostSeen(
                        postURI: item.post.uri,
                        target: feedInteractionTarget,
                        feedContext: item.feedContext,
                        reqId: item.reqId
                    )
                }
            }
        })
        #if os(macOS)
      // Other feeds need the same ID for visibility, restoration and scroll-to-top.
      .id(feedInteractionTarget == nil ? viewModel.post.id : "\(feedTypeIdentifier)-\(viewModel.post.id)-feedback")
        #endif
        .onChange(of: viewModel.post.id) { _, _ in
            isSmartFilterRevealed = false
        }
    }
}

private struct SmartFilterCollapsedCard: View {
  let ruleID: String
  let authorName: String
  let onReveal: () -> Void

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var showEditRule = false

  private var matchedRule: FeedFilterRule? {
    SmartFilterRuleStore.shared.compiledRules(for: appState.userDID).rules.first {
      $0.id.uuidString == ruleID
    }
  }

  private var titleText: String {
    if let rule = matchedRule, !rule.displayText.isEmpty {
      return String(
        localized: "Hidden by \(rule.displayText)",
        comment: "Title on a collapsed post card naming the Smart Filter rule that hid it"
      )
    }
    return String(
      localized: "Collapsed by Smart Filter",
      comment: "Fallback title on a collapsed post card when the matching Smart Filter rule is unavailable"
    )
  }

  var body: some View {
    HStack(spacing: Space.md) {
      Image(systemName: "line.3.horizontal.decrease.circle")
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(titleText)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(2)

        Text("Private on-device filter", comment: "Subtitle explaining that Smart Filter rules run privately on the device")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }
      .accessibilityElement(children: .combine)

      Spacer(minLength: Space.sm)

      HStack(spacing: Space.sm) {
        Button {
          showEditRule = true
        } label: {
          Text("Edit Rule", comment: "Button to edit the Smart Filter rule that collapsed a post")
        }
        .buttonStyle(.catbird(.quiet, size: .sm))

        Button(action: onReveal) {
          Text("Show", comment: "Button to reveal a post collapsed by a Smart Filter rule")
        }
        .buttonStyle(.catbird(.muted, size: .sm))
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.md)
    .catbirdCard(.embed, radius: .md)
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .deferredPresentations(when: showEditRule) { anchor in
      anchor.sheet(isPresented: $showEditRule) {
        if let rule = matchedRule {
          SmartFilterEditorSheet(
            targetActorDID: rule.targetActorDID,
            actorName: authorName,
            existingRule: rule,
            allowsTargetSelection: rule.isHomeWide
          )
        } else {
          NavigationStack {
            SmartFiltersManagementView()
          }
        }
      }
    }
  }
}

private struct SmartFilterPendingIndicator: View {
    @State private var isVisible = true

    var body: some View {
        if isVisible {
            Image(systemName: "sparkles")
                .appFont(AppTextRole.caption2)
                .foregroundStyle(.tertiary)
                .padding(Space.sm)
                .accessibilityLabel("Smart Filter classification pending")
                .task {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    isVisible = false
                }
        }
    }
}

private struct FeedRowVisibilityModifier: ViewModifier {
    let tracks: Bool
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        if tracks {
            content.onScrollVisibilityChange(threshold: 0.5, action)
        } else {
            content
        }
    }
    
}

// MARK: - Equatable


// MARK: - Preview Support

//#Preview {
//    @Previewable @Environment(AppState.self) var appState
//    @State var navigationPath = NavigationPath()
//
//    // Create a mock post for preview
//    let mockPost = CachedFeedViewPost(
//        id: "preview-post",
//        feedViewPost: AppBskyFeedDefs.FeedViewPost(
//            post: AppBskyFeedDefs.PostView(
//                uri: try! ATProtocolURI(uriString: "at://did:example/app.bsky.feed.post/preview"),
//                cid: "preview-cid",
//                author: AppBskyActorDefs.ProfileViewBasic(
//                    did: try! DID(didString: "did:example:123"),
//                    handle: Handle(handle: "preview.user"),
//                    displayName: "Preview User",
//                    avatar: nil,
//                    associated: nil,
//                    viewer: nil,
//                    labels: [],
//                    createdAt: nil
//                ),
//                record: ATProtocolUnknown(
//                    lexicon: "app.bsky.feed.post",
//                    data: Data()
//                ),
//                embed: nil,
//                replyCount: 0,
//                repostCount: 0,
//                likeCount: 0,
//                quoteCount: 0,
//                indexedAt: ATProtocolDate(date: Date()),
//                viewer: nil,
//                labels: [],
//                threadgate: nil
//            ),
//            reply: nil,
//            reason: nil,
//            feedContext: nil, reqId: nil
//        )
//    )
//
//    let mockViewModel = FeedPostViewModel(post: mockPost, appState: appState)
//
//    NavigationStack(path: $navigationPath) {
//        FeedPostRow(
//            viewModel: mockViewModel,
//            navigationPath: $navigationPath
//        )
//        .padding()
//    }
//}
//
