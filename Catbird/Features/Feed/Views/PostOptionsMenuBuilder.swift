//
//  PostOptionsMenuBuilder.swift
//  Catbird
//
//  The items of a post's options menu, shared by the SwiftUI and native feed rows.
//

#if os(iOS)
  import Petrel
  import UIKit

  // MARK: - Post Options Menu

  /// The objects a post's options menu reads and drives. The menu's items set `postState`'s
  /// presentation flags, which `PostPresentationsModifier` presents.
  @MainActor
  struct PostOptionsMenuContext {
    let postState: PostState
    let contextMenuViewModel: PostContextMenuViewModel
    let viewModel: PostViewModel
    let appState: AppState
    /// The custom feed that accepts "Show More / Show Less" feedback, if any.
    let feedInteractionTarget: FeedInteractionTarget?
    let visibilityContext: PostVisibilityContext
    let sceneContext: SceneNavigationContext?

    init(
      postState: PostState,
      contextMenuViewModel: PostContextMenuViewModel,
      viewModel: PostViewModel,
      appState: AppState,
      feedInteractionTarget: FeedInteractionTarget?,
      visibilityContext: PostVisibilityContext,
      sceneContext: SceneNavigationContext? = nil
    ) {
      self.postState = postState
      self.contextMenuViewModel = contextMenuViewModel
      self.viewModel = viewModel
      self.appState = appState
      self.feedInteractionTarget = feedInteractionTarget
      self.visibilityContext = visibilityContext
      self.sceneContext = sceneContext
    }

    fileprivate func revisionAction(for post: AppBskyFeedDefs.PostView) -> UIAction? {
      guard visibilityContext == .public else { return nil }
      let postState = self.postState
      if post.editedAt != nil {
        return UIAction.postOption(String(localized: "View Edit History"), systemImage: "clock.arrow.circlepath") {
          postState.revisionSheet = .history
        }
      }
      guard postState.isOwnPost, post.author.did.didString() == appState.userDID, PostEditPolicy.canEdit(post) else {
        return nil
      }
      return UIAction.postOption(String(localized: "Edit Post"), systemImage: "pencil") {
        postState.revisionSheet = .edit
      }
    }

    fileprivate func openInPinnedPaneAction(for post: AppBskyFeedDefs.PostView) -> UIAction? {
      guard let sceneContext, sceneContext.canPinDetailPane else { return nil }
      let pinnedRoute: CatbirdRoute
      switch visibilityContext {
      case .public:
        pinnedRoute = .destination(.post(post.uri))
      case .circle(let circle):
        pinnedRoute = .destination(.circlePost(post.uri, circle))
      }
      let title =
        sceneContext.isDetailPanePinned
        ? String(
          localized: "Replace Pinned Pane",
          comment: "Post options menu item to replace the pinned detail pane on iPad with this post."
        )
        : String(
          localized: "Open in Pinned Pane",
          comment: "Post options menu item to open this post in a pinned detail pane on iPad."
        )
      return UIAction.postOption(title, systemImage: "pin") {
        PlatformHaptics.light()
        sceneContext.openInPinnedPane(pinnedRoute, authorHandle: post.author.handle.description)
      }
    }

    fileprivate func previewLoggedOutAction(for post: AppBskyFeedDefs.PostView) -> UIAction {
      let postState = self.postState
      return UIAction.postOption(
        String(
          localized: "Preview as Logged Out",
          comment: "Post options menu item to preview how a post appears when signed out"
        ),
        systemImage: "eye"
      ) {
        postState.loggedOutPreviewTarget = .post(.init(post: post))
      }
    }
  }

  @MainActor
  enum PostOptionsMenuBuilder {
    static func allowsAskCatbird(visibilityContext: PostVisibilityContext, isAvailable: Bool) -> Bool {
      visibilityContext == .public && isAvailable
    }

    /// The options menu for `post`, in the same sections and order as the SwiftUI menu
    /// (`PostContentLayout.swiftUIPostOptionsMenu`). Built each time the menu opens, so items
    /// reflect the post's current state.
    static func elements(post: AppBskyFeedDefs.PostView, context: PostOptionsMenuContext) -> [UIMenuElement] {
      let postState = context.postState
      let contextMenuViewModel = context.contextMenuViewModel
      let viewModel = context.viewModel
      let appState = context.appState
      let feedInteractionTarget = context.feedInteractionTarget
      let visibilityContext = context.visibilityContext
      var sections: [[UIMenuElement]] = []

      if let revision = context.revisionAction(for: post) { sections.append([revision]) }
      if let pinAction = context.openInPinnedPaneAction(for: post) { sections.append([pinAction]) }

      if visibilityContext == .public {
        var keeping: [UIMenuElement] = [
          UIAction.postOption(
            viewModel.isBookmarked
              ? String(localized: "Remove Bookmark", comment: "Post options menu item to remove a bookmark")
              : String(localized: "Bookmark", comment: "Post options menu item to bookmark a post"),
            systemImage: viewModel.isBookmarked ? "bookmark.fill" : "bookmark"
          ) {
            contextMenuViewModel.toggleBookmark()
          }
        ]
        if !postState.isOwnPost {
          keeping.append(
            UIAction.postOption(
              String(
                localized: "Add Author to List",
                comment: "Post options menu item to add the post author to a Bluesky list"),
              systemImage: "list.bullet.rectangle"
            ) {
              contextMenuViewModel.addAuthorToList()
            })
        }
        keeping.append(context.previewLoggedOutAction(for: post))
        sections.append(keeping)
      }

      if let translate = context.translateAction(for: post) {
        sections.append([translate])
      }

      if Self.allowsAskCatbird(visibilityContext: visibilityContext, isAvailable: CopilotAvailability.isAvailable) {
        var asking: [UIMenuElement] = [
          UIAction.postOption(
            String(
              localized: "Ask Catbird",
              comment: "Post options menu item to ask Catbird intelligence about this post"),
            systemImage: "sparkles"
          ) {
            postState.copilotContextToPresent = postState.copilotContext
            postState.isShowingCopilot = true
          }
        ]
        #if canImport(FoundationModels)
          if #available(iOS 26.0, macOS 26.0, *), contextMenuViewModel.allowsThreadSummary {
            let rootURI: String
            if let feedPost = post.record.decoded(AppBskyFeedPost.self),
              let replyRootUri = feedPost.reply?.root.uri.uriString()
            {
              rootURI = replyRootUri
            } else {
              rootURI = post.uri.uriString()
            }
            let anchorEvidence =
              rootURI == post.uri.uriString()
              ? CopilotPostEvidenceBuilder.build(post)
              : nil
            asking.append(
              UIAction.postOption(
                String(
                  localized: "Ask Catbird About Thread",
                  comment: "Post options menu item to ask Catbird intelligence about the thread"),
                systemImage: "sparkles"
              ) {
                postState.copilotContextToPresent = .thread(anchorURI: rootURI, evidence: anchorEvidence)
                postState.isShowingCopilot = true
              })
          }
        #endif
        sections.append(asking)
      }

    if let feedInteractionTarget {
      sections.append([
        UIAction.postOption(
          String(localized: "Show More Like This", comment: "Custom feed feedback action requesting more posts like this"),
          systemImage: "hand.thumbsup"
        ) {
          contextMenuViewModel.sendShowMore(target: feedInteractionTarget)
        },
        UIAction.postOption(
          String(localized: "Show Less Like This", comment: "Custom feed feedback action requesting fewer posts like this"),
          systemImage: "hand.thumbsdown"
        ) {
          contextMenuViewModel.sendShowLess(target: feedInteractionTarget)
        },
      ])
    }

    if visibilityContext == .public, !postState.isOwnPost {
      sections.append(TimelineAuthorChoices.menuElements(
        did: post.author.did.didString(),
        handle: post.author.handle.description,
        appState: appState
      ))
    }

    var moderation: [UIMenuElement] = []
    if !postState.isOwnPost {
      moderation.append(UIMenu(
        title: String(localized: "Mute User", comment: "Post options menu item to mute the post's author"),
        image: UIImage(systemName: "speaker.slash"),
        children: TimedMuteDuration.allCases.map { duration in
          UIAction.postOption(duration.menuTitle, systemImage: duration.systemImage) {
            postState.requestMuteUser(
              duration,
              confirm: DestructiveActionConfirmation.shouldConfirm(isEnabled: appState.appSettings.confirmBeforeActions),
              using: contextMenuViewModel
            )
          }
        }
      ))
      moderation.append(UIAction.postOption(
        String(localized: "Block User", comment: "Post options menu item to block the post's author"),
        systemImage: "exclamationmark.octagon",
        destructive: true
      ) {
        postState.showBlockConfirmation = true
      })
    }

    if case .public = visibilityContext {
      if contextMenuViewModel.isThreadMuted {
        moderation.append(UIAction.postOption(
          String(localized: "Unmute Thread", comment: "Post options menu item to unmute notifications from this thread"),
          systemImage: "bell",
          subtitle: contextMenuViewModel.threadMuteRemainingDescription
        ) {
          Task { await contextMenuViewModel.unmuteThread() }
        })
      } else {
        moderation.append(UIMenu(
          title: String(localized: "Mute Thread", comment: "Post options menu item to mute notifications from this thread"),
              image: UIImage(systemName: "bell.slash"),
          children: TimedMuteDuration.allCases.map { duration in
            UIAction.postOption(duration.menuTitle, systemImage: duration.systemImage) {
              postState.requestMuteThread(
                duration,
                confirm: DestructiveActionConfirmation.shouldConfirm(isEnabled: appState.appSettings.confirmBeforeActions),
                using: contextMenuViewModel
              )
            }
          }
        ))
      }
    }

    if !postState.isOwnPost {
      if visibilityContext == .public {
        let isHidden = contextMenuViewModel.isPostHidden
        moderation.append(UIAction.postOption(
          isHidden
            ? String(localized: "Unhide Post", comment: "Post options menu item to unhide a hidden post")
            : String(localized: "Hide Post", comment: "Post options menu item to hide a post from feeds"),
          systemImage: isHidden ? "eye" : "eye.slash"
        ) {
          Task {
            if isHidden {
              await contextMenuViewModel.unhidePost()
            } else {
              await contextMenuViewModel.hidePost()
            }
          }
        })
      }
      moderation.append(UIAction.postOption(
        String(localized: "Report Post", comment: "Post options menu item to report a post to moderators"),
        systemImage: "flag"
      ) {
        postState.showingReportView = true
      })

      if visibilityContext == .public {
        // Threadgate OP Moderation (G13): Root author can hide/show replies for everyone
        if contextMenuViewModel.isRootAuthor {
          let isHiddenForEveryone = contextMenuViewModel.isReplyHiddenByThreadgate
          moderation.append(UIAction.postOption(
            isHiddenForEveryone
              ? String(localized: "Show Reply for Everyone", comment: "Thread author moderation action to unhide a reply for all viewers")
              : String(localized: "Hide Reply for Everyone", comment: "Thread author moderation action to hide a reply for all viewers"),
            systemImage: isHiddenForEveryone ? "eye" : "eye.slash"
          ) {
            Task {
              if isHiddenForEveryone {
                await contextMenuViewModel.unhideReplyForEveryone()
              } else {
                await contextMenuViewModel.hideReplyForEveryone()
              }
            }
          })
        }

        // Postgate Quote Detachment (G14): Author of quoted post can detach/re-attach quote
        if contextMenuViewModel.quotedPostURI != nil {
          let isDetached = contextMenuViewModel.isQuoteDetached
          moderation.append(UIAction.postOption(
            isDetached
              ? String(localized: "Re-attach Quote", comment: "Quoted post author action to re-attach a detached quote post")
              : String(localized: "Detach Quote", comment: "Quoted post author action to detach their post from a quote post"),
            systemImage: isDetached ? "link" : "arrow.branch"
          ) {
            Task {
              if isDetached {
                await contextMenuViewModel.reattachQuote()
              } else {
                await contextMenuViewModel.detachQuote()
              }
            }
          })
        }
      }
    }

    if postState.isOwnPost {
      if visibilityContext == .public {
        let isPinned = contextMenuViewModel.isPinned
        moderation.append(UIAction.postOption(
          isPinned
            ? String(localized: "Unpin from Profile", comment: "Post options menu item to unpin a post from the user's profile")
            : String(localized: "Pin to Profile", comment: "Post options menu item to pin a post to the user's profile"),
          systemImage: isPinned ? "pin.slash" : "pin"
        ) {
          Task { await contextMenuViewModel.togglePin() }
        })
        moderation.append(UIAction.postOption(
          String(localized: "Edit Interaction Settings", comment: "Post options menu item to edit reply and quote permissions"),
          systemImage: "slider.horizontal.3"
        ) {
          postState.showingInteractionSettings = true
        })
        moderation.append(UIAction.postOption(
          String(localized: "View Labels", comment: "Post options menu item to inspect moderation labels applied to the post"),
          systemImage: "tag"
        ) {
          postState.showingLabelsOnPost = true
        })
      }
      moderation.append(UIAction.postOption(
        String(localized: "Delete Post", comment: "Post options menu item to permanently delete the user's post"),
        systemImage: "trash",
        destructive: true
      ) {
        postState.showDeleteConfirmation = true
      })
    }
    if !moderation.isEmpty { sections.append(moderation) }

      ATProtoDeveloperMenuActions.appendPostMenuSection(to: &sections, post: post, context: context)

    return sections.map { UIMenu.inlineSection($0) }
  }
}
#endif
