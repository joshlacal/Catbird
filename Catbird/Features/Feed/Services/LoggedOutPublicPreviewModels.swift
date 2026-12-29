//
//  LoggedOutPublicPreviewModels.swift
//  Catbird
//
//  Models and pure visibility classifiers for the read-only Logged-Out Public View.
//

import Foundation
import Petrel

// MARK: - Preview Target

enum LoggedOutPreviewTarget: Identifiable, Hashable, Sendable {
  struct PostContext: Hashable, Sendable {
    let uriString: String
    let authorHandle: String
    let authorDID: String
    let sourceAuthorLabels: [String]
    let sourcePostLabels: [String]
    let sourceThreadgateSummary: String?

    init(
      uriString: String,
      authorHandle: String,
      authorDID: String,
      sourceAuthorLabels: [String] = [],
      sourcePostLabels: [String] = [],
      sourceThreadgateSummary: String? = nil
    ) {
      self.uriString = uriString
      self.authorHandle = authorHandle
      self.authorDID = authorDID
      self.sourceAuthorLabels = sourceAuthorLabels
      self.sourcePostLabels = sourcePostLabels
      self.sourceThreadgateSummary = sourceThreadgateSummary
    }

    init(post: AppBskyFeedDefs.PostView) {
      self.uriString = post.uri.uriString()
      self.authorHandle = post.author.handle.description
      self.authorDID = post.author.did.didString()
      self.sourceAuthorLabels = (post.author.labels ?? []).map(\.val)
      self.sourcePostLabels = (post.labels ?? []).map(\.val)
      self.sourceThreadgateSummary = LoggedOutPublicPreviewService.summarizeThreadgate(post.threadgate)
    }
  }

  struct ProfileContext: Hashable, Sendable {
    let did: String
    let handle: String
    let displayName: String?
    let sourceAccountLabels: [String]

    init(
      did: String,
      handle: String,
      displayName: String? = nil,
      sourceAccountLabels: [String] = []
    ) {
      self.did = did
      self.handle = handle
      self.displayName = displayName
      self.sourceAccountLabels = sourceAccountLabels
    }

    init(profile: AppBskyActorDefs.ProfileViewDetailed) {
      self.did = profile.did.didString()
      self.handle = profile.handle.description
      self.displayName = profile.displayName
      self.sourceAccountLabels = (profile.labels ?? []).map(\.val)
    }
  }

  case post(PostContext)
  case profile(ProfileContext)

  var id: String {
    switch self {
    case .post(let ctx): "post:\(ctx.uriString)"
    case .profile(let ctx): "profile:\(ctx.did)"
    }
  }
}

// MARK: - Visibility Explanation & Snapshots

struct LoggedOutVisibilityExplanation: Identifiable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case noUnauthenticatedOptOut
    case moderationLabels([String])
    case threadgateRestricted(String)
    case notFoundOrUnavailable
  }

  let id: String
  let kind: Kind
  let title: String
  let detail: String
  let tone: CatbirdTone
}

struct LoggedOutPostPreviewSnapshot: Sendable {
  let post: AppBskyFeedDefs.PostView?
  let isPubliclyVisible: Bool
  let explanations: [LoggedOutVisibilityExplanation]
  let fetchedAt: Date
}

struct LoggedOutProfilePreviewSnapshot: Sendable {
  let profile: AppBskyActorDefs.ProfileViewDetailed?
  let recentPosts: [AppBskyFeedDefs.FeedViewPost]
  let isPubliclyVisible: Bool
  let explanations: [LoggedOutVisibilityExplanation]
  let fetchedAt: Date
}

struct LoggedOutPostVisibilityInput: Sendable {
  let fetchedPost: AppBskyFeedDefs.PostView?
  let unavailableReason: String?
  let sourceAuthorLabels: [String]
  let sourcePostLabels: [String]
  let threadgateSummary: String?
  let authorHandle: String
}

// MARK: - Pure Visibility Classifier

enum LoggedOutVisibilityClassifier: Sendable {
  static let noUnauthenticatedLabelValue = "!no-unauthenticated"
  private static let hardHideLabels: Set<String> = ["!hide", "!takedown", "!suspend"]

  static func classifyPost(
    _ input: LoggedOutPostVisibilityInput
  ) -> (isVisible: Bool, explanations: [LoggedOutVisibilityExplanation]) {
    let publicAuthorLabels = (input.fetchedPost?.author.labels ?? []).map(\.val)
    let publicPostLabels = (input.fetchedPost?.labels ?? []).map(\.val)
    let allAuthorLabels = Set(input.sourceAuthorLabels + publicAuthorLabels)
    let moderationLabels = Set(
      (input.sourceAuthorLabels + publicAuthorLabels + input.sourcePostLabels + publicPostLabels)
        .filter { $0 != noUnauthenticatedLabelValue }
    ).sorted()

    let hasNoUnauth = allAuthorLabels.contains(noUnauthenticatedLabelValue)
    let hasHardHide = moderationLabels.contains { hardHideLabels.contains($0) }

    var explanations: [LoggedOutVisibilityExplanation] = []
    if hasNoUnauth {
      explanations.append(noUnauthenticatedExplanation(handle: input.authorHandle, isProfile: false))
    }
    if !moderationLabels.isEmpty {
      explanations.append(
        moderationLabelsExplanation(labels: moderationLabels, hasHardHide: hasHardHide, isProfile: false)
      )
    }
    if let summary = input.threadgateSummary, !summary.isEmpty {
      explanations.append(threadgateExplanation(summary: summary))
    }
    if input.fetchedPost == nil && !hasNoUnauth {
      explanations.append(unavailableExplanation(reason: input.unavailableReason, isProfile: false))
    }

    let isVisible = input.fetchedPost != nil && !hasNoUnauth && !hasHardHide
    return (isVisible, explanations)
  }

  static func classifyProfile(
    fetchedProfile: AppBskyActorDefs.ProfileViewDetailed?,
    unavailableReason: String?,
    sourceAccountLabels: [String],
    handle: String
  ) -> (isVisible: Bool, explanations: [LoggedOutVisibilityExplanation]) {
    let publicLabels = (fetchedProfile?.labels ?? []).map(\.val)
    let allLabels = Set(sourceAccountLabels + publicLabels)
    let hasNoUnauth = allLabels.contains(noUnauthenticatedLabelValue)
    let moderationLabels = allLabels.filter { $0 != noUnauthenticatedLabelValue }.sorted()
    let hasHardHide = moderationLabels.contains { hardHideLabels.contains($0) }

    var explanations: [LoggedOutVisibilityExplanation] = []
    if hasNoUnauth {
      explanations.append(noUnauthenticatedExplanation(handle: handle, isProfile: true))
    }
    if !moderationLabels.isEmpty {
      explanations.append(
        moderationLabelsExplanation(labels: moderationLabels, hasHardHide: hasHardHide, isProfile: true)
      )
    }
    if fetchedProfile == nil && !hasNoUnauth {
      explanations.append(unavailableExplanation(reason: unavailableReason, isProfile: true))
    }

    let isVisible = fetchedProfile != nil && !hasNoUnauth && !hasHardHide
    return (isVisible, explanations)
  }

  private static func noUnauthenticatedExplanation(
    handle: String,
    isProfile: Bool
  ) -> LoggedOutVisibilityExplanation {
    LoggedOutVisibilityExplanation(
      id: "no-unauthenticated",
      kind: .noUnauthenticatedOptOut,
      title: isProfile
        ? String(
          localized: "Profile hidden from logged-out visitors", comment: "Notice title for !no-unauthenticated profile")
        : String(localized: "Hidden from logged-out visitors", comment: "Notice title for !no-unauthenticated post"),
      detail: isProfile
        ? String(
          localized:
            "@\(handle) opted out of logged-out visibility (!no-unauthenticated). Compliant Bluesky clients hide this profile and its posts when signed out.",
          comment: "Notice detail for !no-unauthenticated profile"
        )
        : String(
          localized:
            "@\(handle) has enabled logged-out visibility opt-out (!no-unauthenticated). Bluesky apps hide this account’s posts when signed out.",
          comment: "Notice detail for !no-unauthenticated post"
        ),
      tone: .warning
    )
  }

  private static func moderationLabelsExplanation(
    labels: [String],
    hasHardHide: Bool,
    isProfile: Bool
  ) -> LoggedOutVisibilityExplanation {
    let labelList = labels.joined(separator: ", ")
    let title: String
    if isProfile {
      title =
        hasHardHide
        ? String(localized: "Account restricted by moderation labels", comment: "Notice title for restricted profile")
        : String(localized: "Account moderation labels", comment: "Notice title for labeled profile")
    } else {
      title =
        hasHardHide
        ? String(localized: "Hidden by moderation labels", comment: "Notice title for hidden post")
        : String(localized: "Moderation labels applied", comment: "Notice title for labeled post")
    }
    return LoggedOutVisibilityExplanation(
      id: "moderation-labels",
      kind: .moderationLabels(labels),
      title: title,
      detail: String(
        localized:
          "Active labels visible to public viewers: \(labelList). Logged-out visitors see default label hiding or warnings.",
        comment: "Notice detail listing moderation labels in logged-out preview"
      ),
      tone: hasHardHide ? .danger : .warning
    )
  }

  private static func threadgateExplanation(summary: String) -> LoggedOutVisibilityExplanation {
    LoggedOutVisibilityExplanation(
      id: "threadgate",
      kind: .threadgateRestricted(summary),
      title: String(
        localized: "Threadgate reply rules active", comment: "Notice title for threadgate in logged-out preview"),
      detail: String(
        localized: "\(summary) Logged-out visitors can read public posts only and cannot reply.",
        comment: "Notice detail for threadgate in logged-out preview"
      ),
      tone: .info
    )
  }

  private static func unavailableExplanation(
    reason: String?,
    isProfile: Bool
  ) -> LoggedOutVisibilityExplanation {
    LoggedOutVisibilityExplanation(
      id: "unavailable",
      kind: .notFoundOrUnavailable,
      title: isProfile
        ? String(localized: "Profile unavailable while logged out", comment: "Notice title when public profile missing")
        : String(localized: "Unavailable while logged out", comment: "Notice title when public post missing"),
      detail: reason
        ?? (isProfile
          ? String(
            localized: "This profile could not be loaded from the public AppView.",
            comment: "Default detail when public profile missing")
          : String(
            localized:
              "This post was not returned by the public AppView. It may be deleted, suspended, or hidden from unauthenticated requests.",
            comment: "Default detail when public post missing"
          )),
      tone: .danger
    )
  }
}
