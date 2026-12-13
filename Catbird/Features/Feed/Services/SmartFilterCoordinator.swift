import Foundation
import Petrel

enum SmartFilterNotificationKey {
    static let completedCIDs = "completedCIDs"
}

actor SmartFilterCoordinator {
    static let shared = SmartFilterCoordinator()

    private let ruleStore: SmartFilterRuleStore
    private let cache: PostSemanticFeatureCache
    private let notificationCenter: NotificationCenter
    private let batchWindow: Duration
    private let classifierFactory: (@Sendable () -> (any PostSemanticClassifying)?)?
    private var classifier: (any PostSemanticClassifying)?
    private var inFlightCIDs: Set<String> = []
    private var queuedCIDs: Set<String> = []
    private var queuedJobs: [(FeedFilterCandidate, PostSemanticFeatureCache.Key)] = []
    private var queuedHeadIndex: Int = 0
    private var pendingCompletedCIDs: Set<String> = []
    private var batchFlushTask: Task<Void, Never>?
    private let modelGeneration = ProcessInfo.processInfo.operatingSystemVersionString

    init(
        ruleStore: SmartFilterRuleStore = .shared,
        cache: PostSemanticFeatureCache = .shared,
        notificationCenter: NotificationCenter = .default,
        batchWindow: Duration = .milliseconds(150),
        classifierFactory: (@Sendable () -> (any PostSemanticClassifying)?)? = nil
    ) {
        self.ruleStore = ruleStore
        self.cache = cache
        self.notificationCenter = notificationCenter
        self.batchWindow = batchWindow
        self.classifierFactory = classifierFactory
    }

    deinit {
        batchFlushTask?.cancel()
    }

    func decisions(
        for slices: [FeedSlice],
        accountDID: String
    ) async -> [String: FeedFilterDecision] {
        guard IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled else { return [:] }
        return evaluateDecisions(
            for: slices,
            accountDID: accountDID,
            ruleStore: ruleStore,
            featureCache: cache,
            scheduleSemanticWork: IntelligenceFeatureFlags.smartFilterSemanticRulesEnabled
        )
    }

    /// Evaluates Smart Filter rules for already-loaded posts whose semantic classifications
    /// completed, without scheduling new semantic work. Fails open (`.unaffected`) when a
    /// completed CID has no cached features (e.g. timeout, error, or unavailable model).
    func incrementalDecisions(
        for candidates: [(id: String, candidate: FeedFilterCandidate)],
        accountDID: String
    ) -> [String: FeedFilterDecision] {
        guard !candidates.isEmpty else { return [:] }
        guard IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled else {
            return Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, .unaffected) })
        }
        return evaluateIncrementalDecisions(
            for: candidates,
            accountDID: accountDID,
            ruleStore: ruleStore,
            featureCache: cache
        )
    }

    func evaluateIncrementalDecisions(
        for candidates: [(id: String, candidate: FeedFilterCandidate)],
        accountDID: String,
        ruleStore: SmartFilterRuleStore,
        featureCache: PostSemanticFeatureCache
    ) -> [String: FeedFilterDecision] {
        guard !candidates.isEmpty else { return [:] }
        let compiled = ruleStore.compiledRules(for: accountDID)
        guard compiled.hasActiveRules else {
            return Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, .unaffected) })
        }

        let rulesByActor = compiled.rulesByActor
        let homeWideRules = compiled.homeWideRules
        var decisions: [String: FeedFilterDecision] = [:]
        decisions.reserveCapacity(candidates.count)

        for (id, candidate) in candidates {
            let authorRules = rulesByActor[candidate.authorDID]
            let repostRules = candidate.repostActorDID.flatMap { rulesByActor[$0] }
            let hasHomeWide = !homeWideRules.isEmpty && candidate.authorDID != accountDID
            guard authorRules != nil || repostRules != nil || hasHomeWide else {
                decisions[id] = .unaffected
                continue
            }

            var relevantRules: [FeedFilterRule] = []
            if let aRules = authorRules { relevantRules.append(contentsOf: aRules) }
            if let rRules = repostRules { relevantRules.append(contentsOf: rRules) }
            if hasHomeWide { relevantRules.append(contentsOf: homeWideRules) }
            guard !relevantRules.isEmpty else {
                decisions[id] = .unaffected
                continue
            }

            var needsSemantic = false
            var maxClassifierVersion = 1
            for rule in relevantRules {
                if rule.classifierVersion > maxClassifierVersion {
                    maxClassifierVersion = rule.classifierVersion
                }
                if rule.requiresSemanticClassification {
                    needsSemantic = true
                }
            }

            let key = PostSemanticFeatureCache.Key(
                accountDID: accountDID,
                cid: candidate.cid,
                classifierVersion: maxClassifierVersion,
                modelGeneration: modelGeneration
            )
            let cachedFeatures = needsSemantic ? featureCache.cachedFeatures(for: key) : nil
            let evaluated = FeedRuleEngine.evaluate(
                candidate,
                rules: relevantRules,
                semanticFeatures: cachedFeatures
            )
            // Fail open: a completed CID with missing features (timeout/error) never stays pending or hides content.
            if case .pending = evaluated {
                decisions[id] = .unaffected
            } else {
                decisions[id] = evaluated
            }
        }
        return decisions
    }

    func evaluateDecisions(
        for slices: [FeedSlice],
        accountDID: String,
        ruleStore: SmartFilterRuleStore,
        featureCache: PostSemanticFeatureCache,
        scheduleSemanticWork: Bool = false
    ) -> [String: FeedFilterDecision] {
        let compiled = ruleStore.compiledRules(for: accountDID)
        guard compiled.hasActiveRules else { return [:] }

        let rulesByActor = compiled.rulesByActor
        let homeWideRules = compiled.homeWideRules
        var decisions: [String: FeedFilterDecision] = [:]
        decisions.reserveCapacity(min(slices.count, 32))

        for slice in slices {
            guard let item = slice.items.last else { continue }
            let authorDID = item.post.author.did.didString()
            var repostActorDID: String?
            if case .appBskyFeedDefsReasonRepost(let reason) = slice.reason {
                repostActorDID = reason.by.did.didString()
            }

            // Fast skip before constructing FeedFilterCandidate or extracting alt text
            let authorRules = rulesByActor[authorDID]
            let repostRules = repostActorDID.flatMap { rulesByActor[$0] }
            let hasHomeWide = !homeWideRules.isEmpty && authorDID != accountDID
            guard authorRules != nil || repostRules != nil || hasHomeWide else { continue }

            var relevantRules: [FeedFilterRule] = []
            if let aRules = authorRules { relevantRules.append(contentsOf: aRules) }
            if let rRules = repostRules { relevantRules.append(contentsOf: rRules) }
            if hasHomeWide { relevantRules.append(contentsOf: homeWideRules) }
            guard !relevantRules.isEmpty else { continue }

            guard let candidate = Self.candidate(from: slice, authorDID: authorDID, repostActorDID: repostActorDID) else {
                continue
            }

            var needsSemantic = false
            var maxClassifierVersion = 1
            for rule in relevantRules {
                if rule.classifierVersion > maxClassifierVersion {
                    maxClassifierVersion = rule.classifierVersion
                }
                if rule.requiresSemanticClassification {
                    needsSemantic = true
                }
            }

            let key = PostSemanticFeatureCache.Key(
                accountDID: accountDID,
                cid: candidate.cid,
                classifierVersion: maxClassifierVersion,
                modelGeneration: modelGeneration
            )
            let cachedFeatures = needsSemantic ? featureCache.cachedFeatures(for: key) : nil
            let decision = FeedRuleEngine.evaluate(
                candidate,
                rules: relevantRules,
                semanticFeatures: cachedFeatures
            )
            decisions[slice.id] = decision

            if case .pending = decision, scheduleSemanticWork {
                scheduleClassification(candidate, key: key)
            }
        }
        return decisions
    }

    private func resolvedClassifier() -> (any PostSemanticClassifying)? {
        if let classifier {
            return classifier
        }
        if let classifierFactory {
            let created = classifierFactory()
            classifier = created
            return created
        }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let created = SystemPostSemanticClassifier()
            classifier = created
            return created
        }
        #endif
        return nil
    }

    private func scheduleClassification(
        _ candidate: FeedFilterCandidate,
        key: PostSemanticFeatureCache.Key
    ) {
        guard !inFlightCIDs.contains(candidate.cid),
              queuedCIDs.insert(candidate.cid).inserted else { return }
        guard inFlightCIDs.count < 2 else {
            queuedJobs.append((candidate, key))
            return
        }
        queuedCIDs.remove(candidate.cid)
        startClassification(candidate, key: key)
    }

    private func startClassification(
        _ candidate: FeedFilterCandidate,
        key: PostSemanticFeatureCache.Key
    ) {
        inFlightCIDs.insert(candidate.cid)
        let activeClassifier = resolvedClassifier()

        Task { [weak self] in
            if let activeClassifier {
                do {
                    let features = try await activeClassifier.features(for: candidate)
                    await self?.cache.insert(features, for: key)
                } catch {
                    // Fail open. A missing or rejected classification never hides content.
                }
            }
            await self?.finished(candidate.cid)
        }
    }

    private func finished(_ cid: String) {
        inFlightCIDs.remove(cid)
        recordCompletedCID(cid)
        guard queuedHeadIndex < queuedJobs.count else {
            queuedJobs.removeAll(keepingCapacity: true)
            queuedHeadIndex = 0
            return
        }
        let next = queuedJobs[queuedHeadIndex]
        queuedHeadIndex += 1
        queuedCIDs.remove(next.0.cid)
        if queuedHeadIndex > 64 && queuedHeadIndex * 2 >= queuedJobs.count {
            queuedJobs.removeFirst(queuedHeadIndex)
            queuedHeadIndex = 0
        }
        startClassification(next.0, key: next.1)
    }

    private func recordCompletedCID(_ cid: String) {
        pendingCompletedCIDs.insert(cid)
        guard batchFlushTask == nil else { return }
        let window = batchWindow
        batchFlushTask = Task { [weak self] in
            try? await Task.sleep(for: window)
            await self?.flushCompletedCIDs()
        }
    }

    private func flushCompletedCIDs() {
        batchFlushTask = nil
        guard !pendingCompletedCIDs.isEmpty else { return }
        let batch = pendingCompletedCIDs
        pendingCompletedCIDs.removeAll(keepingCapacity: true)
        notificationCenter.post(
            name: .smartFilterFeaturesDidChange,
            object: batch,
            userInfo: [SmartFilterNotificationKey.completedCIDs: batch]
        )
    }

    nonisolated static func candidate(from slice: FeedSlice) -> FeedFilterCandidate? {
        guard let item = slice.items.last else { return nil }
        var repostActorDID: String?
        if case .appBskyFeedDefsReasonRepost(let reason) = slice.reason {
            repostActorDID = reason.by.did.didString()
        }
        return candidate(
            from: slice,
            authorDID: item.post.author.did.didString(),
            repostActorDID: repostActorDID
        )
    }

    nonisolated static func candidate(from feedViewPost: AppBskyFeedDefs.FeedViewPost) -> FeedFilterCandidate? {
        guard let record = feedViewPost.post.record.decoded(AppBskyFeedPost.self) else { return nil }
        var repostActorDID: String?
        let isRepost: Bool
        if case .appBskyFeedDefsReasonRepost(let reason) = feedViewPost.reason {
            repostActorDID = reason.by.did.didString()
            isRepost = true
        } else {
            isRepost = false
        }
        return makeCandidate(
            post: feedViewPost.post,
            record: record,
            isRepost: isRepost,
            authorDID: feedViewPost.post.author.did.didString(),
            repostActorDID: repostActorDID
        )
    }

    nonisolated private static func candidate(
        from slice: FeedSlice,
        authorDID: String,
        repostActorDID: String?
    ) -> FeedFilterCandidate? {
        guard let item = slice.items.last else { return nil }
        return makeCandidate(
            post: item.post,
            record: item.record,
            isRepost: slice.isRepost,
            authorDID: authorDID,
            repostActorDID: repostActorDID
        )
    }

    nonisolated private static func makeCandidate(
        post: AppBskyFeedDefs.PostView,
        record: AppBskyFeedPost,
        isRepost: Bool,
        authorDID: String,
        repostActorDID: String?
    ) -> FeedFilterCandidate {
        let kind: FeedFilterPostKind
        if isRepost {
            kind = .repost
        } else if record.reply != nil {
            kind = .reply
        } else if let embed = record.embed {
            switch embed {
            case .appBskyEmbedRecord, .appBskyEmbedRecordWithMedia:
                kind = .quote
            default:
                kind = .original
            }
        } else {
            kind = .original
        }

        return FeedFilterCandidate(
            cid: post.cid.string,
            authorDID: authorDID,
            repostActorDID: repostActorDID,
            kind: kind,
            text: record.text,
            authoredAltText: authoredAltText(from: post.embed)
        )
    }

    nonisolated private static func authoredAltText(
        from embed: AppBskyFeedDefs.PostViewEmbedUnion?
    ) -> [String] {
        guard let embed else { return [] }
        switch embed {
        case .appBskyEmbedImagesView(let images):
            var result: [String] = []
            for img in images.images where !img.alt.isEmpty {
                result.append(img.alt)
            }
            return result
        case .appBskyEmbedGalleryView(let gallery):
            return gallery.items.compactMap { item in
                guard case .appBskyEmbedGalleryViewImage(let image) = item,
                      !image.alt.isEmpty else { return nil }
                return image.alt
            }
        case .appBskyEmbedVideoView(let video):
            if let alt = video.alt, !alt.isEmpty { return [alt] }
            return []
        case .appBskyEmbedRecordWithMediaView(let value):
            switch value.media {
            case .appBskyEmbedImagesView(let images):
                var result: [String] = []
                for img in images.images where !img.alt.isEmpty {
                    result.append(img.alt)
                }
                return result
            case .appBskyEmbedGalleryView(let gallery):
                return gallery.items.compactMap { item in
                    guard case .appBskyEmbedGalleryViewImage(let image) = item,
                          !image.alt.isEmpty else { return nil }
                    return image.alt
                }
            case .appBskyEmbedVideoView(let video):
                if let alt = video.alt, !alt.isEmpty { return [alt] }
                return []
            default:
                return []
            }
        default:
            return []
        }
    }
}

extension Notification.Name {
    static let smartFilterFeaturesDidChange = Notification.Name("SmartFilterFeaturesDidChange")
}
