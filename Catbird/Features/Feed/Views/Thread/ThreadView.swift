import Petrel
import SwiftUI
import OSLog

// Import cross-platform modifiers for iOS-specific modifiers
#if os(macOS)
// Ensure we import the cross-platform extensions
#endif

/// Cross-platform ThreadView that provides:
/// - iOS: Wrapper around UIKitThreadView for optimal performance
/// - macOS: Pure SwiftUI implementation for native experience
struct ThreadView: View {
    @Environment(AppState.self) private var appState: AppState
    @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
    #if os(iOS)
      @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #elseif os(macOS)
      @Environment(\.dismissPinnedDetailRoot) private var dismissPinnedDetailRoot
      @State private var dockRequestCount = 0
    #endif
    let postURI: ATProtocolURI
  @Binding var path: CatbirdNavigationPath
    let visibilityContext: PostVisibilityContext
    @State private var circleUnavailable = false
    @State private var anchorPost: AppBskyFeedDefs.PostView?
    private let logger = Logger(subsystem: "blue.catbird", category: "ThreadView")
    
    init(
    postURI: ATProtocolURI,
    path: Binding<CatbirdNavigationPath>,
    visibilityContext: PostVisibilityContext = .public
  ) {
        self.postURI = postURI
        self._path = path
        self.visibilityContext = visibilityContext
    }
    
    var body: some View {
        Group {
            if circleUnavailable {
                ContentUnavailableView("Circle unavailable", systemImage: "lock.fill")
            } else {
            #if os(iOS)
            UIKitThreadViewWrapper(
                postURI: postURI,
                path: $path,
                appState: appState,
                visibilityContext: visibilityContext,
                onAnchorPostChanged: { loaded in
                    let changed = anchorPost?.uri != loaded?.uri
                        || anchorPost?.cid != loaded?.cid
                        || anchorPost?.replyCount != loaded?.replyCount
                    anchorPost = loaded
                    if supportsInspectorOffer && changed {
                        updateInspectorOffer()
                    }
                }
            )
            #elseif os(macOS)
            SwiftUIThreadView(
                postURI: postURI,
                path: $path,
                visibilityContext: visibilityContext,
                dockRequestCount: dockRequestCount,
                onAnchorPostChanged: { loaded in
                    let changed = anchorPost?.uri != loaded?.uri
                        || anchorPost?.cid != loaded?.cid
                        || anchorPost?.replyCount != loaded?.replyCount
                    anchorPost = loaded
                    if supportsInspectorOffer && changed {
                        updateInspectorOffer()
                    }
                }
            )
            #endif
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .circleDeleted)) { notification in
            guard case .circle(let circle) = visibilityContext,
                  notification.userInfo?["accountDID"] as? String == appState.userDID,
                  notification.userInfo?["spaceURI"] as? String == circle.uri.uriString() else { return }
            circleUnavailable = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .circleAccountInvalidated)) { notification in
            guard case .circle = visibilityContext,
                  notification.userInfo?["accountDID"] as? String == appState.userDID else { return }
            circleUnavailable = true
        }
        .onAppear {
            updateInspectorOffer()
        }
        .onDisappear {
            if sceneContext?.inspectorOfferedContext?.context.matchesHistoryContext(.thread(anchorURI: postURI.uriString())) == true {
                sceneContext?.inspectorOfferedContext = nil
            }
        }
        .onChange(of: circleUnavailable) { _, _ in
            updateInspectorOffer()
        }
        .onChange(of: supportsInspectorOffer) { _, _ in
            updateInspectorOffer()
        }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Picker(selection: sortSelection) {
            Text("Top", comment: "Thread reply sort option: highest-ranked replies first").tag("top")
            Text("Latest", comment: "Thread reply sort option: newest replies first").tag("newest")
            Text("Oldest", comment: "Thread reply sort option: oldest replies first").tag("oldest")
          } label: {
            Text("Default Reply Order", comment: "Changes the default sorting preference for thread replies")
          }
          .pickerStyle(.inline)

          Picker(selection: threadedRepliesSelection) {
            Text("Linear", comment: "Thread layout option: flat chronological list").tag(false)
            Text("Threaded", comment: "Thread layout option: nested tree replies").tag(true)
          } label: {
            Text("Layout", comment: "Menu picker title for thread display layout")
          }
          .pickerStyle(.inline)

          Divider()

          Button {
            dockCurrentThread()
          } label: {
            Label(
              String(
                localized: "Dock Thread",
                comment: "Thread toolbar menu action to minimize the current thread to the docked pill."
              ),
              systemImage: "arrow.down.right.and.arrow.up.left"
            )
          }
        } label: {
          Image(systemName: "line.3.horizontal.decrease").macOSHitTarget()
        }
        .platformToolbarMenu().accessibilityLabel("Thread options")
      }
    }
  }

    private var threadCopilotContext: CopilotContext {
        let evidence = anchorPost.flatMap { post in
            post.uri.uriString() == postURI.uriString()
                ? CopilotPostEvidenceBuilder.build(post)
                : nil
        }
        return .thread(anchorURI: postURI.uriString(), evidence: evidence)
    }

    private var threadCopilotPreview: AskCatbirdContextPreview? {
        guard let post = anchorPost, post.uri.uriString() == postURI.uriString() else { return nil }
        let postText: String = {
            if let feedPost = post.record.decoded(AppBskyFeedPost.self) {
                return feedPost.text
            }
            return ""
        }()
        let permittedAvatar = AskCatbirdThreadDigestPolicy.permittedPreviewAvatarURL(
            authorDID: post.author.did.didString(),
            authorLabels: post.author.labels,
            candidateURL: post.author.finalAvatarURL(),
            policy: appState.moderationPolicy
        )
        return AskCatbirdContextPreview(
            avatarURL: permittedAvatar,
            subtitle: "@\(post.author.handle.description)",
            excerpt: postText.isEmpty ? nil : postText,
            countLabel: post.replyCount.flatMap { $0 > 0 ? "\($0) replies" : nil }
        )
    }

    private var supportsInspectorOffer: Bool {
        #if os(iOS)
        horizontalSizeClass == .regular
        #else
        true
        #endif
    }

    private func updateInspectorOffer() {
        if supportsInspectorOffer {
            if visibilityContext == .public && !circleUnavailable {
                sceneContext?.inspectorOfferedContext = (threadCopilotContext, threadCopilotPreview)
            } else {
                sceneContext?.inspectorOfferedContext = nil
            }
        } else if sceneContext?.inspectorOfferedContext?.context.matchesHistoryContext(.thread(anchorURI: postURI.uriString())) == true {
            sceneContext?.inspectorOfferedContext = nil
        }
    }

    /// Every stored value other than newest/oldest ("hot", "hotness", "most-likes", …) sorts as Top.
    private var sortSelection: Binding<String> {
        Binding(
            get: {
                let sort = appState.appSettings.threadSortOrder
                return ["newest", "oldest"].contains(sort) ? sort : "top"
            },
            set: { updateSort($0) }
        )
    }

    private var threadedRepliesSelection: Binding<Bool> {
        Binding(
            get: { appState.appSettings.threadedReplies },
            set: { appState.appSettings.threadedReplies = $0 }
        )
    }

  private func dockCurrentThread() {
    #if os(macOS)
      if !circleUnavailable {
        dockRequestCount += 1
        return
      }
    #endif
    let handle = anchorPost?.author.handle.description ?? ""
    sceneContext?.dockedThreadState.dock(
      postURI: postURI,
      visibilityContext: visibilityContext,
      authorHandle: handle,
      sourceTabIndex: sceneContext?.navigationManager.currentTabIndex ?? 0,
      threadManager: nil,
      scrollState: .empty,
      isFromCollapsedPinnedPane: false
    )
    if !path.isEmpty {
      path.removeLast()
    } else {
      #if os(macOS)
        dismissPinnedDetailRoot?()
      #endif
    }
  }

    private func updateSort(_ sort: String) {
        appState.appSettings.threadSortOrder = sort
        Task {
            do {
                try await appState.preferencesManager.setThreadViewPreferences(
                    sort: sort,
                    prioritizeFollowedUsers: appState.appSettings.prioritizeFollowedUsers
                )
            } catch {
                logger.error("Failed to save reply order: \(error.localizedDescription)")
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "Couldn’t save reply order. Try again.", comment: "Error toast when saving thread reply sort preference fails"),
                        icon: "exclamationmark.triangle"
                    )
                )
            }
        }
    }
}

#if os(iOS)
/// iOS wrapper around the high-performance UIKit thread view
private struct UIKitThreadViewWrapper: View {
    let postURI: ATProtocolURI
    @Binding var path: CatbirdNavigationPath
    let appState: AppState
    let visibilityContext: PostVisibilityContext
    let onAnchorPostChanged: ((AppBskyFeedDefs.PostView?) -> Void)?
    
    var body: some View {
        ThreadViewControllerRepresentable(
            postURI: postURI,
            path: $path,
            visibilityContext: visibilityContext,
            onAnchorPostChanged: onAnchorPostChanged
        )
          .ignoresSafeArea()
            .applyAppStateEnvironment(appState)
    }
}
#endif

struct NavigationTitleDisplayModeModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.navigationBarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

extension ThreadView {
  /// Minimal production Circle thread factory.
  public static func circleThread(
    uri: ATProtocolURI,
    circle: CircleSummary,
    path: Binding<CatbirdNavigationPath>
  ) -> ThreadView {
    ThreadView(
      postURI: uri,
      path: path,
      visibilityContext: .circle(circle)
    )
  }
}

#if DEBUG
#Preview("ThreadView") {
    @Previewable @State var path = CatbirdNavigationPath()
  NavigationStack(path: $path) {
    ThreadView(
      postURI: #atURI("at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.post/3l2s5xxv6fn2c"),
      path: $path
    )
  }
  .previewWithAuthenticatedState()
}
#endif
