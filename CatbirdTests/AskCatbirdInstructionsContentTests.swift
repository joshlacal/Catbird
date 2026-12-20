import Foundation
import Testing
@testable import Catbird

struct AskCatbirdInstructionsContentTests {
  private let routes: [CopilotModelRoute] = [.onDevice, .privateCloudCompute]

  private func headings(_ text: String) -> [String] {
    ["Today", "Method", "Task approach", "Reading posts:", "Answer style:", "Trust boundary:", "Actions:"]
      .compactMap { heading in text.range(of: heading).map { (heading, $0.lowerBound) } }
      .sorted { $0.1 < $1.1 }
      .map(\.0)
  }

  @Test func sectionsAppearInDocumentedOrder() {
    for route in routes {
      let text = AskCatbirdInstructions.text(skill: .catchUp, route: route, hasTools: true)
      let order = headings(text)
      let expected = ["Today", "Method", "Task approach", "Reading posts:", "Answer style:", "Trust boundary:", "Actions:"]
      #expect(order == expected, "route \(route)")
    }
  }

  @Test func readingPostsIsPresentOnBothRoutesWithAndWithoutTools() {
    for route in routes {
      for hasTools in [true, false] {
        let text = AskCatbirdInstructions.text(skill: .general, route: route, hasTools: hasTools)
        #expect(text.contains("Reading posts:"))
        #expect(text.contains("joke"))
        #expect(text.lowercased().contains("never repeat the insult, nickname or accusation"))
      }
    }
  }

  @Test func cardRuleIsPresentAndTeachesNoBackticksOrExampleRefs() {
    let refPattern = /\[\[[^\]]*\]\]/
    for route in routes {
      let text = AskCatbirdInstructions.text(skill: .general, route: route, hasTools: true)
      #expect(text.contains("Never invent, renumber or guess"))
      #expect(text.contains("never in backticks or quotes") || text.contains("never put a ref inside backticks"))
      #expect(text.contains("no cards"))
      #expect(!text.contains("`[["))
      #expect(!text.contains("[[p3]]"))
      #expect(text.matches(of: refPattern).isEmpty, "Instructions must not contain example refs")
    }
  }

  @Test func scopeNamesWhatAskCatbirdDoesAndRelaxesNoTrustRules() {
    for route in routes {
      for hasTools in [true, false] {
        let text = AskCatbirdInstructions.text(skill: .general, route: route, hasTools: hasTools)
        #expect(text.contains("not memory"))
        #expect(text.contains("official Bluesky app"))
        #expect(!text.contains("whether claims hold up"))
        #expect(!text.contains("research and action assistant"))
        #expect(text.contains("fake"))
      }
    }
  }

  @Test func toollessIdentityDoesNotMentionTools() {
    for route in routes {
      let text = AskCatbirdInstructions.text(skill: .general, route: route, hasTools: false)
      #expect(!text.contains("read tools"))
    }
  }

  @Test func instructionsContainNoProfanityOrLiteralTimeToken() {
    let banned = ["shitpost", "fuck", "shit", "$CURRENTTIME", "two genders"]
    for route in routes {
      for skill in CopilotTurnPlan.Skill.allCases {
        let text = AskCatbirdInstructions.text(skill: skill, route: route, hasTools: true).lowercased()
        for word in banned { #expect(!text.contains(word.lowercased()), "\(word) in \(route) \(skill)") }
      }
    }
  }

  @Test func catchUpStartsFromTheTrendDescriptionAndAvoidsQuotingInsults() {
    for route in routes {
      let text = AskCatbirdInstructions.text(skill: .catchUp, route: route, hasTools: true)
      #expect(text.contains("Bluesky's own summary"))
      #expect(text.contains("reporting"))
      #expect(text.contains("quoting no insults or accusations"))
    }
    let compare = AskCatbirdInstructions.text(skill: .compareViewpoints, route: .privateCloudCompute, hasTools: true)
    #expect(compare.contains("strongest form"))
    #expect(compare.contains("Never repeat insults"))
  }

  @Test func compactTextKeepsTheNeverRestatePostsRule() {
    let text = AskCatbirdInstructions.text(skill: .general, route: .onDevice, hasTools: true)
    #expect(text.contains("Never restate or list posts back"))
  }
}
