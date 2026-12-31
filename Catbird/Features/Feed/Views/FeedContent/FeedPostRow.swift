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

extension EnvironmentValues {
    @Entry var invalidateFeedRowHeight: (() -> Void)? = nil
}

/// A feed post row that works with FeedPostViewModel for persistent state management
struct FeedPostRow: View, Identifiable {
    var id: String {
        viewModel.post.id
    }

  #if os(macOS)
    static func macOSRowID(
      postID: String,
      feedInteractionTarget _: FeedInteractionTarget?
    ) -> String {
      postID
    }
  #endif
    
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
    @State private var isSmartFilterRevealed = false

    private var effectiveInvalidateHeight: (() -> Void)? {
        onHeightInvalidated ?? inheritedInvalidateFeedRowHeight
    }

  private var smartFilterAuthorName: String {
    guard let author = (try? viewModel.post.feedViewPost)?.post.author else { return "" }
    return SmartFilterCollapsedCard.authorName(for: author)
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
          withoutRevealAnimation {
            isSmartFilterRevealed = true
          }
          effectiveInvalidateHeight?()
        }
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
            }
            
            // Full-width divider
            Rectangle()
                .fill(Color.separator)
                .frame(height: 0.5)
        }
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
      // All macOS feeds use post.id for visibility, restoration, and scroll-to-top.
      .id(Self.macOSRowID(postID: viewModel.post.id, feedInteractionTarget: feedInteractionTarget))
        #endif
        .onChange(of: viewModel.post.id) { _, _ in
            isSmartFilterRevealed = false
        }
    }
}

/// Stands in for a post that one of the reader's Smart Filters collapsed.
struct SmartFilterCollapsedCard: View {
  let ruleID: String
  let authorName: String
  let onReveal: () -> Void

  static func authorName(for author: AppBskyActorDefs.ProfileViewBasic) -> String {
    if let displayName = author.displayName, !displayName.isEmpty {
      return displayName
    }
    return "@\(author.handle.description)"
  }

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

        Text(
          "Private on-device filter",
          comment: "Subtitle explaining that Smart Filter rules run privately on the device"
        )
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
