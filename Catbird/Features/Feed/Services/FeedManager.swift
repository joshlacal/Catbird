import Foundation
import Petrel

/// Manager class responsible for fetching feed data based on specified fetch types
final class FeedManager {
    // MARK: - Properties
    
    private let client: ATProtoClient?
    private let fetchOverride: (@Sendable (FetchType, String?) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?))?
    var fetchType: FetchType
    
    // MARK: - Initialization
    
    init(
        client: ATProtoClient?,
        fetchType: FetchType = .timeline,
        fetchOverride: (@Sendable (FetchType, String?) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?))? = nil
    ) {
        self.client = client
        self.fetchType = fetchType
        self.fetchOverride = fetchOverride
    }
    
    // MARK: - Feed Fetching
    
    func fetchFeed(
        fetchType: FetchType,
        cursor: String?
    ) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?) {
        if let fetchOverride {
            return try await fetchOverride(fetchType, cursor)
        }

        guard let client = client else {
            throw FeedError.clientNotAvailable
        }
        
        let feedName = fetchType.displayName
        if #available(iOS 26, macOS 26, *) {
          await MetricKitSignposts.beginFeedLoad(feedName: feedName)
        }
        let perfSignpostId = PerformanceSignposts.beginFeedLoad(feedName: feedName)

        do {
            let result: ([AppBskyFeedDefs.FeedViewPost], String?)
            switch fetchType {
            case .timeline:
                result = try await fetchTimeline(client: client, cursor: cursor)
            case .list(let listUri):
                result = try await fetchListFeed(client: client, listUri: listUri, cursor: cursor)
            case .feed(let generatorUri):
                result = try await fetchCustomFeed(client: client, generatorUri: generatorUri, cursor: cursor)
            case .author(let did):
                result = try await fetchAuthorFeed(client: client, did: did, cursor: cursor)
            case .likes(let did):
                result = try await fetchAuthorLikes(client: client, did: did, cursor: cursor)
            }
            if #available(iOS 26, macOS 26, *) {
              await MetricKitSignposts.endFeedLoad(feedName: feedName, postCount: result.0.count, success: true)
            }
            PerformanceSignposts.endFeedLoad(id: perfSignpostId, postCount: result.0.count, success: true)
            return result
        } catch {
            if #available(iOS 26, macOS 26, *) {
              await MetricKitSignposts.endFeedLoad(feedName: feedName, success: false)
            }
            PerformanceSignposts.endFeedLoad(id: perfSignpostId, postCount: 0, success: false)
            throw error
        }
    }
    
    /// Lightweight head peek that fetches up to `limit` newest posts without mutating `FeedModel.posts`.
    func peekFeedHead(
        fetchType: FetchType,
        limit: Int = 15
    ) async throws -> [AppBskyFeedDefs.FeedViewPost] {
        guard let client = client else {
            throw FeedError.clientNotAvailable
        }

        let clampedLimit = max(1, min(limit, 50))
        let result: ([AppBskyFeedDefs.FeedViewPost], String?)
        switch fetchType {
        case .timeline:
            result = try await fetchTimeline(client: client, cursor: nil, limit: clampedLimit)
        case .list(let listUri):
            result = try await fetchListFeed(client: client, listUri: listUri, cursor: nil, limit: clampedLimit)
        case .feed(let generatorUri):
            result = try await fetchCustomFeed(client: client, generatorUri: generatorUri, cursor: nil, limit: clampedLimit)
        case .author(let did):
            result = try await fetchAuthorFeed(client: client, did: did, cursor: nil, limit: clampedLimit)
        case .likes(let did):
            result = try await fetchAuthorLikes(client: client, did: did, cursor: nil, limit: clampedLimit)
        }
        return result.0
    }
    
    // MARK: - Specific Feed Fetchers
    
    private func fetchTimeline(
        client: ATProtoClient,
        cursor: String?,
        limit: Int = 50
    ) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?) {
        let params = AppBskyFeedGetTimeline.Parameters(
            algorithm: nil,
            limit: limit,
            cursor: cursor
        )
        
        let (responseCode, response) = try await client.app.bsky.feed.getTimeline(input: params)
        
        guard responseCode == 200, let response = response else {
            throw FeedError.requestFailed(statusCode: responseCode)
        }
        
        return (response.feed, response.cursor)
    }
        
    private func fetchListFeed(
        client: ATProtoClient,
        listUri: ATProtocolURI,
        cursor: String?,
        limit: Int = 50
    ) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?) {
        let params = AppBskyFeedGetListFeed.Parameters(
            list: listUri,
            limit: limit,
            cursor: cursor
        )
        
        let (responseCode, response) = try await client.app.bsky.feed.getListFeed(input: params)
        
        guard responseCode == 200, let response = response else {
            throw FeedError.requestFailed(statusCode: responseCode)
        }
        
        return (response.feed, response.cursor)
    }
    
    public static func fetchCustomFeed(
        client: ATProtoClient,
        generatorUri: ATProtocolURI,
        cursor: String? = nil,
        limit: Int = 50
    ) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?) {
        if let trendId = ClusterTrendItem.parseTrendFeedURI(generatorUri.uriString()) {
            let result = try await LiveCatbirdIntelligenceService.fetchClusterTrendFeedPosts(
                client: client,
                trendId: trendId,
                cursor: cursor,
                limit: limit
            )
            return (result.posts, result.cursor)
        }

        let params = AppBskyFeedGetFeed.Parameters(
            feed: generatorUri,
            limit: limit,
            cursor: cursor
        )

        let (responseCode, response) = try await BlueskyTopicsHeader.performFeed(
            feedURI: params.feed.uriString(), client: client
        ) {
            try await client.app.bsky.feed.getFeed(input: params)
        }

        guard responseCode == 200, let response = response else {
            throw FeedError.requestFailed(statusCode: responseCode)
        }

        return (response.feed, response.cursor)
    }
    
    public func fetchCustomFeed(
        client: ATProtoClient,
        generatorUri: ATProtocolURI,
        cursor: String? = nil,
        limit: Int = 50
    ) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?) {
        try await Self.fetchCustomFeed(client: client, generatorUri: generatorUri, cursor: cursor, limit: limit)
    }
    
    private func fetchAuthorFeed(
        client: ATProtoClient,
        did: String,
        cursor: String?,
        limit: Int = 50
    ) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?) {
        let params = AppBskyFeedGetAuthorFeed.Parameters(
            actor: try ATIdentifier(string: did),
            limit: limit,
            cursor: cursor
        )
        
        let (responseCode, response) = try await client.app.bsky.feed.getAuthorFeed(input: params)
        
        guard responseCode == 200, let response = response else {
            throw FeedError.requestFailed(statusCode: responseCode)
        }
        
        return (response.feed, response.cursor)
    }
    
    private func fetchAuthorLikes(
        client: ATProtoClient,
        did: String,
        cursor: String?,
        limit: Int = 50
    ) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?) {
        let currentUserDID = try? await client.getDid()
        guard currentUserDID == did else {
            let result = try await ActorLikesRecordFetcher.fetchLikedPosts(
                client: client,
                actorDID: did,
                cursor: cursor,
                limit: limit
            )
            let feedPosts = result.posts.map {
                AppBskyFeedDefs.FeedViewPost(
                    post: $0,
                    reply: nil,
                    reason: nil,
                    feedContext: nil,
                    reqId: nil
                )
            }
            return (feedPosts, result.cursor)
        }

        let params = AppBskyFeedGetActorLikes.Parameters(
            actor: try ATIdentifier(string: did),
            limit: limit,
            cursor: cursor
        )
        
        let (responseCode, response) = try await client.app.bsky.feed.getActorLikes(input: params)
        
        guard responseCode == 200, let response = response else {
            throw FeedError.requestFailed(statusCode: responseCode)
        }
        
        return (response.feed, response.cursor)
    }
    
    // MARK: - Update Fetch Type
    
    func updateFetchType(_ newFetchType: FetchType) {
        self.fetchType = newFetchType
    }
}

// MARK: - Error Types

enum FeedError: LocalizedError {
    case clientNotAvailable
    case requestFailed(statusCode: Int)
    case noResponse
    
    var errorDescription: String? {
        switch self {
        case .clientNotAvailable:
            return String(localized: "You’re signed out. Sign in again to see this feed.", comment: "Error when fetching a feed while signed out")
        case .requestFailed(let statusCode):
            if statusCode == 429 {
                return String(localized: "Too many requests. Try again in a moment.", comment: "Error when rate limited while fetching a feed")
            }
            return String(localized: "This feed couldn’t be loaded. Try again.", comment: "Error when a feed request fails")
        case .noResponse:
            return String(localized: "This feed couldn’t be loaded. Try again.", comment: "Error when a feed request fails")
        }
    }
}
