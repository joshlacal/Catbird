//
//  FollowViewModel.swift
//  Catbird
//
//  Created by Josh LaCalamito on 4/3/25.
//

import Foundation
import Petrel
import Observation
import OSLog

@MainActor
@Observable final class FollowViewModel {
    enum Sort: String {
      case latest, top
    }

    private(set) var order: Sort?
    private let client: ATProtoClient?
    private let userDID: String  // This is the DID of the profile we're viewing
    private let logger = Logger(subsystem: "blue.catbird", category: "FollowViewModel")

    private(set) var isLoadingMore = false
    private(set) var error: Error?

    private(set) var follows: [AppBskyActorDefs.ProfileView] = []
    private(set) var followers: [AppBskyActorDefs.ProfileView] = []

    private var followsCursor: String?
    private var followersCursor: String?

    private(set) var hasMoreFollows = false
    private(set) var hasMoreFollowers = false

    /// Set after the first page responds (successfully or not), so empty states never show
    /// before anything has loaded.
    private(set) var hasLoadedFollows = false
    private(set) var hasLoadedFollowers = false

    init(client: ATProtoClient?, userDID: String) {
      self.client = client
      self.userDID = userDID
    }
    
    /// Each cursor belongs to one actor and one server-side ordering.
    func selectOrder(_ selection: Sort) {
      guard !isLoadingMore, order != selection else { return }
      order = selection
      followsCursor = nil
      followersCursor = nil
      follows = []
      followers = []
      hasLoadedFollows = false
      hasLoadedFollowers = false
      hasMoreFollows = false
      hasMoreFollowers = false
      error = nil
    }

    func setDefaultOrder(viewer: String) {
      if order == nil { selectOrder(viewer == userDID ? .latest : .top) }
    }

    /// Reloads following from the first page.
    func refreshFollowing() async {
        guard !isLoadingMore else { return }
        followsCursor = nil
        await loadFollowing(replacing: true)
    }

    /// Reloads followers from the first page.
    func refreshFollowers() async {
        guard !isLoadingMore else { return }
        followersCursor = nil
        await loadFollowers(replacing: true)
    }

    /// Load user following
      func loadFollowing(replacing: Bool = false) async {
          guard let client = client, !isLoadingMore else { return }

          isLoadingMore = true
          error = nil

          do {
            let params = AppBskyGraphGetFollows.Parameters(
              actor: try ATIdentifier(string: userDID),
              limit: 20,
              cursor: followsCursor,
              sort: order?.rawValue
            )

            let (responseCode, output) = try await client.app.bsky.graph.getFollows(input: params)

            if responseCode == 200, let follows = output?.follows {
              await MainActor.run {
                if replacing || self.follows.isEmpty {
                  self.follows = follows
                } else {
                  self.follows.append(contentsOf: follows)
                }
                self.followsCursor = output?.cursor
                self.hasMoreFollows = output?.cursor != nil
                self.isLoadingMore = false
                self.hasLoadedFollows = true
              }
            } else {
              logger.warning("Failed to load follows: HTTP \(responseCode)")
              await MainActor.run { 
                self.isLoadingMore = false 
                self.hasLoadedFollows = true
                self.error = NSError(
                  domain: "FollowError",
                  code: responseCode,
                  userInfo: [
                    NSLocalizedDescriptionKey: String(
                      localized: "Couldn’t load following.",
                      comment: "Error message when loading the list of accounts a user follows fails."
                    )
                  ]
                )
              }
            }
          } catch {
            logger.error("Error loading follows: \(error.localizedDescription)")
            await MainActor.run { 
              self.isLoadingMore = false 
              self.hasLoadedFollows = true
              self.error = error
            }
          }
      }
      
      /// Load user followers
      func loadFollowers(replacing: Bool = false) async {
          guard let client = client, !isLoadingMore else { return }

          isLoadingMore = true
          error = nil

          do {
              let params = AppBskyGraphGetFollowers.Parameters(
                  actor: try ATIdentifier(string: userDID),
                  limit: 20,
                  cursor: followersCursor,
                  sort: order?.rawValue
              )

              let (responseCode, output) = try await client.app.bsky.graph.getFollowers(input: params)

              if responseCode == 200, let followers = output?.followers {
                  await MainActor.run {
                      self.isLoadingMore = false
                      // Handle followers data here
                      if replacing || self.followers.isEmpty {
                          self.followers = followers
                      } else {
                          self.followers.append(contentsOf: followers)
                      }
                      self.followersCursor = output?.cursor
                      self.hasMoreFollowers = output?.cursor != nil
                      self.isLoadingMore = false
                      self.hasLoadedFollowers = true

                  }
              } else {
                  logger.warning("Failed to load followers: HTTP \(responseCode)")
                  await MainActor.run { 
                    self.isLoadingMore = false 
                    self.hasLoadedFollowers = true
                    self.error = NSError(
                      domain: "FollowError",
                      code: responseCode,
                      userInfo: [
                        NSLocalizedDescriptionKey: String(
                          localized: "Couldn’t load followers.",
                          comment: "Error message when loading a user's followers fails."
                        )
                      ]
                    )
                  }
              }
          } catch {
              logger.error("Error loading followers: \(error.localizedDescription)")
              await MainActor.run { 
                self.isLoadingMore = false 
                self.hasLoadedFollowers = true
                self.error = error
              }
          }
      }
      
      /// Clears the current error state
      func clearError() {
          error = nil
      }

}
