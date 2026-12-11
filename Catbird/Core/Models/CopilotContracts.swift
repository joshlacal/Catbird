import Foundation

enum CopilotContextKind: String, Codable, Hashable, CaseIterable, Sendable {
    case general
    case post
    case thread
    case profile
    case feed
    case topic
    case search
    case list
    case starterPack
    case bookmarks
    case notifications
    case smartFilter
}

enum CopilotContext: Codable, Hashable, Sendable {
    case general
    case topic(name: String, description: String?, link: String)
    case post(uri: String, cid: String?, authorDID: String, text: String, evidence: CopilotPostEvidence? = nil)
    case thread(anchorURI: String, evidence: CopilotPostEvidence? = nil)
    case profile(did: String, handle: String, displayName: String?)
    case feed(uri: String?, name: String)
    case search(query: String)
    case smartFilter(id: UUID, name: String)
    case notifications(filter: String? = nil)
    case bookmarks
    case list(uri: String, name: String, description: String? = nil)
    case starterPack(uri: String, name: String, creatorHandle: String? = nil)

    var imageCandidates: [CopilotImageCandidate] {
        switch self {
        case .post(let uri, let cid, let authorDID, _, let evidence?):
            guard evidence.selectedPost.uri == uri,
                  evidence.selectedPost.cid == cid,
                  evidence.selectedPost.authorDID == authorDID,
                  evidence.selectedPost.contentStatus == .available else { return [] }
            return Self.imageCandidates(from: evidence)
        case .thread(let anchorURI, let evidence?):
            guard evidence.selectedPost.uri == anchorURI,
                  evidence.selectedPost.contentStatus == .available else { return [] }
            return Self.imageCandidates(from: evidence)
        default:
            return []
        }
    }

    static func imageCandidates(from evidence: CopilotPostEvidence, maxCount: Int = 4) -> [CopilotImageCandidate] {
        guard maxCount > 0, evidence.selectedPost.contentStatus == .available else { return [] }
        let selected = evidence.selectedPost
        var candidates: [CopilotImageCandidate] = []
        candidates.reserveCapacity(maxCount)

        for (index, media) in selected.media.enumerated() where media.kind == .image {
            guard candidates.count < maxCount else { break }
            candidates.append(
                CopilotImageCandidate(
                    id: "\(selected.uri)#\(selected.cid ?? "unknown"):image:\(index)",
                    label: "Image \(index + 1)",
                    thumbnailURL: media.thumbnailURL,
                    altText: media.altText,
                    sourceURL: media.imageURL,
                    postURI: selected.uri,
                    isQuoted: false
                )
            )
        }

        if candidates.count < maxCount {
            var quotedNumber = 0
            for quoted in evidence.quotedPosts where quoted.contentStatus == .available {
                for (index, media) in quoted.media.enumerated() where media.kind == .image {
                    guard candidates.count < maxCount else { break }
                    guard media.imageURL != nil || media.thumbnailURL != nil else { continue }
                    quotedNumber += 1
                    candidates.append(
                        CopilotImageCandidate(
                            id: "\(quoted.uri)#\(quoted.cid ?? "unknown"):quoted:\(index)",
                            label: "Quoted image \(quotedNumber)",
                            thumbnailURL: media.thumbnailURL,
                            altText: media.altText,
                            sourceURL: media.imageURL,
                            postURI: quoted.uri,
                            isQuoted: true
                        )
                    )
                }
                if candidates.count >= maxCount { break }
            }
        }

        return candidates
    }

    var promptDescription: String {
        switch self {
        case .general:
            return "General Bluesky conversation (no specific post or profile attached)."
        case .topic(let name, let description, let link):
            return "Trending topic: \(name)\nService description: \(description ?? "Unavailable")\nLink: \(link)"
        case .post(let uri, let cid, let authorDID, let text, let evidence):
            if let evidence { return evidence.promptDescription }
            return "Post: \(uri)\nCID: \(cid ?? "Unavailable")\nAuthor DID: \(authorDID)\nAuthored text: \(text)"
        case .thread(let anchorURI, let evidence):
            if let evidence {
                return "Thread anchor: \(anchorURI)\nAnchor post evidence:\n\(evidence.promptDescription)"
            }
            return "Thread anchor: \(anchorURI)"
        case .profile(let did, let handle, let displayName):
            return "Profile: @\(handle) (\(displayName ?? handle))\nDID: \(did)"
        case .feed(let uri, let name):
            return "Feed: \(name)\nURI: \(uri ?? "Home")"
        case .search(let query):
            return "Search query: \(query)"
        case .smartFilter(let id, let name):
            return "Smart filter: \(name)\nFilter ID: \(id.uuidString)"
        case .notifications(let filter):
            return "Account notifications (filter: \(filter ?? "all"))"
        case .bookmarks:
            return "Account bookmarks (saved posts)"
        case .list(let uri, let name, let description):
            var lines = ["Curated list: \(name)", "URI: \(uri)"]
            if let description, !description.isEmpty { lines.append("Description: \(description)") }
            return lines.joined(separator: "\n")
        case .starterPack(let uri, let name, let creatorHandle):
            var lines = ["Starter pack: \(name)", "URI: \(uri)"]
            if let creatorHandle, !creatorHandle.isEmpty { lines.append("Creator: @\(creatorHandle)") }
            return lines.joined(separator: "\n")
        }
    }

    func matchesHistoryContext(_ other: CopilotContext) -> Bool {
        switch (self, other) {
        case (.post(let uri1, let cid1, let authorDID1, _, _), .post(let uri2, let cid2, let authorDID2, _, _)):
            guard uri1 == uri2, authorDID1 == authorDID2 else { return false }
            if let cid1, let cid2 {
                return cid1 == cid2
            }
            return true
        case (.thread(let uri1, _), .thread(let uri2, _)):
            return uri1 == uri2
        case (.list(let uri1, _, _), .list(let uri2, _, _)):
            return uri1 == uri2
        case (.starterPack(let uri1, _, _), .starterPack(let uri2, _, _)):
            return uri1 == uri2
        default:
            return self == other
        }
    }

    var kind: CopilotContextKind {
        switch self {
        case .general: .general
        case .topic: .topic
        case .post: .post
        case .thread: .thread
        case .profile: .profile
        case .feed: .feed
        case .search: .search
        case .smartFilter: .smartFilter
        case .notifications: .notifications
        case .bookmarks: .bookmarks
        case .list: .list
        case .starterPack: .starterPack
        }
    }

    /// Stable identity key used to index conversations by context. Legacy `.post(cid: nil)`
    /// and live `.post(cid: ...)` intentionally share the same key so `matchesHistoryContext`
    /// can reconcile them cleanly.
    var contextKey: String {
        switch self {
        case .general:
            return "general"
        case .topic(let name, _, let link):
            return "topic:\(link)|\(name)"
        case .post(let uri, _, let authorDID, _, _):
            return "post:\(uri)|\(authorDID)"
        case .thread(let anchorURI, _):
            return "thread:\(anchorURI)"
        case .profile(let did, _, _):
            return "profile:\(did)"
        case .feed(let uri, let name):
            return "feed:\(uri ?? "home:\(name)")"
        case .search(let query):
            return "search:\(query)"
        case .smartFilter(let id, _):
            return "smartFilter:\(id.uuidString)"
        case .notifications(let filter):
            return "notifications:\(filter ?? "all")"
        case .bookmarks:
            return "bookmarks"
        case .list(let uri, _, _):
            return "list:\(uri)"
        case .starterPack(let uri, _, _):
            return "starterPack:\(uri)"
        }
    }

    var contextTitle: String {
        switch self {
        case .general:
            return "General"
        case .topic(let name, _, _):
            return name
        case .post(_, _, _, let text, let evidence):
            if let handle = evidence?.selectedPost.authorHandle, !handle.isEmpty {
                return "Post by @\(handle)"
            }
            let cleaned = text
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty { return "Post" }
            return cleaned.count <= 48 ? cleaned : String(cleaned.prefix(48)) + "…"
        case .thread:
            return "Thread"
        case .profile(_, let handle, let displayName):
            if let displayName, !displayName.isEmpty {
                return "\(displayName) (@\(handle))"
            }
            return "@\(handle)"
        case .feed(_, let name):
            return name
        case .search(let query):
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Search" : "Search: \(trimmed)"
        case .smartFilter(_, let name):
            return name
        case .notifications(let filter):
            return filter == "mentions" ? "Mentions" : "Notifications"
        case .bookmarks:
            return "Bookmarks"
        case .list(_, let name, _):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "List" : trimmed
        case .starterPack(_, let name, _):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Starter Pack" : trimmed
        }
    }
}

struct CopilotConversationSummary: Identifiable, Hashable, Sendable {
    let id: UUID
    let accountDID: String
    let contextKind: CopilotContextKind
    let contextTitle: String
    let title: String
    let snippet: String
    let turnCount: Int
    let lastRoute: CopilotModelRoute?
    let updatedAt: Date
}

enum CopilotHistoryFilter: Equatable, Sendable {
    case all
    case matchingContext(CopilotContext)
    case kind(CopilotContextKind)
    case search(query: String, kind: CopilotContextKind?)
}

struct CopilotImageCandidate: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let label: String
    let thumbnailURL: URL?
    let altText: String?
    let sourceURL: URL?
    let postURI: String?
    let isQuoted: Bool

    init(
        id: String,
        label: String,
        thumbnailURL: URL?,
        altText: String?,
        sourceURL: URL? = nil,
        postURI: String? = nil,
        isQuoted: Bool = false
    ) {
        self.id = id
        self.label = label
        self.thumbnailURL = thumbnailURL
        self.altText = altText
        self.sourceURL = sourceURL
        self.postURI = postURI
        self.isQuoted = isQuoted
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, thumbnailURL, altText, sourceURL, postURI, isQuoted
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        thumbnailURL = try container.decodeIfPresent(URL.self, forKey: .thumbnailURL)
        altText = try container.decodeIfPresent(String.self, forKey: .altText)
        sourceURL = try container.decodeIfPresent(URL.self, forKey: .sourceURL)
        postURI = try container.decodeIfPresent(String.self, forKey: .postURI)
        isQuoted = try container.decodeIfPresent(Bool.self, forKey: .isQuoted) ?? false
    }
}

enum CopilotModelRoute: String, Codable, Sendable {
    case onDevice
    case privateCloudCompute
}

/// Records why a turn ran on a fallback route for this turn only (never mutating user preference).
enum CopilotRouteFallbackReason: String, Codable, Hashable, Sendable {
    case pccSafetyFilter
}

enum CopilotProposalDisposition: String, Codable, Hashable, Sendable {
    case inlineConfirmation
    case dedicatedFlow
}

enum CopilotProposal: Codable, Hashable, Identifiable, Sendable {
    case followActor(actorDID: String)
    case unfollowActor(actorDID: String)
    /// `expiresAt` is set when the person asked for a mute of a stated length.
    case muteActor(actorDID: String, expiresAt: Date? = nil)
    case unmuteActor(actorDID: String)
    case blockActor(actorDID: String)
    case unblockActor(actorDID: String)
    case reportActor(actorDID: String)
    case addActorToList(actorDID: String)
    case likePost(uri: String, cid: String)
    case unlikePost(uri: String, cid: String)
    case repostPost(uri: String, cid: String)
    case unrepostPost(uri: String, cid: String)
    case bookmarkPost(uri: String, cid: String)
    case unbookmarkPost(uri: String, cid: String)
    case hidePost(uri: String, cid: String)
    case unhidePost(uri: String, cid: String)
    case prepareReply(uri: String, cid: String, text: String)
    case prepareQuote(uri: String, cid: String, text: String)
    case reportPost(uri: String, cid: String)
    case deletePost(uri: String, cid: String)
    /// `expiresAt` is set when the person asked for a mute of a stated length.
    case muteThread(uri: String, expiresAt: Date? = nil)
    case unmuteThread(uri: String)
    case saveFeed(uri: String)
    case unsaveFeed(uri: String)
    case pinFeed(uri: String)
    case unpinFeed(uri: String)
    case createSmartFilter(FeedFilterRule)
    case setSmartFilterEnabled(id: UUID, enabled: Bool)
    case preparePostDraft(text: String)
    case addMutedWord(value: String, targets: [String], actorTarget: String?, expiresAt: Date?)
    case addActorToSpecificList(actorDID: String, listURI: String)

    var disposition: CopilotProposalDisposition {
        switch self {
        case .followActor,
             .unfollowActor,
             .muteActor,
             .unmuteActor,
             .addActorToSpecificList,
             .addMutedWord,
             .likePost, .unlikePost,
             .repostPost, .unrepostPost,
             .bookmarkPost, .unbookmarkPost,
             .hidePost, .unhidePost,
             .muteThread, .unmuteThread,
             .saveFeed, .unsaveFeed,
             .pinFeed, .unpinFeed,
             .createSmartFilter,
             .setSmartFilterEnabled:
            return .inlineConfirmation
        case .blockActor, .unblockActor,
             .reportActor, .addActorToList,
             .prepareReply, .prepareQuote,
             .reportPost, .deletePost,
             .preparePostDraft:
            return .dedicatedFlow
        }
    }

    var id: String {
        switch self {
        case .followActor(let value): "follow:\(value)"
        case .unfollowActor(let value): "unfollow:\(value)"
        case .muteActor(let value, _): "mute:\(value)"
        case .unmuteActor(let value): "unmute:\(value)"
        case .blockActor(let value): "block:\(value)"
        case .unblockActor(let value): "unblock:\(value)"
        case .reportActor(let value): "report-actor:\(value)"
        case .addActorToList(let value): "add-to-list:\(value)"
        case .likePost(let uri, let cid): "like:\(uri):\(cid)"
        case .unlikePost(let uri, let cid): "unlike:\(uri):\(cid)"
        case .repostPost(let uri, let cid): "repost:\(uri):\(cid)"
        case .unrepostPost(let uri, let cid): "unrepost:\(uri):\(cid)"
        case .bookmarkPost(let uri, let cid): "bookmark:\(uri):\(cid)"
        case .unbookmarkPost(let uri, let cid): "unbookmark:\(uri):\(cid)"
        case .hidePost(let uri, let cid): "hide:\(uri):\(cid)"
        case .unhidePost(let uri, let cid): "unhide:\(uri):\(cid)"
        case .prepareReply(let uri, let cid, let text): "reply:\(uri):\(cid):\(text)"
        case .prepareQuote(let uri, let cid, let text): "quote:\(uri):\(cid):\(text)"
        case .reportPost(let uri, let cid): "report-post:\(uri):\(cid)"
        case .deletePost(let uri, let cid): "delete-post:\(uri):\(cid)"
        case .muteThread(let value, _): "mute-thread:\(value)"
        case .unmuteThread(let value): "unmute-thread:\(value)"
        case .saveFeed(let value): "save-feed:\(value)"
        case .unsaveFeed(let value): "unsave-feed:\(value)"
        case .pinFeed(let value): "pin-feed:\(value)"
        case .unpinFeed(let value): "unpin-feed:\(value)"
        case .createSmartFilter(let rule): "smart-filter:\(rule.id)"
        case .setSmartFilterEnabled(let id, let enabled): "filter:\(id):\(enabled)"
        case .preparePostDraft(let text): "draft:\(text)"
        case .addMutedWord(let value, let targets, let actorTarget, _):
            "add-muted-word:\(value):\(targets.joined(separator: ",")):\(actorTarget ?? "all")"
        case .addActorToSpecificList(let actorDID, let listURI):
            "add-to-specific-list:\(actorDID):\(listURI)"
        }
    }

    /// When a mute or muted word proposal ends on its own, the time it ends.
    var muteExpiry: Date? {
        switch self {
        case .muteActor(_, let expiresAt), .muteThread(_, let expiresAt):
            expiresAt
        case .addMutedWord(_, _, _, let expiresAt):
            expiresAt
        default:
            nil
        }
    }

    /// Returns the same proposal ending at `expiresAt`. Proposals that cannot
    /// end on their own are returned unchanged.
    func withMuteExpiry(_ expiresAt: Date?) -> CopilotProposal {
        switch self {
        case .muteActor(let actorDID, _):
            .muteActor(actorDID: actorDID, expiresAt: expiresAt)
        case .muteThread(let uri, _):
            .muteThread(uri: uri, expiresAt: expiresAt)
        case .addMutedWord(let value, let targets, let actorTarget, _):
            .addMutedWord(value: value, targets: targets, actorTarget: actorTarget, expiresAt: expiresAt)
        default:
            self
        }
    }
}

/// Engine-owned provenance & presentation metadata for a proposed action,
/// decoupled from the 3-card inline entity display cap.
struct CopilotProposalTargetInfo: Codable, Hashable, Sendable {
    enum Origin: String, Codable, Hashable, Sendable {
        case attachedContext
        case discoveredInTurn
    }

    let targetID: String
    let secondaryTargetID: String?
    let displayName: String
    let subtitle: String?
    let avatarURL: URL?
    let authorDID: String?
    let moderationLabels: [CopilotModerationLabel]?
    let origin: Origin

    var provenanceIDs: [String] {
        [targetID] + (secondaryTargetID.map { [$0] } ?? [])
    }

    init(
        targetID: String,
        secondaryTargetID: String? = nil,
        displayName: String,
        subtitle: String? = nil,
        avatarURL: URL? = nil,
        authorDID: String? = nil,
        moderationLabels: [CopilotModerationLabel]? = nil,
        origin: Origin
    ) {
        self.targetID = targetID
        self.secondaryTargetID = secondaryTargetID
        self.displayName = displayName
        self.subtitle = subtitle
        self.avatarURL = avatarURL
        self.authorDID = authorDID
        self.moderationLabels = moderationLabels
        self.origin = origin
    }
}

struct CopilotConversation: Codable, Identifiable, Sendable {
    let id: UUID
    let accountDID: String
    let context: CopilotContext
    var turns: [CopilotStoredTurn]
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        accountDID: String,
        context: CopilotContext,
        turns: [CopilotStoredTurn] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.accountDID = accountDID
        self.context = context
        self.turns = turns
        self.updatedAt = updatedAt
    }
}

struct CopilotSource: Codable, Hashable, Sendable {
    let label: String
    let uri: String?

    init(label: String, uri: String? = nil) {
        self.label = label
        self.uri = uri
    }
}

struct CopilotToolActivity: Identifiable, Codable, Hashable, Sendable {
    enum Phase: String, Codable, Hashable, Sendable {
        case started
        case completed
        case unavailable
    }

    let id: UUID
    let toolName: String
    let phase: Phase
    /// Sanitized human-readable label (never raw AT URIs, DIDs, CIDs, URL queries, or untrusted text).
    let label: String
    let itemCount: Int?

    init(
        id: UUID = UUID(),
        toolName: String,
        phase: Phase,
        label: String,
        itemCount: Int? = nil
    ) {
        self.id = id
        self.toolName = toolName
        self.phase = phase
        self.label = label
        self.itemCount = itemCount
    }

    /// Extracts only the normalized host from a URL string (never path, query, fragment, or credentials).
    static func sanitizedHost(for rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty else {
            return nil
        }
        let cleaned = rawHost
            .lowercased(with: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
        guard !cleaned.isEmpty, cleaned.count <= 48, cleaned.contains(".") else { return nil }
        return cleaned
    }

    static func webPageStartLabel(for rawURL: String) -> String {
        if let host = sanitizedHost(for: rawURL) {
            return "Reading \(host)…"
        }
        return "Reading web page…"
    }

    static func webPageCompletedLabel(for rawURL: String) -> String {
        if let host = sanitizedHost(for: rawURL) {
            return "Read \(host)"
        }
        return "Read web page"
    }

    static func webPageUnavailableLabel(for rawURL: String) -> String {
        if let host = sanitizedHost(for: rawURL) {
            return "Couldn't read \(host)"
        }
        return "Couldn't read web page"
    }

    /// Returns a sanitized `@handle` (<= 32 chars excluding `@`), or nil for DIDs, invalid, or overly long actors.
    static func sanitizedHandle(_ rawActor: String) -> String? {
        var value = rawActor.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: value),
           components.scheme?.lowercased() == "https",
           components.host?.lowercased() == "bsky.app" {
            let parts = components.path.split(separator: "/")
            guard parts.count >= 2, parts[0] == "profile" else { return nil }
            value = String(parts[1])
        }
        if value.hasPrefix("@") { value.removeFirst() }
        let lowered = value.lowercased(with: Locale(identifier: "en_US_POSIX"))
        guard !lowered.isEmpty,
              !lowered.hasPrefix("did:"),
              !lowered.hasPrefix("at://"),
              lowered.contains("."),
              lowered.count <= 32,
              lowered.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else {
            return nil
        }
        return "@\(lowered)"
    }

    static func profileStartLabel(for rawActor: String) -> String {
        if let handle = sanitizedHandle(rawActor) {
            return "Loading \(handle)…"
        }
        return "Loading profile…"
    }

    static func profileCompletedLabel(for rawActor: String) -> String {
        if let handle = sanitizedHandle(rawActor) {
            return "Loaded \(handle)"
        }
        return "Loaded profile"
    }

    static let pccSafetyFallbackToolName = "pcc_guardrail_fallback"

    static func pccSafetyFallbackStarted(id: UUID = UUID()) -> CopilotToolActivity {
        CopilotToolActivity(
            id: id,
            toolName: pccSafetyFallbackToolName,
            phase: .started,
            label: String(
                localized: "PCC safety filter triggered — retrying on device…",
                comment: "Ask Catbird live status when Private Cloud Compute safety filter triggers a single automatic retry on device."
            )
        )
    }

    static func pccSafetyFallbackCompleted(id: UUID) -> CopilotToolActivity {
        CopilotToolActivity(
            id: id,
            toolName: pccSafetyFallbackToolName,
            phase: .completed,
            label: String(
                localized: "Retried on device after PCC safety filter",
                comment: "Ask Catbird completed step label when a turn automatically retried on device after a Private Cloud Compute safety filter block."
            )
        )
    }

    static let pccNarrowedRetryToolName = "pcc_narrowed_retry"

    static func pccNarrowedRetryStarted(id: UUID = UUID()) -> CopilotToolActivity {
        CopilotToolActivity(
            id: id,
            toolName: pccNarrowedRetryToolName,
            phase: .started,
            label: String(
                localized: "Safety filter triggered — retrying with widely shared posts and links only…",
                comment: "Ask Catbird live status when the Private Cloud Compute safety filter triggers one retry with narrowed evidence."
            )
        )
    }

    static func pccNarrowedRetryCompleted(id: UUID) -> CopilotToolActivity {
        CopilotToolActivity(
            id: id,
            toolName: pccNarrowedRetryToolName,
            phase: .completed,
            label: String(
                localized: "Answered from widely shared posts and links; other replies were left out",
                comment: "Ask Catbird completed step label after a safety-filter retry that used only widely shared posts and links."
            )
        )
    }
}

/// Lightweight transient display metadata for rich context cards, kept outside
/// `CopilotContext`'s identity fields so v1 Codable decoding and equality remain stable.
struct AskCatbirdContextPreview: Equatable, Sendable {
    var avatarURL: URL?
    var subtitle: String?
    var excerpt: String?
    var badgeText: String?
    var countLabel: String?

    init(
        avatarURL: URL? = nil,
        subtitle: String? = nil,
        excerpt: String? = nil,
        badgeText: String? = nil,
        countLabel: String? = nil
    ) {
        self.avatarURL = avatarURL
        self.subtitle = subtitle
        self.excerpt = excerpt
        self.badgeText = badgeText
        self.countLabel = countLabel
    }
}

/// Preserved non-negated `(src, val)` moderation label tuple used to conceal
/// avatars pre-fetch (`CatbirdAvatar(..., labels:)`) and re-evaluate thumbnails.
struct CopilotModerationLabel: Codable, Hashable, Sendable {
    let src: String
    let val: String
}

/// Verified Bluesky entity snapshot populated strictly from Petrel read-tool outputs
/// or attached `CopilotContext` — never from model prose or `WebPageFetchTool`.
struct CopilotEntity: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case post
        case profile
        case feed
        case list
        case starterPack
    }

    struct Metrics: Codable, Hashable, Sendable {
        var followersCount: Int?
        var likeCount: Int?
        var replyCount: Int?
        var repostCount: Int?
        var memberCount: Int?

        init(
            followersCount: Int? = nil,
            likeCount: Int? = nil,
            replyCount: Int? = nil,
            repostCount: Int? = nil,
            memberCount: Int? = nil
        ) {
            self.followersCount = followersCount
            self.likeCount = likeCount
            self.replyCount = replyCount
            self.repostCount = repostCount
            self.memberCount = memberCount
        }
    }

    struct ViewerState: Codable, Hashable, Sendable {
        var following: Bool?
        var bookmarked: Bool?
        var liked: Bool?
        var isCuratedList: Bool?

        init(
            following: Bool? = nil,
            bookmarked: Bool? = nil,
            liked: Bool? = nil,
            isCuratedList: Bool? = nil
        ) {
            self.following = following
            self.bookmarked = bookmarked
            self.liked = liked
            self.isCuratedList = isCuratedList
        }
    }

    let id: String
    let kind: Kind
    var ref: String?
    var cid: String?
    var title: String
    var subtitle: String?
    var summary: String?
    var avatarURL: URL?
    var thumbnailURL: URL?
    var authorDID: String?
    var authorHandle: String?
    var createdAt: Date?
    var metrics: Metrics?
    var viewerState: ViewerState?
    var moderationLabels: [CopilotModerationLabel]?

    init(
        id: String,
        kind: Kind,
        ref: String? = nil,
        cid: String? = nil,
        title: String,
        subtitle: String? = nil,
        summary: String? = nil,
        avatarURL: URL? = nil,
        thumbnailURL: URL? = nil,
        authorDID: String? = nil,
        authorHandle: String? = nil,
        createdAt: Date? = nil,
        metrics: Metrics? = nil,
        viewerState: ViewerState? = nil,
        moderationLabels: [CopilotModerationLabel]? = nil
    ) {
        self.id = id
        self.kind = kind
        self.ref = ref
        self.cid = cid
        self.title = title
        self.subtitle = subtitle
        self.summary = summary
        self.avatarURL = avatarURL
        self.thumbnailURL = thumbnailURL
        self.authorDID = authorDID
        self.authorHandle = authorHandle
        self.createdAt = createdAt
        self.metrics = metrics
        self.viewerState = viewerState
        self.moderationLabels = moderationLabels
    }
}

struct CopilotStoredTurn: Codable, Identifiable, Sendable {
    enum Role: String, Codable, Sendable { case user, assistant }
    let id: UUID
    let role: Role
    var text: String
    let createdAt: Date
    var tokenCount: Int?
    var route: CopilotModelRoute?
    var routeFallbackReason: CopilotRouteFallbackReason?
    var proposal: CopilotProposal?
    var sources: [CopilotSource]?
    var evidence: [CopilotEvidence]?
    var proposalOutcome: String?
    var selectedImageID: String?
    var selectedImageIDs: [String]?
    var localImageCount: Int?
    var researchSteps: [CopilotToolActivity]?
    var entities: [CopilotEntity]?
    var proposalTargetInfo: CopilotProposalTargetInfo?
    var allowedLinkKeys: [String]?

    /// Normalized external link keys permitted for rendering and tapping in this turn.
    /// Legacy persisted turns without `allowedLinkKeys` default to verified `sources` URLs.
    var effectiveAllowedLinkKeys: Set<String> {
        AskCatbirdLinkRegistry.effectiveAllowedKeys(
            explicitKeys: allowedLinkKeys.map(Set.init),
            sources: sources ?? []
        )
    }

    var effectiveRouteFallbackReason: CopilotRouteFallbackReason? {
        if let routeFallbackReason { return routeFallbackReason }
        if researchSteps?.contains(where: { $0.toolName == CopilotToolActivity.pccSafetyFallbackToolName }) == true {
            return .pccSafetyFilter
        }
        return nil
    }

    var attachedImageIDs: [String] {
        if let selectedImageIDs, !selectedImageIDs.isEmpty {
            return selectedImageIDs
        }
        if let selectedImageID, !selectedImageID.isEmpty {
            return [selectedImageID]
        }
        return []
    }

    var totalAttachedImageCount: Int {
        attachedImageIDs.count + max(0, localImageCount ?? 0)
    }

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        createdAt: Date = Date(),
        tokenCount: Int? = nil,
        route: CopilotModelRoute? = nil,
        routeFallbackReason: CopilotRouteFallbackReason? = nil,
        proposal: CopilotProposal? = nil,
        sources: [CopilotSource]? = nil,
        evidence: [CopilotEvidence]? = nil,
        proposalOutcome: String? = nil,
        selectedImageID: String? = nil,
        selectedImageIDs: [String]? = nil,
        localImageCount: Int? = nil,
        researchSteps: [CopilotToolActivity]? = nil,
        entities: [CopilotEntity]? = nil,
        proposalTargetInfo: CopilotProposalTargetInfo? = nil,
        allowedLinkKeys: [String]? = nil
    ) {
        let normalizedIDs = selectedImageIDs.flatMap { ids in
            let cleaned = ids.filter { !$0.isEmpty }
            return cleaned.isEmpty ? nil : cleaned
        }
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.tokenCount = tokenCount
        self.route = route
        self.routeFallbackReason = routeFallbackReason
        self.proposal = proposal
        self.sources = sources
        self.evidence = evidence
        self.proposalOutcome = proposalOutcome
        self.selectedImageID = selectedImageID ?? normalizedIDs?.first
        self.selectedImageIDs = normalizedIDs
        self.localImageCount = localImageCount.flatMap { $0 > 0 ? $0 : nil }
        self.researchSteps = researchSteps
        self.entities = entities
        self.proposalTargetInfo = proposalTargetInfo
        self.allowedLinkKeys = allowedLinkKeys
    }
}

enum CopilotTurnEvent: Sendable {
    case textDelta(String)
    case responseReset
    case source(CopilotSource)
    case evidence(CopilotEvidence)
    case proposalTargetInfo(CopilotProposalTargetInfo)
    case proposal(CopilotProposal)
    case route(CopilotModelRoute)
    case contextTrimmed(CopilotContextTrim)
    case toolActivity(CopilotToolActivity)
    case entity(CopilotEntity)
    case allowedLinks(Set<String>)
    case completed
    case failed(String)
}

/// Retrieved material retained with a completed answer, never assistant-authored facts.
struct CopilotEvidence: Codable, Hashable, Sendable {
  let origin: String
  let text: String
  let sources: [CopilotSource]
  let wasTruncated: Bool
}
