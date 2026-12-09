import Foundation
import Petrel

actor SmartFilterCoordinator {
    static let shared = SmartFilterCoordinator()

    private let ruleStore = SmartFilterRuleStore.shared
    private let cache = PostSemanticFeatureCache.shared
    private var inFlightCIDs: Set<String> = []
    private var queuedCIDs: Set<String> = []
    private var queuedJobs: [(FeedFilterCandidate, PostSemanticFeatureCache.Key)] = []
    private var queuedHeadIndex: Int = 0
    private let modelGeneration = ProcessInfo.processInfo.operatingSystemVersionString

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

        Task { [weak self] in
            #if canImport(FoundationModels)
            if #available(iOS 26.0, macOS 26.0, *) {
                do {
                    let classifier = SystemPostSemanticClassifier()
                    let features = try await classifier.features(for: candidate)
                    await self?.cache.insert(features, for: key)
                    NotificationCenter.default.post(
                        name: .smartFilterFeaturesDidChange,
                        object: candidate.cid
                    )
                } catch {
                    // Fail open. A missing or rejected classification never hides content.
                }
            }
            #endif
            await self?.finished(candidate.cid)
        }
    }

    private func finished(_ cid: String) {
        inFlightCIDs.remove(cid)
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

    nonisolated private static func candidate(
        from slice: FeedSlice,
        authorDID: String,
        repostActorDID: String?
    ) -> FeedFilterCandidate? {
        guard let item = slice.items.last else { return nil }
        let kind: FeedFilterPostKind
        if slice.isRepost {
            kind = .repost
        } else if item.record.reply != nil {
            kind = .reply
        } else if let embed = item.record.embed {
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
            cid: item.post.cid.string,
            authorDID: authorDID,
            repostActorDID: repostActorDID,
            kind: kind,
            text: item.record.text,
            authoredAltText: authoredAltText(from: item.post.embed)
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
