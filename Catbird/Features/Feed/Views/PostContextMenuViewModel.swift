//  Created by Josh LaCalamito on 8/29/24.

import SwiftUI
import Petrel
import PetrelCatbird
import Observation
import OSLog

@Observable
final class PostContextMenuViewModel {
    private(set) var appState: AppState
    private(set) var post: AppBskyFeedDefs.PostView
  private(set) var threadSummaryRequested: Bool
    private(set) var visibilityContext: PostVisibilityContext
    
    private let logger = Logger(subsystem: "blue.catbird", category: "PostContextMenu")
    
    // Callbacks wired by PostView each time a row appears. Nothing renders from them, so
    // they are not observed: assigning them would otherwise re-render the row.

    @ObservationIgnored var onReportPost: (() -> Void)?

    @ObservationIgnored var onAddAuthorToList: (() -> Void)?

    @ObservationIgnored var onToggleBookmark: (() -> Void)?

    // Thread summarization callback, when supported
    @ObservationIgnored var onSummarizeThread: (() -> Void)?

    // Thread moderation and context
    var rootPostURI: ATProtocolURI?
    var rootAuthorDID: String?
    var isReplyHiddenByThreadgate: Bool = false
    private var isPinnedOverride: Bool?
    private var isQuoteDetachedOverride: Bool?

    /// The root URI from the post's own reply record, when present.
    private var embeddedReplyRoot: ATProtocolURI? {
        if let feedPost = post.record.decoded(AppBskyFeedPost.self) {
            return feedPost.reply?.root.uri
        }
        return nil
    }

    var resolvedRootPostURI: ATProtocolURI? {
        rootPostURI ?? embeddedReplyRoot ?? post.uri
    }

    var resolvedRootAuthorDID: String? {
        if let rootAuthorDID = rootAuthorDID {
            return rootAuthorDID
        }
        if let replyRoot = embeddedReplyRoot {
            return replyRoot.authority
        }
        if post.record.decoded(AppBskyFeedPost.self) != nil {
            return post.author.did.didString()
        }
        if let rootURI = rootPostURI {
            return rootURI.authority
        }
        return post.author.did.didString()
    }

    var isRootAuthor: Bool {
        guard let rootDID = resolvedRootAuthorDID else {
            return false
        }
        return rootDID == appState.userDID
    }

    init(
        appState: AppState,
        post: AppBskyFeedDefs.PostView,
        allowsThreadSummary: Bool = false,
        visibilityContext: PostVisibilityContext = .public,
        rootPostURI: ATProtocolURI? = nil,
        rootAuthorDID: String? = nil,
        isReplyHiddenByThreadgate: Bool = false
    ) {
        self.appState = appState
        self.post = post
    self.threadSummaryRequested = allowsThreadSummary
        self.visibilityContext = visibilityContext
        self.rootPostURI = rootPostURI
        self.rootAuthorDID = rootAuthorDID
        self.isReplyHiddenByThreadgate = isReplyHiddenByThreadgate
    }

    func configure(
        appState: AppState,
        post: AppBskyFeedDefs.PostView,
        allowsThreadSummary: Bool = false,
        visibilityContext: PostVisibilityContext = .public,
        rootPostURI: ATProtocolURI? = nil,
        rootAuthorDID: String? = nil,
        isReplyHiddenByThreadgate: Bool = false
    ) {
        self.appState = appState
        self.post = post
    self.threadSummaryRequested = allowsThreadSummary
        self.visibilityContext = visibilityContext
        self.rootPostURI = rootPostURI
        self.rootAuthorDID = rootAuthorDID
        self.isReplyHiddenByThreadgate = isReplyHiddenByThreadgate
        self.isPinnedOverride = nil
        self.isQuoteDetachedOverride = nil
    }

    func deletePost(visibilityContext: PostVisibilityContext? = nil) async {
        let effectiveContext = visibilityContext ?? self.visibilityContext
        switch effectiveContext {
        case .public:
            let did = appState.userDID
            do {
                let input = ComAtprotoRepoDeleteRecord.Input(
                    repo: try ATIdentifier(string: did),
                    collection: AppBskyFeedPost.typeNSID,
                    rkey: try RecordKey(keyString: post.uri.recordKey ?? "")
                )

                let responseCode = try await appState.atProtoClient?.com.atproto.repo.deleteRecord(input: input).responseCode
                if responseCode == 200 {
                    logger.debug("Post deleted successfully")
                    
                    await appState.postShadowManager.updateShadow(forUri: post.uri.uriString()) { shadow in
                        shadow.isDeleted = true
                    }
                    
                    // Show deletion toast and notify invalidations
                    let deletedURI = post.uri.uriString()
                    await MainActor.run {
                        NotificationCenter.default.post(name: .feedPostDeleted, object: deletedURI)
                        appState.stateInvalidationBus.notify(.profileUpdated(did: did))
                        if let rootURI = resolvedRootPostURI?.uriString() {
                            appState.stateInvalidationBus.notify(.threadUpdated(rootUri: rootURI))
                        }
                        appState.toastManager.show(
                            ToastItem(
                                message: String(localized: "Post deleted", comment: "Toast shown when a post is deleted"),
                                icon: "trash.fill",
                                duration: 2.5
                            )
                        )
                    }
                } else {
                    logger.error("Deleting post returned status \(responseCode ?? -1)")
                    await showFailureToast(String(localized: "Couldn’t delete this post. Try again.", comment: "Error toast when post deletion fails"))
                }
            } catch {
                logger.error("Error deleting post: \(error)")
                await showFailureToast(
                    UserFacingError.message(for: error, action: "delete this post")
                )
            }
        case let .circle(circle):
            let did = appState.userDID
            do {
                try await appState.circleService.deletePost(uri: post.uri, circle: circle)
                await appState.postShadowManager.updateShadow(forUri: post.uri.uriString()) { shadow in
                    shadow.isDeleted = true
                }
        let deletedURI = post.uri.uriString()
        await MainActor.run {
          NotificationCenter.default.post(
            name: .circlePostDeleted,
            object: nil,
            userInfo: ["accountDID": did, "postURI": deletedURI]
          )
                    appState.stateInvalidationBus.notify(.feedUpdated(.timeline))
                    appState.stateInvalidationBus.notify(.profileUpdated(did: did))
                    if let rootURI = resolvedRootPostURI?.uriString() {
                        appState.stateInvalidationBus.notify(.threadUpdated(rootUri: rootURI))
                    }
                    appState.toastManager.show(
                        ToastItem(
                            message: String(localized: "Post deleted", comment: "Toast shown when a post is deleted"),
                            icon: "trash.fill",
                            duration: 2.5
                        )
                    )
                }
            } catch {
        logger.error("Error deleting circle post: \(error)")
        await showFailureToast(
          UserFacingError.message(for: error, action: "delete this post")
        )
            }
        }
    }

    @discardableResult
    func blockUser(showFailureToast shouldShowFailureToast: Bool = true) async -> Bool {
        let targetDid = post.author.did.didString()
        do {
            // The MLS-aware coordinator publishes the block record and then leaves
            // every MLS conversation shared with the blocked account.
            if let coordinator = await MainActor.run(body: { appState.mlsBlockCoordinator }) {
                try await coordinator.block(did: targetDid)
            } else {
                guard try await appState.graphManager.block(did: targetDid) else {
                    if shouldShowFailureToast {
                        await showFailureToast(String(localized: "Couldn’t block this account. Try again.", comment: "Error toast when blocking a user fails"))
                    }
                    return false
                }
            }
            await MainActor.run {
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "User blocked", comment: "Toast shown after blocking an account"),
                        icon: "hand.raised.fill",
                        duration: 2.5
                    )
                )
            }
            return true
        } catch {
            logger.error("Error blocking user: \(error)")
            if shouldShowFailureToast {
                await showFailureToast(
                    UserFacingError.message(for: error, action: "block this account")
                )
            }
            return false
        }
    }

    /// Mutes the post's author. A mute with a length ends on its own.
    func muteUser(duration: TimedMuteDuration = .indefinite) async {
        do {
            guard try await appState.mute(did: post.author.did.didString(), for: duration) else {
                await showFailureToast(String(localized: "Couldn’t mute this account. Try again.", comment: "Error toast when muting a user fails"))
                return
            }
            appState.toastManager.show(
                ToastItem(
                    message: duration == .indefinite
                        ? String(localized: "User muted", comment: "Toast shown after muting an account")
                        : String(
                            localized: "User muted \(duration.confirmationPhrase)",
                            comment: "Toast shown after a timed mute. The placeholder is a length such as 'for 24 hours'."
                        ),
                    icon: "speaker.slash.fill",
                    duration: 2.5
                )
            )
        } catch {
            logger.error("Error muting user: \(error)")
            await showFailureToast(
                UserFacingError.message(for: error, action: "mute this account")
            )
        }
    }

    /// Whether this post's thread is currently muted.
    ///
    /// Checks live in-memory overrides first so muting/unmuting from any post or Moderation Settings
    /// updates every visible menu sharing the same thread root synchronously with zero network calls.
    @MainActor
    var isThreadMuted: Bool {
        let rootURI = (resolvedRootPostURI ?? post.uri).uriString()
        if let override = appState.graphManager.threadMuteOverride(for: rootURI) {
            return override
        }
        if appState.timedMuteManager.expiry(for: .thread, subject: rootURI) != nil {
            return true
        }
        if appState.mutedThreadsStore.contains(rootURI) {
            return true
        }
        return post.viewer?.threadMuted == true
    }

    /// Remaining duration description (e.g. "Unmutes in 6 hours") for a timed thread mute, or `nil`.
    @MainActor
    var threadMuteRemainingDescription: String? {
        guard isThreadMuted else { return nil }
        let rootURI = (resolvedRootPostURI ?? post.uri).uriString()
        return appState.timedMuteManager.remainingDescription(for: .thread, subject: rootURI)
    }

    /// Mutes the post's thread. A mute with a length ends on its own.
    func muteThread(duration: TimedMuteDuration = .indefinite) async {
        guard case .public = visibilityContext else {
            logger.debug("muteThread skipped: private circle post context")
            return
        }
        do {
            guard try await appState.muteThread(threadRootUri: resolvedRootPostURI ?? post.uri, for: duration) else {
                await showFailureToast(String(localized: "Couldn’t mute this thread. Try again.", comment: "Error toast when muting a thread fails"))
                return
            }
            appState.toastManager.show(
                ToastItem(
                    message: duration == .indefinite
                        ? String(localized: "Thread muted", comment: "Toast shown after muting a thread")
                        : String(
                            localized: "Thread muted \(duration.confirmationPhrase)",
                            comment: "Toast shown after a timed thread mute. The placeholder is a length such as 'for 24 hours'."
                        ),
                    icon: "bell.slash.fill",
                    duration: 2.5
                )
            )
        } catch {
            logger.error("Error muting thread: \(error)")
            await showFailureToast(
                UserFacingError.message(for: error, action: "mute this thread")
            )
        }
    }

    /// Unmutes the post's thread to re-enable notifications.
    func unmuteThread() async {
        guard case .public = visibilityContext else {
            logger.debug("unmuteThread skipped: private circle post context")
            return
        }
        do {
            guard try await appState.unmuteThread(threadRootUri: resolvedRootPostURI ?? post.uri) else {
                await showFailureToast(String(localized: "Couldn’t unmute this thread. Try again.", comment: "Error toast when unmuting a thread fails"))
                return
            }
            await MainActor.run {
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "Thread unmuted", comment: "Toast shown after unmuting a thread"),
                        icon: "bell.fill",
                        duration: 2.5
                    )
                )
            }
        } catch {
            logger.error("Error unmuting thread: \(error)")
            await showFailureToast(
                UserFacingError.message(for: error, action: "unmute this thread")
            )
        }
    }

    /// Shows a failure toast; a `nil` message (a cancelled request) shows nothing.
    private func showFailureToast(_ message: String?) async {
        guard let message else { return }
        await MainActor.run {
            appState.toastManager.show(
                ToastItem(
                    message: message,
                    icon: "exclamationmark.triangle.fill",
                    duration: 3
                )
            )
        }
    }

    func hidePost() async {
        let postURI = post.uri.uriString()
        let saved = await appState.postHidingManager.hidePost(postURI)
        logger.debug("Post hidden: \(postURI), saved: \(saved)")
        
        // Show confirmation toast
        await MainActor.run {
            if saved {
                NotificationCenter.default.post(name: .feedPostVisibilityChanged, object: nil)
            }
            appState.toastManager.show(saved
                ? ToastItem(message: String(localized: "Post hidden", comment: "Toast shown after hiding a post"), icon: "checkmark.circle.fill")
                : ToastItem(message: String(localized: "Couldn’t hide post. Try again.", comment: "Error toast when hiding a post fails"), icon: "exclamationmark.triangle.fill"))
        }
    }
    
    func unhidePost() async {
        let postURI = post.uri.uriString()
        let saved = await appState.postHidingManager.unhidePost(postURI)
        logger.debug("Post unhidden: \(postURI), saved: \(saved)")
        
        // Show confirmation toast
        await MainActor.run {
            if saved {
                NotificationCenter.default.post(name: .feedPostVisibilityChanged, object: nil)
            }
            appState.toastManager.show(saved
                ? ToastItem(message: String(localized: "Post unhidden", comment: "Toast shown after unhiding a post"), icon: "checkmark.circle.fill")
                : ToastItem(message: String(localized: "Couldn’t unhide post. Try again.", comment: "Error toast when unhiding a post fails"), icon: "exclamationmark.triangle.fill"))
        }
    }
    
    @MainActor var isPostHidden: Bool {
        appState.postHidingManager.isHidden(post.uri.uriString())
    }
    var isPinned: Bool {
        if let override = isPinnedOverride {
            return override
        }
        return post.viewer?.pinned == true
    }

    func togglePin() async {
        let did = appState.userDID
        let postURI = post.uri.uriString()
        do {
            if isPinned {
                try await appState.postManager.unpinPost()
                await appState.postShadowManager.updateShadow(forUri: postURI) { shadow in
                    shadow.pinned = false
                }
                await MainActor.run {
                    isPinnedOverride = false
                    appState.stateInvalidationBus.notify(.profileUpdated(did: did))
                    appState.stateInvalidationBus.notify(.feedUpdated(.author(did)))
                    appState.toastManager.show(
                        ToastItem(
                            message: String(localized: "Post unpinned from profile", comment: "Toast shown after unpinning a post from the user's profile"),
                            icon: "pin.slash.fill",
                            duration: 2.5
                        )
                    )
                }
            } else {
                var previousPinnedUri: String?
                if let client = appState.atProtoClient {
                    let getRecordParams = ComAtprotoRepoGetRecord.Parameters(
                        repo: try ATIdentifier(string: did),
                        collection: AppBskyActorProfile.typeNSID,
                        rkey: RecordKey.selfKey
                    )
                    if let (_, output) = try? await client.com.atproto.repo.getRecord(input: getRecordParams),
                       let existingRecord = output,
                       let existingProfile = existingRecord.value.decoded(AppBskyActorProfile.self),
                       let pinnedRef = existingProfile.pinnedPost {
                        previousPinnedUri = pinnedRef.uri.uriString()
                    }
                }

                try await appState.postManager.pinPost(uri: post.uri, cid: post.cid.string)

                if let prevUri = previousPinnedUri, prevUri != postURI {
                    await appState.postShadowManager.updateShadow(forUri: prevUri) { shadow in
                        shadow.pinned = false
                    }
                }

                await appState.postShadowManager.updateShadow(forUri: postURI) { shadow in
                    shadow.pinned = true
                }
                await MainActor.run {
                    isPinnedOverride = true
                    appState.stateInvalidationBus.notify(.profileUpdated(did: did))
                    appState.stateInvalidationBus.notify(.feedUpdated(.author(did)))
                    appState.toastManager.show(
                        ToastItem(
                            message: String(localized: "Post pinned to profile", comment: "Toast shown after pinning a post to the user's profile"),
                            icon: "pin.fill",
                            duration: 2.5
                        )
                    )
                }
            }
        } catch {
            logger.error("Error toggling pinned post: \(error)")
            await MainActor.run {
                appState.toastManager.show(
                    ToastItem(
                        message: UserFacingError.message(for: error, action: "update your pinned post")
                            ?? String(localized: "Couldn’t update your pinned post. Try again.", comment: "Error toast when pinning or unpinning a post fails"),
                        icon: "exclamationmark.triangle.fill",
                        duration: 2.5
                    )
                )
            }
        }
    }

    // MARK: - Detached / Quote Posts (G14)

    /// The quoted post URI if this post quotes a post authored by the signed-in user.
    var quotedPostURI: ATProtocolURI? {
        let did = appState.userDID
        guard let embed = post.embed else { return nil }
        switch embed {
        case .appBskyEmbedRecordView(let recordView):
            switch recordView.record {
            case .appBskyEmbedRecordViewRecord(let viewRecord):
                if viewRecord.author.did.didString() == did {
                    return viewRecord.uri
                }
            case .appBskyEmbedRecordViewDetached(let viewDetached):
                if viewDetached.uri.authority == did {
                    return viewDetached.uri
                }
            case .appBskyEmbedRecordViewNotFound, .appBskyEmbedRecordViewBlocked, .appBskyFeedDefsGeneratorView,
                 .appBskyGraphDefsListView, .appBskyLabelerDefsLabelerView, .appBskyGraphDefsStarterPackViewBasic,
                 .unexpected:
                break
            }
        case .appBskyEmbedRecordWithMediaView(let recordWithMediaView):
            switch recordWithMediaView.record.record {
            case .appBskyEmbedRecordViewRecord(let viewRecord):
                if viewRecord.author.did.didString() == did {
                    return viewRecord.uri
                }
            case .appBskyEmbedRecordViewDetached(let viewDetached):
                if viewDetached.uri.authority == did {
                    return viewDetached.uri
                }
            case .appBskyEmbedRecordViewNotFound, .appBskyEmbedRecordViewBlocked, .appBskyFeedDefsGeneratorView,
                 .appBskyGraphDefsListView, .appBskyLabelerDefsLabelerView, .appBskyGraphDefsStarterPackViewBasic,
                 .unexpected:
                break
            }
        case .appBskyEmbedImagesView, .appBskyEmbedExternalView, .appBskyEmbedVideoView, .appBskyEmbedGalleryView, .unexpected:
            break
        }
        return nil
    }

    /// Whether this post's quote of the signed-in user's post is currently detached.
    var isQuoteDetached: Bool {
        if let override = isQuoteDetachedOverride {
            return override
        }
        guard let embed = post.embed else { return false }
        switch embed {
        case .appBskyEmbedRecordView(let recordView):
            if case .appBskyEmbedRecordViewDetached = recordView.record {
                return true
            }
        case .appBskyEmbedRecordWithMediaView(let recordWithMediaView):
            if case .appBskyEmbedRecordViewDetached = recordWithMediaView.record.record {
                return true
            }
        default:
            break
        }
        return false
    }

    func detachQuote() async {
        guard let quotedURI = quotedPostURI else { return }
        do {
            try await appState.postManager.setQuoteDetached(
                quotedPostURI: quotedURI,
                quotePostURI: post.uri,
                detached: true
            )
            let rootURI = resolvedRootPostURI?.uriString() ?? post.uri.uriString()
            await appState.postShadowManager.updateShadow(forUri: post.uri.uriString()) { shadow in
                if case .appBskyEmbedRecordView = self.post.embed {
                    let detachedRecord = AppBskyEmbedRecord.ViewRecordUnion.appBskyEmbedRecordViewDetached(
                        AppBskyEmbedRecord.ViewDetached(uri: quotedURI, detached: true)
                    )
                    let newRecordView = AppBskyEmbedRecord.View(record: detachedRecord)
                    shadow.embed = .appBskyEmbedRecordView(newRecordView)
                } else if case .appBskyEmbedRecordWithMediaView(let rwmView) = self.post.embed {
                    let detachedRecord = AppBskyEmbedRecord.ViewRecordUnion.appBskyEmbedRecordViewDetached(
                        AppBskyEmbedRecord.ViewDetached(uri: quotedURI, detached: true)
                    )
                    let newRecordView = AppBskyEmbedRecord.View(record: detachedRecord)
                    let newRwmView = AppBskyEmbedRecordWithMedia.View(record: newRecordView, media: rwmView.media)
                    shadow.embed = .appBskyEmbedRecordWithMediaView(newRwmView)
                }
            }
            await MainActor.run {
                isQuoteDetachedOverride = true
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "Quote detached", comment: "Toast shown after detaching a quote post"),
                        icon: "checkmark.circle.fill",
                        duration: 2.5
                    )
                )
                appState.stateInvalidationBus.notify(.threadUpdated(rootUri: rootURI))
            }
        } catch {
            logger.error("Error detaching quote: \(error)")
            await MainActor.run {
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "Couldn’t detach the quote. Try again.", comment: "Error toast when detaching a quote post fails"),
                        icon: "exclamationmark.triangle.fill",
                        duration: 2.5
                    )
                )
            }
        }
    }

    func reattachQuote() async {
        guard let quotedURI = quotedPostURI else { return }
        do {
            try await appState.postManager.setQuoteDetached(
                quotedPostURI: quotedURI,
                quotePostURI: post.uri,
                detached: false
            )
            let rootURI = resolvedRootPostURI?.uriString() ?? post.uri.uriString()
            await appState.postShadowManager.updateShadow(forUri: post.uri.uriString()) { shadow in
                shadow.embed = self.post.embed
            }
            await MainActor.run {
                isQuoteDetachedOverride = false
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "Quote re-attached", comment: "Toast shown after re-attaching a quote post"),
                        icon: "checkmark.circle.fill",
                        duration: 2.5
                    )
                )
                appState.stateInvalidationBus.notify(.threadUpdated(rootUri: rootURI))
            }
        } catch {
            logger.error("Error reattaching quote: \(error)")
            await MainActor.run {
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "Couldn’t re-attach the quote. Try again.", comment: "Error toast when re-attaching a quote post fails"),
                        icon: "exclamationmark.triangle.fill",
                        duration: 2.5
                    )
                )
            }
        }
    }

    // MARK: - Threadgate Reply Moderation (G13)

    func hideReplyForEveryone() async {
        guard let rootURI = resolvedRootPostURI else { return }
        do {
            try await appState.postManager.setReplyHidden(
                rootPostURI: rootURI,
                replyURI: post.uri,
                hidden: true
            )
            await MainActor.run {
                isReplyHiddenByThreadgate = true
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "Reply hidden for everyone", comment: "Toast shown after hiding a reply for all viewers"),
                        icon: "eye.slash",
                        duration: 2.5
                    )
                )
                appState.stateInvalidationBus.notify(.threadUpdated(rootUri: rootURI.uriString()))
            }
        } catch {
            logger.error("Error hiding reply for everyone: \(error)")
            await MainActor.run {
                appState.toastManager.show(
                    ToastItem(
                        message: UserFacingError.message(for: error, action: "hide this reply")
                            ?? String(localized: "Couldn’t hide this reply. Try again.", comment: "Error toast when hiding a reply for everyone fails"),
                        icon: "exclamationmark.triangle.fill",
                        duration: 2.5
                    )
                )
            }
        }
    }

    func unhideReplyForEveryone() async {
        guard let rootURI = resolvedRootPostURI else { return }
        do {
            try await appState.postManager.setReplyHidden(
                rootPostURI: rootURI,
                replyURI: post.uri,
                hidden: false
            )
            await MainActor.run {
                isReplyHiddenByThreadgate = false
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "Reply visible to everyone", comment: "Toast shown after making a reply visible to all viewers"),
                        icon: "eye",
                        duration: 2.5
                    )
                )
                appState.stateInvalidationBus.notify(.threadUpdated(rootUri: rootURI.uriString()))
            }
        } catch {
            logger.error("Error showing reply for everyone: \(error)")
            await MainActor.run {
                appState.toastManager.show(
                    ToastItem(
                        message: UserFacingError.message(for: error, action: "show this reply")
                            ?? String(localized: "Couldn’t show this reply. Try again.", comment: "Error toast when unhiding a reply for everyone fails"),
                        icon: "exclamationmark.triangle.fill",
                        duration: 2.5
                    )
                )
            }
        }
    }

    func addAuthorToList() {
        // Trigger the add to list callback
        onAddAuthorToList?()
    }
    
    func toggleBookmark() {
        // Trigger the bookmark callback
        onToggleBookmark?()
    }
    

    /// Send "show more like this" feedback to the feed the post is shown in
    @MainActor
    func sendShowMore(target: FeedInteractionTarget) {
        appState.feedFeedbackManager.sendShowMore(postURI: post.uri, target: target)
        logger.debug("Sent 'show more' feedback for post: \(self.post.uri.uriString())")
        
        // Show confirmation toast
        appState.toastManager.show(
            ToastItem(
                message: String(localized: "Feedback sent", comment: "Toast shown after sending custom feed feedback"),
                icon: "checkmark.circle.fill"
            )
        )
    }
    
    /// Send "show less like this" feedback to the feed the post is shown in
    @MainActor
    func sendShowLess(target: FeedInteractionTarget) {
        appState.feedFeedbackManager.sendShowLess(postURI: post.uri, target: target)
        logger.debug("Sent 'show less' feedback for post: \(self.post.uri.uriString())")
        
        // Show confirmation toast
        appState.toastManager.show(
            ToastItem(
                message: String(localized: "Feedback sent", comment: "Toast shown after sending custom feed feedback"),
                icon: "checkmark.circle.fill"
            )
        )
    }
    
    /// Creates a report subject for this post
    func createReportSubject() -> ComAtprotoModerationCreateReport.InputSubjectUnion {
        return .comAtprotoRepoStrongRef(
            ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
        )
    }
    
    /// Returns a description of the post for reporting purposes
    func getReportDescription() -> String {
        return String(
            localized: "Post by @\(post.author.handle.description)",
            comment: "Description of a reported post — variable is the author's handle"
        )
    }
}

extension PostContextMenuViewModel {
  var allowsThreadSummary: Bool {
    guard threadSummaryRequested, visibilityContext == .public else { return false }
    if (post.replyCount ?? 0) > 0 { return true }
    // The thread action on a leaf reply opens the original post's conversation.
    guard let embeddedReplyRoot else { return false }
    return embeddedReplyRoot != post.uri
  }

    /// Plaintext items, or an encrypted item's decrypted post from `opened`.
    static func forCircleItem(
        _ item: BlueCatbirdCircleDefs.FeedItem,
        opened: CircleOpenedItem? = nil,
        appState: AppState,
        allowsThreadSummary: Bool = false
    ) -> PostContextMenuViewModel? {
        guard let feedViewPost = item.post.feedViewPost ?? opened?.feedViewPost else { return nil }
        return PostContextMenuViewModel(
            appState: appState,
            post: feedViewPost.post,
            allowsThreadSummary: allowsThreadSummary,
            visibilityContext: .circle(item.circle)
        )
    }

    public static func forCircle(
        post: AppBskyFeedDefs.PostView,
        circle: CircleSummary,
        appState: AppState,
        allowsThreadSummary: Bool = false
    ) -> PostContextMenuViewModel {
        PostContextMenuViewModel(
            appState: appState,
            post: post,
            allowsThreadSummary: allowsThreadSummary,
            visibilityContext: .circle(circle)
        )
    }
}

extension Notification.Name {
    static let threadUpdated = Notification.Name("ThreadUpdated")
    static let feedUpdated = Notification.Name("FeedUpdated")
}
