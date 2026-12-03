import Foundation
import OSLog
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - On-device query expansion

/// Rewrites a free-text interest ("the cozy Christmas movies my mom watches") into a few short
/// phrases the intelligence catalog's search understands ("holiday movies", "hallmark movies").
/// Runs on device with Apple's system model; the query never leaves the device through this path.
/// Returns nothing when the model is unavailable, so search falls back to the catalog alone.
enum OnboardingQueryExpander {
  static let maxPhrases = 3
  private static let logger = Logger(subsystem: "blue.catbird", category: "OnboardingQueryExpander")

  static var isAvailable: Bool {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, macOS 26.0, *) {
      return SystemLanguageModel.default.isAvailable
    }
    #endif
    return false
  }

  static func expand(_ query: String) async -> [String] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 3, trimmed.count <= 160 else { return [] }
    #if canImport(FoundationModels)
    if #available(iOS 26.0, macOS 26.0, *), SystemLanguageModel.default.isAvailable {
      do {
        let phrases = try await OnDeviceExpansion.run(trimmed)
        return normalized(phrases, excluding: trimmed)
      } catch {
        logger.info("Query expansion unavailable: \(error.localizedDescription, privacy: .public)")
      }
    }
    #endif
    return []
  }

  /// Lowercased, de-duplicated, short phrases other than the query itself.
  static func normalized(_ phrases: [String], excluding query: String) -> [String] {
    var out: [String] = []
    var seen: Set<String> = [query.lowercased()]
    for raw in phrases {
      let phrase = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
      guard phrase.count >= 3, phrase.count <= 40, seen.insert(phrase).inserted else { continue }
      out.append(phrase)
      if out.count >= maxPhrases { break }
    }
    return out
  }
}

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
private enum OnDeviceExpansion {
  @Generable
  struct Phrases {
    @Guide(description: "Two or three short search phrases (1 to 3 words each) naming the hobby, genre, show or activity, using the common words people post with.", .count(2...3))
    var phrases: [String]
  }

  static func run(_ query: String) async throws -> [String] {
    let session = LanguageModelSession(
      instructions: """
        You turn what someone says they enjoy into short search phrases for finding groups of \
        people on a social network who post about it. Name the interest itself, not the person. \
        Prefer everyday words: "christmas movies", "backyard chickens", "home decor".
        """
    )
    let response = try await session.respond(
      to: "Interest: \(query)",
      generating: Phrases.self,
      options: GenerationOptions(temperature: 0)
    )
    return response.content.phrases
  }
}
#endif
