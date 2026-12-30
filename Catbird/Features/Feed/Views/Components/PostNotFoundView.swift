import SwiftUI
import Petrel
import OSLog
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The quiet row shown in place of a post that couldn't be loaded.
///
/// Feed rows, thread rows and post views all hold this view as one branch of
/// their bodies, and Debug builds give every branch its own stack slot, so it
/// keeps the URI and any retried post boxed instead of inline.
struct PostNotFoundView: View {
    private let uri: EquatableBox<ATProtocolURI>?
    let reason: PostNotFoundReason
  @Binding var path: CatbirdNavigationPath
    @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
    
    @State private var isRetrying = false
    @State private var retryFailed = false
    @State private var fetchedPost: EquatableBox<AppBskyFeedDefs.PostView>?
  @State private var showDetails = false
    
    private let logger = Logger(subsystem: "blue.catbird", category: "PostNotFoundView")

  init(uri: ATProtocolURI?, reason: PostNotFoundReason, path: Binding<CatbirdNavigationPath>) {
        self.uri = uri.map { EquatableBox($0) }
        self.reason = reason
        self._path = path
    }

    init(postURI: ATProtocolURI, postCID: CID? = nil, didTapAccount: ((DID) -> Void)? = nil) {
        self.uri = EquatableBox(postURI)
        self.reason = .notFound
    self._path = .constant(CatbirdNavigationPath())
    }
    
    var body: some View {
        if let fetchedPost {
            // A transient failure that cleared on retry shows the post itself.
            PostNotFoundRetriedPost(post: fetchedPost, path: $path)
        } else {
            unavailableRow
        }
    }
    
    /// A compact, quiet row in place of the post.
    private var unavailableRow: some View {
        HStack(alignment: .center, spacing: Space.sm) {
            Image(systemName: iconName)
                .foregroundStyle(catbirdTheme.text(.secondary))
                .accessibilityHidden(true)
            
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(primaryMessage)
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(catbirdTheme.text(.secondary))
                
                if let secondaryMessage = currentSecondaryMessage {
                    Text(secondaryMessage)
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(catbirdTheme.text(.secondary))
                }
            }
            .accessibilityElement(children: .combine)
            
            Spacer(minLength: 0)
            
            contextualActionButton
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .background(catbirdTheme.surface(.card))
        .clipShape(Radius.md.shape)
        .deferredPresentations(when: showDetails) { anchor in
            anchor.sheet(isPresented: $showDetails) {
                PostNotFoundDetailSheet(
                    iconName: iconName,
                    title: primaryMessage,
                    detailMessage: detailExplanation,
                    shareURLString: shareableLinkString,
                    onCopyLink: copyPostLink
                )
            }
        }
    }

    @ViewBuilder
    private var contextualActionButton: some View {
        if shouldShowRetryButton {
            retryButton
        } else if shouldShowCopyLinkButton {
            Button(action: copyPostLink) {
                Text("Copy Link", comment: "Button to copy the link of a deleted or missing post")
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
        } else {
            Button {
                showDetails = true
            } label: {
                Text("View Details", comment: "Button to view details about why a post cannot be shown")
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
        }
    }
    
    private var retryButton: some View {
        Button("Try Again", action: retryFetch)
            .buttonStyle(.catbird(.quiet, size: .sm, isLoading: isRetrying))
    }
}

// MARK: - Computed Properties
extension PostNotFoundView {
    private var primaryMessage: String {
        switch reason {
        case .deleted, .notFound:
            return String(localized: "Deleted post", comment: "Placeholder title when a referenced post was deleted or not found")
        case .networkError:
            return String(localized: "Couldn’t load this post", comment: "Placeholder title when loading a post failed due to network error")
        case .parseError:
            return String(localized: "This post can’t be shown", comment: "Placeholder title when a post record could not be parsed")
        case .permissionDenied:
            return String(localized: "Post unavailable", comment: "Placeholder title when viewer lacks permission to view a post")
        case .temporarilyUnavailable:
            return String(localized: "Post temporarily unavailable", comment: "Placeholder title when a post is temporarily unavailable")
        }
    }
    
    private var currentSecondaryMessage: String? {
        if retryFailed {
            return String(localized: "Still unavailable. Try again later.", comment: "Subtitle shown when retrying to load an unavailable post fails")
        }
        switch reason {
        case .deleted, .notFound, .parseError:
            return nil
        case .networkError:
            return String(localized: "Check your connection and try again.", comment: "Subtitle prompting user to check network connection")
        case .permissionDenied:
            return String(localized: "You don’t have permission to view this post.", comment: "Subtitle when viewer cannot access a restricted post")
        case .temporarilyUnavailable:
            return String(localized: "Try again in a moment.", comment: "Subtitle when a post is temporarily unavailable")
        }
    }
    
    private var iconName: String {
        switch reason {
        case .deleted, .notFound:
            return "trash"
        case .networkError:
            return "wifi.exclamationmark"
        case .parseError:
            return "exclamationmark.bubble"
        case .permissionDenied:
            return "lock"
        case .temporarilyUnavailable:
            return "clock"
        }
    }
    
    /// Retry only helps when the failure was transient.
    private var shouldShowRetryButton: Bool {
        guard uri != nil else { return false }
        switch reason {
        case .networkError, .temporarilyUnavailable:
            return true
        case .deleted, .notFound, .parseError, .permissionDenied:
            return false
        }
    }

    private var shouldShowCopyLinkButton: Bool {
        guard uri != nil else { return false }
        switch reason {
        case .deleted, .notFound:
            return true
        case .networkError, .parseError, .permissionDenied, .temporarilyUnavailable:
            return false
        }
    }

    private var shareableLinkString: String? {
        guard let postURI = uri?.value else { return nil }
        if let rkey = postURI.recordKey, !rkey.isEmpty {
            return "https://bsky.app/profile/\(postURI.authority)/post/\(rkey)"
        }
        return postURI.uriString()
    }

    private var detailExplanation: String {
        switch reason {
        case .deleted, .notFound:
            return String(
                localized: "This post was deleted by its author or is no longer available on the network.",
                comment: "Detailed explanation shown in the post unavailable details sheet for deleted or missing posts"
            )
        case .parseError:
            return String(
                localized: "Catbird received a post record format it could not decode safely.",
                comment: "Detailed explanation shown in the post unavailable details sheet for parse errors"
            )
        case .permissionDenied:
            return String(
                localized: "This post is restricted by its author or moderation settings and cannot be viewed from your account.",
                comment: "Detailed explanation shown in the post unavailable details sheet for permission denied"
            )
        case .networkError:
            return String(
                localized: "A network error interrupted loading this post. Check your connection and try again.",
                comment: "Detailed explanation shown in the post unavailable details sheet for network errors"
            )
        case .temporarilyUnavailable:
            return String(
                localized: "The server could not return this post right now. Try again in a moment.",
                comment: "Detailed explanation shown in the post unavailable details sheet for temporary errors"
            )
        }
    }
}

// MARK: - Actions
extension PostNotFoundView {
    private func copyPostLink() {
        guard let link = shareableLinkString else { return }
        #if os(iOS)
        UIPasteboard.general.string = link
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        #endif
        appState.toastManager.show(
            ToastItem(
                message: String(localized: "Link copied", comment: "Toast confirming a post link was copied to the clipboard"),
                icon: "doc.on.doc"
            )
        )
    }

    private func retryFetch() {
        guard !isRetrying, let uri = uri, let client = appState.atProtoClient else { return }
        
        isRetrying = true
        
        Task {
            do {
                logger.debug("Retrying fetch for post: \(uri.value)")
                
                let response = try await client.app.bsky.feed.getPosts(
                    input: AppBskyFeedGetPosts.Parameters(uris: [uri.value])
                )
                
                if let post = response.1?.posts.first {
                    await MainActor.run {
                        fetchedPost = EquatableBox(post)
                        isRetrying = false
                    }
                    logger.debug("Successfully fetched post on retry")
                } else {
                    await MainActor.run {
                        retryFailed = true
                        isRetrying = false
                    }
                    logger.warning("Post still not found on retry")
                }
            } catch {
                await MainActor.run {
                    retryFailed = true
                    isRetrying = false
                }
                logger.error("Retry fetch failed: \(error)")
            }
        }
    }
}

// MARK: - Retried Post

/// The post a successful retry fetched. A separate view, so the not-found
/// row's body type carries only the box rather than the post view built from it.
private struct PostNotFoundRetriedPost: View {
    let post: EquatableBox<AppBskyFeedDefs.PostView>
  @Binding var path: CatbirdNavigationPath
    @Environment(AppState.self) private var appState

    var body: some View {
        makePostView()
    }

    /// Builds the post view in its own short-lived frame, so the copy of the
    /// boxed post that `PostView.init` takes never gets a slot in `body`'s frame.
    private func makePostView() -> PostView {
        PostView(
            post: post.value,
            grandparentAuthor: nil,
            isParentPost: false,
            isSelectable: true,
            path: $path,
            appState: appState
        )
    }
}

private struct PostNotFoundDetailSheet: View {
  let iconName: String
  let title: String
  let detailMessage: String
  let shareURLString: String?
  let onCopyLink: () -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: Space.lg) {
        HStack(spacing: Space.md) {
          Image(systemName: iconName)
            .appFont(AppTextRole.title3)
            .foregroundStyle(theme.text(.secondary))
            .accessibilityHidden(true)

          Text(title)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
        }

        Text(detailMessage)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)

        if let shareURLString {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Post Reference", comment: "Section label for the post link in the unavailable post details sheet")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(theme.text(.secondary))

            Text(shareURLString)
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.primary))
              .textSelection(.enabled)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(Space.md)
          .catbirdCard(.embed, radius: .md)

          Button {
            onCopyLink()
            dismiss()
          } label: {
            Text("Copy Link", comment: "Button to copy the post link from the details sheet")
          }
          .buttonStyle(.catbird(.muted, size: .md))
        }

        Spacer(minLength: 0)
      }
      .padding(Space.lg)
      .navigationTitle(String(localized: "Post Details", comment: "Navigation title for the unavailable post details sheet"))
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            dismiss()
          }
        }
      }
    }
    .presentationDetents([.medium])
  }
}

// MARK: - Supporting Types
enum PostNotFoundReason {
    case deleted                // Post was deleted
    case notFound              // Post doesn't exist or URI is invalid
    case networkError          // Network connectivity issue
    case parseError            // Post data could not be parsed
    case permissionDenied      // Access restricted
    case temporarilyUnavailable // Server issues, rate limiting, etc.
}

#if DEBUG
#Preview("PostNotFoundView") {
    PostNotFoundView(uri: nil, reason: .deleted, path: .constant(CatbirdNavigationPath()))
    .previewWithAuthenticatedState()
}
#endif
