//
//  ActionButtonViewModel.swift
//  Catbird
//
//  Created by Josh LaCalamito on 7/28/24.
//

import Petrel
import Foundation
import Observation
import SwiftUI

/// ViewModel to handle post interaction actions like liking, reposting, and sharing
@Observable final class ActionButtonViewModel {
    // MARK: - Properties

    /// The unique identifier for the post
    @ObservationIgnored let postId: String

    /// The post view model that handles actual interactions
    @ObservationIgnored private let postViewModel: PostViewModel

    /// Capabilities for interaction based on post visibility context
    var capabilities: PostCapabilities {
        postViewModel.capabilities
    }

    /// Reference to the app state
    @ObservationIgnored let appState: AppState

    // MARK: - Initialization

    init(postId: String, postViewModel: PostViewModel, appState: AppState) {
        self.postId = postId
        self.appState = appState
        self.postViewModel = postViewModel
    }

    // MARK: - Interaction Methods

    func toggleLike(feedInteractionTarget: FeedInteractionTarget? = nil) async throws {
        try await postViewModel.toggleLike(feedInteractionTarget: feedInteractionTarget)
    }

    func toggleRepost(feedInteractionTarget: FeedInteractionTarget? = nil) async throws {
        guard postViewModel.capabilities.canRepost else { return }
        guard try await postViewModel.toggleRepost(feedInteractionTarget: feedInteractionTarget) else {
            throw PostViewModel.PostViewModelError.requestFailed
        }
    }

    /// Fast boolean check avoiding 4 URL allocations on every post row's `actionBarState`.
    static func canShareURL(for post: AppBskyFeedDefs.PostView) -> Bool {
        guard let recordKey = post.uri.recordKey, !recordKey.isEmpty else { return false }
        let handle = post.author.handle.description
        let identifier = (handle.isEmpty || handle == "handle.invalid") ? post.author.did.didString() : handle
        return !identifier.isEmpty
    }

    /// One URL source for Copy Link, native sharing and chat handoffs.
    static func shareURL(for post: AppBskyFeedDefs.PostView) -> URL? {
        shareURL(handle: post.author.handle.description, did: post.author.did.didString(), recordKey: post.uri.recordKey)
    }

    static func shareURL(handle: String, did: String, recordKey: String?) -> URL? {
        guard let recordKey, !recordKey.isEmpty else { return nil }
        let identifier = handle.isEmpty || handle == "handle.invalid" ? did : handle
        guard !identifier.isEmpty else { return nil }
        return URL(string: "https://bsky.app")?
            .appendingPathComponent("profile")
            .appendingPathComponent(identifier)
            .appendingPathComponent("post")
            .appendingPathComponent(recordKey)
    }

    func createQuotePost(text: String) async throws -> Bool {
        guard postViewModel.capabilities.canQuote else { return false }
        return try await postViewModel.createQuotePost(text: text)
    }
}
