import Foundation

/// Pure deterministic follow-up chip planner for Ask Catbird.
///
/// Uses zero LLM tokens and never incorporates untrusted post/web text so 1-tap
/// immediate-send follow-up chips cannot become a prompt-injection channel.
enum AskCatbirdFollowUpPlanner {
  static let maxSuggestionLength = 36
  static let maxSuggestions = 3

  static func suggestions(
    context: CopilotContext,
    skill: CopilotTurnPlan.Skill,
    sources: [CopilotSource],
    entities: [CopilotEntity] = [],
    hasProposal: Bool
  ) -> [String] {
    guard !hasProposal else { return [] }

    let hasWebSource = sources.contains { source in
      guard let uri = source.uri?.lowercased() else { return false }
      return uri.hasPrefix("http://") || uri.hasPrefix("https://")
    }

    var candidates: [String] = []

    switch context {
    case .post, .thread:
      switch skill {
      case .explainThread:
        candidates = [
          "How are people reacting?",
          hasWebSource ? "Check linked sources" : "Check claims and sources",
          "Draft a reply"
        ]
      case .factCheck:
        candidates = [
          "How are people reacting?",
          "What remains unverified?",
          "Find more posts on this"
        ]
      case .compareViewpoints:
        candidates = [
          "Summarize the main points",
          "Check claims and sources",
          "Draft a reply"
        ]
      case .draft:
        candidates = [
          "Make it shorter",
          "Try a different angle",
          "Check the thread context"
        ]
      default:
        candidates = [
          "Summarize this thread",
          "How are people reacting?",
          hasWebSource ? "Check linked sources" : "Who is the author?"
        ]
      }

    case .profile:
      switch skill {
      case .profileOverview:
        candidates = [
          "Find similar accounts",
          "What do they post most?",
          "Recent popular posts"
        ]
      case .draft:
        candidates = [
          "Make it shorter",
          "Try a different angle",
          "Summarize their posts"
        ]
      default:
        candidates = [
          "Summarize their posts",
          "Find similar accounts",
          "What topics do they cover?"
        ]
      }

    case .feed:
      candidates = [
        "What's trending here?",
        "Find similar feeds",
        "Who posts most here?"
      ]

    case .topic:
      candidates = [
        "Compare different viewpoints",
        hasWebSource ? "Check linked sources" : "Check claims and sources",
        "Find accounts covering this"
      ]

    case .search:
      candidates = [
        "Compare different viewpoints",
        "Find accounts covering this",
        "Find feeds about this"
      ]

    case .smartFilter:
      candidates = [
        "Explain what this filters",
        "Suggest refinements"
      ]

    case .general:
      if entities.contains(where: { $0.kind == .feed }) {
        candidates = [
          "Find similar feeds",
          "What's trending on Bluesky?",
          "Catch me up on my timeline"
        ]
      } else if entities.contains(where: { $0.kind == .profile }) {
        candidates = [
          "What do they post most?",
          "Find similar accounts",
          "Catch me up on my timeline"
        ]
      } else {
        candidates = [
          "Catch me up on my timeline",
          "Summarize my mentions",
          "What's trending on Bluesky?"
        ]
      }

    case .notifications:
      candidates = [
        "Show only unread mentions",
        "Check quote posts",
        "Catch me up on my timeline"
      ]

    case .bookmarks:
      candidates = [
        "Group my bookmarks by topic",
        "Find recent saved links",
        "Summarize the top saved post"
      ]

    case .list:
      candidates = [
        "Who posts most in this list?",
        "Summarize recent list posts",
        "Find similar feeds"
      ]

    case .starterPack:
      candidates = [
        "Who are the key accounts here?",
        "What feeds are included?",
        "Find similar accounts"
      ]
    }

    var seen = Set<String>()
    return candidates.filter { suggestion in
      !suggestion.isEmpty
        && suggestion.count <= maxSuggestionLength
        && seen.insert(suggestion).inserted
    }.prefix(maxSuggestions).map { $0 }
  }
}
