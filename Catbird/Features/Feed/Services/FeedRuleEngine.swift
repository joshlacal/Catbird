import Foundation

enum FeedRuleEngine {
    static func evaluate(
        _ candidate: FeedFilterCandidate,
        rules: [FeedFilterRule],
        semanticFeatures: PostSemanticFeatures?
    ) -> FeedFilterDecision {
        var pendingRuleIDs: [UUID]?
        var foldedCandidateTopics: Set<String>?

        for rule in rules where rule.isEnabled {
            guard structurallyMatches(candidate, rule: rule) else { continue }

            if rule.requiresSemanticClassification {
                guard let semanticFeatures else {
                    if pendingRuleIDs == nil {
                        pendingRuleIDs = [rule.id]
                    } else {
                        pendingRuleIDs?.append(rule.id)
                    }
                    continue
                }
                guard semanticallyMatches(
                    semanticFeatures,
                    groups: rule.semanticGroups,
                    foldedTopicsCache: &foldedCandidateTopics
                ) else {
                    continue
                }
            }

            switch rule.effectiveAction {
            case .collapse: return .collapsed(ruleID: rule.id)
            case .hide: return .hidden(ruleID: rule.id)
            }
        }

        if let pendingRuleIDs, !pendingRuleIDs.isEmpty {
            return .pending(ruleIDs: pendingRuleIDs)
        }
        return .unaffected
    }

    @inline(__always)
    private static func structurallyMatches(
        _ candidate: FeedFilterCandidate,
        rule: FeedFilterRule
    ) -> Bool {
        guard rule.postKinds.contains(candidate.kind) else { return false }

        let authoredMatch = rule.actorRoles.contains(.contentAuthor)
            && candidate.authorDID == rule.targetActorDID
        let repostMatch = rule.actorRoles.contains(.repostActor)
            && candidate.repostActorDID == rule.targetActorDID
        return authoredMatch || repostMatch
    }

    private static func semanticallyMatches(
        _ features: PostSemanticFeatures,
        groups: [SemanticPredicateGroup],
        foldedTopicsCache: inout Set<String>?
    ) -> Bool {
        for group in groups {
            var matchedAlternative = false
            for predicate in group.alternatives {
                switch predicate {
                case .topic(let topic):
                    guard !features.topics.isEmpty else { continue }
                    let foldedSet: Set<String>
                    if let existing = foldedTopicsCache {
                        foldedSet = existing
                    } else {
                        let built = Set(features.topics.map(MutedWordMatcher.fold))
                        foldedTopicsCache = built
                        foldedSet = built
                    }
                    if foldedSet.contains(MutedWordMatcher.fold(topic)) {
                        matchedAlternative = true
                    }
                case .tone(let tone):
                    if features.tones.contains(tone) {
                        matchedAlternative = true
                    }
                case .behavior(let behavior):
                    if features.behaviors.contains(behavior) {
                        matchedAlternative = true
                    }
                }
                if matchedAlternative { break }
            }
            if !matchedAlternative { return false }
        }
        return true
    }
}
