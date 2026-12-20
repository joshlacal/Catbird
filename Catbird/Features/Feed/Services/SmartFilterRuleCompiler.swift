import Foundation

enum SmartFilterCompilerError: LocalizedError, Equatable {
    case emptyRule
    case unsupportedIntent

    var errorDescription: String? {
        switch self {
        case .emptyRule:
            return String(
                localized: "Enter what you want Catbird to filter.",
                comment: "Validation error when the user submits an empty Smart Filter rule"
            )
        case .unsupportedIntent:
            return String(
                localized: "Catbird cannot represent that rule reliably yet. Try replies, reposts, quote posts, a topic, or an expressed tone.",
                comment: "Validation error when a Smart Filter prompt cannot be compiled into supported filter predicates"
            )
        }
    }
}

enum SmartFilterRuleCompiler {
    /// A conservative, offline compiler for common rules. The intelligence agent
    /// can propose the same schema, but it is never allowed to invent operations.
    static func compileDeterministically(
        _ rawText: String,
        accountDID: String,
        targetActorDID: String,
        preferredAction: FeedFilterAction? = nil,
        existingID: UUID? = nil
    ) throws -> FeedFilterRule {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw SmartFilterCompilerError.emptyRule }
        let normalized = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)

        let inferredAction: FeedFilterAction = normalized.contains("collapse") ? .collapse : .hide
        let action = preferredAction ?? inferredAction
        var roles: Set<FeedFilterActorRole> = [.contentAuthor]
        var kinds: Set<FeedFilterPostKind> = []
        var alternatives: [SemanticPredicate] = []

        let mentionsReposts = normalized.contains("repost")
        if mentionsReposts {
            kinds.insert(.repost)
        }
        if normalized.contains("quote post")
            || normalized.contains("quotes from")
            || normalized.range(of: #"\bquotes?\b"#, options: .regularExpression) != nil {
            kinds.insert(.quote)
        }
        if normalized.contains("repl") {
            kinds.insert(.reply)
        }
        if mentionsReposts {
            // "Hide reposts from X" is about what X reposts; "replies and reposts" also covers X's own posts.
            roles = kinds == [.repost] ? [.repostActor] : [.contentAuthor, .repostActor]
        }
        if mentionsReposts {
            // "Hide reposts from X" is about what X reposts; "replies and reposts" also covers X's own posts.
            roles = kinds == [.repost] ? [.repostActor] : [.contentAuthor, .repostActor]
        }

        let toneTerms: [(String, SemanticTone)] = [
            ("angry", .anger), ("anger", .anger),
            ("hostile", .hostility), ("hostility", .hostility),
            ("contempt", .contempt), ("distress", .distress),
            ("sad", .sadness), ("fear", .fear),
        ]
        for (term, tone) in toneTerms where normalized.contains(term) {
            let predicate = SemanticPredicate.tone(tone)
            if !alternatives.contains(predicate) { alternatives.append(predicate) }
        }

        let behaviorTerms: [(String, ObservablePostBehavior)] = [
            ("insult", .personalInsult), ("fighting", .activeConflict),
            ("conflict", .activeConflict), ("argu", .activeConflict), ("sarcas", .sarcasm),
            ("solicit", .solicitation),
        ]
        for (term, behavior) in behaviorTerms where normalized.contains(term) {
            let predicate = SemanticPredicate.behavior(behavior)
            if !alternatives.contains(predicate) { alternatives.append(predicate) }
        }

        if let topic = topicPhrase(in: text) {
            alternatives.append(.topic(topic))
        }

        guard !kinds.isEmpty || !alternatives.isEmpty else {
            throw SmartFilterCompilerError.unsupportedIntent
        }
        if kinds.isEmpty {
            kinds = [.original, .reply, .quote]
        }

        return FeedFilterRule(
            id: existingID ?? UUID(),
            accountDID: accountDID,
            rawText: text,
            targetActorDID: targetActorDID,
            actorRoles: roles,
            postKinds: kinds,
            semanticGroups: alternatives.isEmpty ? [] : [SemanticPredicateGroup(alternatives: alternatives)],
            action: action
        )
    }

    /// Plain-language breakdown of every structural and semantic predicate in `rule`.
    static func predicateDescriptions(for rule: FeedFilterRule) -> [String] {
        var lines: [String] = []

        let actionLabel: String
        switch rule.effectiveAction {
        case .hide:
            actionLabel = String(localized: "Action: Hide matching posts in Home", comment: "Smart Filter predicate breakdown line for Hide action")
        case .collapse:
            if rule.action == .hide {
                actionLabel = String(localized: "Action: Collapse in Home (behavioral rules always collapse)", comment: "Smart Filter predicate breakdown line when behavioral predicate forces Collapse")
            } else {
                actionLabel = String(localized: "Action: Collapse matching posts in Home", comment: "Smart Filter predicate breakdown line for Collapse action")
            }
        }
        lines.append(actionLabel)

        let kindNames = rule.postKinds
            .sorted { $0.rawValue < $1.rawValue }
            .map { kind -> String in
                switch kind {
                case .original: return String(localized: "Original posts", comment: "Smart Filter post kind label")
                case .reply: return String(localized: "Replies", comment: "Smart Filter post kind label")
                case .quote: return String(localized: "Quote posts", comment: "Smart Filter post kind label")
                case .repost: return String(localized: "Reposts", comment: "Smart Filter post kind label")
                }
            }
        if !kindNames.isEmpty {
            lines.append(
                String(
                    localized: "Post types: \(kindNames.formatted())",
                    comment: "Smart Filter predicate breakdown line listing matched post kinds"
                )
            )
        }

        if rule.targetActorDID == rule.accountDID {
            if rule.actorRoles == [.repostActor] {
                lines.append(String(localized: "Applies to: Reposts from anyone in Home", comment: "Smart Filter Home-wide repost actor role description"))
            } else {
                lines.append(String(localized: "Applies to: Posts from any account in Home (excluding your own)", comment: "Smart Filter Home-wide actor role description"))
            }
        } else if rule.actorRoles == [.repostActor] {
            lines.append(String(localized: "Applies when: Reposted by this account", comment: "Smart Filter actor role description"))
        } else {
            lines.append(String(localized: "Applies when: Written by this account", comment: "Smart Filter actor role description"))
        }

        for group in rule.semanticGroups {
            let groupLabels = group.alternatives.map { predicate -> String in
                switch predicate {
                case .topic(let topic):
                    return String(localized: "Topic “\(topic)”", comment: "Smart Filter topic predicate label")
                case .tone(let tone):
                    return String(localized: "Tone: \(toneLabel(tone))", comment: "Smart Filter tone predicate label")
                case .behavior(let behavior):
                    return String(localized: "Behavior: \(behaviorLabel(behavior))", comment: "Smart Filter behavior predicate label")
                }
            }
            if !groupLabels.isEmpty {
                lines.append(
                    String(
                        localized: "Matches: \(groupLabels.formatted(.list(type: .or)))",
                        comment: "Smart Filter semantic match condition line"
                    )
                )
            }
        }

        return lines
    }

    private static func toneLabel(_ tone: SemanticTone) -> String {
        switch tone {
        case .anger: return String(localized: "Anger", comment: "Smart Filter tone label")
        case .hostility: return String(localized: "Hostility", comment: "Smart Filter tone label")
        case .contempt: return String(localized: "Contempt", comment: "Smart Filter tone label")
        case .distress: return String(localized: "Distress", comment: "Smart Filter tone label")
        case .sadness: return String(localized: "Sadness", comment: "Smart Filter tone label")
        case .fear: return String(localized: "Fear", comment: "Smart Filter tone label")
        case .positive: return String(localized: "Positive", comment: "Smart Filter tone label")
        case .neutral: return String(localized: "Neutral", comment: "Smart Filter tone label")
        }
    }

    private static func behaviorLabel(_ behavior: ObservablePostBehavior) -> String {
        switch behavior {
        case .hostility: return String(localized: "Hostility", comment: "Smart Filter behavior label")
        case .personalInsult: return String(localized: "Personal insults", comment: "Smart Filter behavior label")
        case .activeConflict: return String(localized: "Arguing", comment: "Smart Filter behavior label for posts that are part of an argument")
        case .sarcasm: return String(localized: "Sarcasm", comment: "Smart Filter behavior label")
        case .solicitation: return String(localized: "Asking for things", comment: "Smart Filter behavior label for posts asking for money, follows or other things")
        }
    }

    static func confirmationSummary(for rule: FeedFilterRule, actorName: String) -> String {
        let localizedKinds = rule.postKinds
            .sorted { $0.rawValue < $1.rawValue }
            .map { kind -> String in
                switch kind {
                case .original:
                    return String(localized: "original", comment: "Post kind label in Smart Filter summary: original posts")
                case .reply:
                    return String(localized: "reply", comment: "Post kind label in Smart Filter summary: reply posts")
                case .quote:
                    return String(localized: "quote", comment: "Post kind label in Smart Filter summary: quote posts")
                case .repost:
                    return String(localized: "repost", comment: "Post kind label in Smart Filter summary: reposts")
                }
            }
            .formatted()
        let isHide = rule.effectiveAction == .hide
        let isRepost = rule.actorRoles == [.repostActor]
        let hasSemantic = !rule.semanticGroups.isEmpty

        switch (isHide, isRepost, hasSemantic) {
        case (true, true, true):
            return String(
                localized: "In Home: Hide \(localizedKinds) posts reposted by \(actorName) when the semantic conditions match.",
                comment: "Smart Filter confirmation summary — first variable is formatted post kinds, second is the actor's name."
            )
        case (true, true, false):
            return String(
                localized: "In Home: Hide \(localizedKinds) posts reposted by \(actorName).",
                comment: "Smart Filter confirmation summary — first variable is formatted post kinds, second is the actor's name."
            )
        case (true, false, true):
            return String(
                localized: "In Home: Hide \(localizedKinds) posts written by \(actorName) when the semantic conditions match.",
                comment: "Smart Filter confirmation summary — first variable is formatted post kinds, second is the actor's name."
            )
        case (true, false, false):
            return String(
                localized: "In Home: Hide \(localizedKinds) posts written by \(actorName).",
                comment: "Smart Filter confirmation summary — first variable is formatted post kinds, second is the actor's name."
            )
        case (false, true, true):
            return String(
                localized: "In Home: Collapse \(localizedKinds) posts reposted by \(actorName) when the semantic conditions match.",
                comment: "Smart Filter confirmation summary — first variable is formatted post kinds, second is the actor's name."
            )
        case (false, true, false):
            return String(
                localized: "In Home: Collapse \(localizedKinds) posts reposted by \(actorName).",
                comment: "Smart Filter confirmation summary — first variable is formatted post kinds, second is the actor's name."
            )
        case (false, false, true):
            return String(
                localized: "In Home: Collapse \(localizedKinds) posts written by \(actorName) when the semantic conditions match.",
                comment: "Smart Filter confirmation summary — first variable is formatted post kinds, second is the actor's name."
            )
        case (false, false, false):
            return String(
                localized: "In Home: Collapse \(localizedKinds) posts written by \(actorName).",
                comment: "Smart Filter confirmation summary — first variable is formatted post kinds, second is the actor's name."
            )
        }
    }

    private static func topicPhrase(in text: String) -> String? {
        let patterns = ["talking about ", "posts about ", "discussion of "]
        let lowered = text.lowercased()
        guard let marker = patterns.first(where: { lowered.contains($0) }),
              let range = lowered.range(of: marker) else { return nil }
        var topic = String(text[range.upperBound...])
        for suffix in [
            " from this person", " from this account", " from this user", " from them",
            " from him", " from her", " by this person", " by this account"
        ] {
            if let suffixRange = topic.lowercased().range(of: suffix) {
                topic = String(topic[..<suffixRange.lowerBound])
            }
        }
        topic = topic.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return topic.isEmpty ? nil : topic
    }
}
