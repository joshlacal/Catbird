import Foundation
import PetrelCatbird

/// Evaluates whether a hydrated Bluesky account genuinely fits a community's focus
/// (for example, distinguishing hands-on iOS/Swift developers from Apple beat journalists,
/// rumor outlets, or tangential commentators in builder/practitioner communities).
public enum CommunityMemberRelevanceClassifier {
  public enum CommunityArchetype: Equatable, Sendable {
    case practitionerBuilder
    case mediaCommentary
    case generalInterest
  }

  public enum MemberClassification: Equatable, Sendable {
    case practitioner
    case neutral
    case tangential
    case commentatorOrJournalist
  }

  public struct CommunityDescriptor: Equatable, Sendable {
    public let title: String
    public let description: String
    public let sceneTitle: String
    public let macroCategory: String
    public let curatedListTags: [String]

    public init(
      title: String,
      description: String = "",
      sceneTitle: String = "",
      macroCategory: String = "",
      curatedListTags: [String] = []
    ) {
      self.title = title
      self.description = description
      self.sceneTitle = sceneTitle
      self.macroCategory = macroCategory
      self.curatedListTags = curatedListTags
    }

    public init(summary: BlueCatbirdIntelDefs.CommunitySummary) {
      self.init(
        title: summary.title,
        description: summary.description,
        sceneTitle: summary.sceneTitle,
        macroCategory: summary.macroCategory,
        curatedListTags: summary.curatedListTags
      )
    }
  }

  public struct MemberSignals: Equatable, Sendable {
    public let handle: String
    public let displayName: String
    public let bio: String
    public let role: CommunityRole?
    public let whyPicked: String
    public let repostShareBps: Int?
    public let samplePostTexts: [String]

    public init(
      handle: String,
      displayName: String,
      bio: String,
      role: CommunityRole? = nil,
      whyPicked: String = "",
      repostShareBps: Int? = nil,
      samplePostTexts: [String] = []
    ) {
      self.handle = handle
      self.displayName = displayName
      self.bio = bio
      self.role = role
      self.whyPicked = whyPicked
      self.repostShareBps = repostShareBps
      self.samplePostTexts = samplePostTexts
    }

    public init(
      profile: HydratedRecommendedProfile,
      memberRef: BlueCatbirdIntelDefs.CommunityMemberRef? = nil,
      samplePostTexts: [String] = []
    ) {
      self.init(
        handle: profile.handle,
        displayName: profile.displayName,
        bio: profile.bio,
        role: memberRef.map { CommunityRole(rawRole: $0.role) },
        whyPicked: memberRef?.whyPicked ?? "",
        repostShareBps: memberRef?.repostShareBps,
        samplePostTexts: samplePostTexts
      )
    }
  }

  public struct Assessment: Equatable, Sendable {
    public let archetype: CommunityArchetype
    public let classification: MemberClassification
    public let practitionerScore: Int
    public let commentatorScore: Int
    public let shouldExclude: Bool

    /// Lower tiers rank earlier while preserving server order within each tier.
    public var rankTier: Int {
      switch archetype {
      case .practitionerBuilder:
        switch classification {
        case .practitioner: return 0
        case .neutral: return 1
        case .tangential: return 2
        case .commentatorOrJournalist: return 3
        }
      case .mediaCommentary:
        switch classification {
        case .commentatorOrJournalist: return 0
        case .practitioner, .neutral: return 1
        case .tangential: return 2
        }
      case .generalInterest:
        return 0
      }
    }

    public var netScore: Int { practitionerScore - commentatorScore }
  }

  // MARK: - Signal Patterns

  private static let mediaCommunityPattern =
    #"\b(?:journalis\w*|reporters?|correspondents?|news|press|media|rumors?|leaks?|analysts?|pundits?|commentary|critics?|reviews?|podcasts?|newsletters?|politics|civics)\b"#

  private static let practitionerCommunityPattern =
    #"\b(?:developers?|devs?|engineers?|engineering|programmers?|programming|coders?|coding|builders?|makers?|architects?|swift|swiftui|ios|macos|xcode|rust|python|kotlin|typescript|javascript|gamedev|game\s+dev|indiedev|indie\s+dev|open[- ]?source|software|craft|illustrators?|artists?|photographers?|writers?|authors?|musicians?|researchers?|scientists?|designers?)\b"#

  private static let journalistRolePattern =
    #"\b(?:(?:chief|senior|staff|managing|executive|tech|apple|news|investigative|national|global|contributing|deputy)\s+)?(?:journalist|reporter|correspondent|columnist|editor(?:-in-chief)?|broadcaster|anchor|pundit|newsroom|beat\s+reporter|tech\s+analyst|industry\s+analyst|leaker)\b"#

  private static let coverageBeatPattern =
    #"\b(?:covering\s+\w+|covers\s+\w+|reporting\s+on|reports\s+on|writes?\s+about|beats?:|on\s+the\s+\w+\s+beat|breaking\s+news|scoops?|dm\s+(?:for|with)\s+tips|tips\s+welcome|signal\s*:|press\s+inquiries)\b"#

  private static let newsOutletPattern =
    #"\b(?:bloomberg|reuters|associated\s+press|nytimes|new\s+york\s+times|wsj|wall\s+street\s+journal|washington\s+post|the\s+verge|techcrunch|9to5mac|macrumors|appleinsider|cnbc|forbes|wired|ars\s+technica|engadget|axios|politico|the\s+information|business\s+insider|financial\s+times|cult\s+of\s+mac|imore|macworld)\b"#

  private static let newsPostPattern =
    #"\b(?:breaking\s*:|scoop\s*:|sources\s+say|people\s+familiar\s+with|according\s+to\s+sources|reportedly|supply\s+chain|new\s+report\s*:|rumor\s*:|leaked\s+renders?|expected\s+to\s+launch|planning\s+to\s+unveil)\b"#

  private static let practitionerRolePattern =
    #"\b(?:software\s+engineer|ios\s+(?:dev|developer|engineer)|macos\s+(?:dev|developer|engineer)|apple\s+platforms?\s+(?:dev|developer|engineer)|swift\s+(?:dev|developer|engineer)|indie\s+(?:dev|developer|maker)|app\s+(?:dev|developer|maker)|developer|engineer|programmer|coder|software\s+architect|maintainer|open[- ]?source|github\.com|gitlab\.com|testflight|app\s+store|cto|staff\s+engineer|principal\s+engineer|product\s+designer|ui/ux\s+designer|game\s+dev|gamedev|illustrator|artist|photographer|researcher|scientist|professor|phd)\b"#

  private static let practitionerActionPattern =
    #"\b(?:building\b|making\b|shipping\b|coding\b|hacking\s+on|developing\b|maintaining\b|creator\s+of|maker\s+of|i\s+build\b|i\s+make\b|i\s+write\s+code|working\s+on\s+(?:apps?|tools?|libraries?|frameworks?|packages?|games?))\b"#

  private static let practitionerPostPattern =
    #"\b(?:shipped|built|fixed\s+a\s+bug|pull\s+request|open[- ]?sourced|swiftui|uikit|appkit|xcode|compiler|refactor|sdk|framework|swiftpm|testflight|shader|async/await|struct\s+\w+|func\s+\w+)\b"#

  private static let appleDevCueTokens: [String] = [
    "swift", "swiftui", "uikit", "appkit", "xcode", "objective-c", "objc", "cocoapods",
    "swiftpm", "coredata", "swiftdata", "metal", "storekit", "cloudkit", "widgetkit",
    "foundationmodels", "indiedev", "iosdev", "macosdev", "testflight", "cocoa",
    "ios developer", "ios engineer", "macos developer", "macos engineer",
    "visionos developer", "watchos developer"
  ]

  /// Brand/product/OS nouns that frequently appear in news/commentary bios ("covering Apple, iOS, macOS")
  /// and must not by themselves count as technical practitioner signals.
  private static let genericNonPractitionerTerms: Set<String> = [
    "apple", "google", "microsoft", "meta", "amazon", "tesla", "nvidia", "openai",
    "iphone", "ipad", "mac", "ios", "macos", "ipados", "watchos", "visionos", "android",
    "tech", "technology", "news", "community", "group", "groups", "people", "fans",
    "world", "and", "the", "for", "with", "about", "craft", "builders", "developers"
  ]

  // MARK: - Classification

  public static func archetype(for community: CommunityDescriptor) -> CommunityArchetype {
    let heading = normalized("\(community.title) \(community.sceneTitle)")
    let full = normalized(
      ([community.title, community.sceneTitle, community.description] + community.curatedListTags)
        .joined(separator: " ")
    )

    if community.macroCategory == "news_civics_history" || matches(heading, mediaCommunityPattern) {
      return .mediaCommentary
    }
    if community.macroCategory == "software_ai_tech" || matches(full, practitionerCommunityPattern) {
      return .practitionerBuilder
    }
    return .generalInterest
  }

  public static func assess(
    member: MemberSignals,
    in community: CommunityDescriptor
  ) -> Assessment {
    let kind = archetype(for: community)
    let profileText = normalized("\(member.displayName) \(member.handle) \(member.bio)")
    let bioText = normalized(member.bio)
    let postsText = normalized(member.samplePostTexts.joined(separator: " "))

    var commentatorScore = 0
    if matches(profileText, journalistRolePattern) {
      commentatorScore += 45
    }
    if matches(bioText, coverageBeatPattern) {
      commentatorScore += 35
    }
    if matches(profileText, newsOutletPattern) {
      commentatorScore += 30
    }
    if !postsText.isEmpty, matches(postsText, newsPostPattern) {
      commentatorScore += 20
    }

    var practitionerScore = 0
    if matches(profileText, practitionerRolePattern) {
      practitionerScore += 40
    }
    if matches(bioText, practitionerActionPattern) {
      practitionerScore += 25
    }

    let domainCues = domainPractitionerCues(for: community)
    if !domainCues.isEmpty {
      let combinedCandidate = "\(profileText) \(postsText)"
      var matchedDomainCues = 0
      for cue in domainCues {
        let escaped = NSRegularExpression.escapedPattern(for: cue)
        if matches(combinedCandidate, #"\b\#(escaped)\b"#) {
          matchedDomainCues += 1
        }
      }
      practitionerScore += min(45, matchedDomainCues * 20)
    }

    if !postsText.isEmpty, matches(postsText, practitionerPostPattern) {
      practitionerScore += 25
    }

    if practitionerScore == 0 {
      if let repostShare = member.repostShareBps, repostShare >= 6500 {
        commentatorScore += 15
      }
      if member.role == .projectOrStudio,
         matches("\(bioText) \(normalized(member.whyPicked))", #"\b(?:news|publication|magazine|rumors?|coverage|press|daily\s+updates)\b"#) {
        commentatorScore += 25
      }
    }

    let classification: MemberClassification
    let shouldExclude: Bool

    switch kind {
    case .practitionerBuilder:
      if commentatorScore >= 35 && practitionerScore < 30 {
        classification = .commentatorOrJournalist
        shouldExclude = true
      } else if practitionerScore >= 25 {
        classification = .practitioner
        shouldExclude = false
      } else if commentatorScore >= 25 && practitionerScore == 0 {
        classification = .tangential
        shouldExclude = true
      } else {
        classification = .neutral
        shouldExclude = false
      }
    case .mediaCommentary:
      if commentatorScore >= 25 {
        classification = .commentatorOrJournalist
      } else if practitionerScore >= 25 {
        classification = .practitioner
      } else {
        classification = .neutral
      }
      shouldExclude = false
    case .generalInterest:
      if practitionerScore >= 25 {
        classification = .practitioner
      } else if commentatorScore >= 35 {
        classification = .commentatorOrJournalist
      } else {
        classification = .neutral
      }
      shouldExclude = false
    }

    return Assessment(
      archetype: kind,
      classification: classification,
      practitionerScore: practitionerScore,
      commentatorScore: commentatorScore,
      shouldExclude: shouldExclude
    )
  }

  public static func assess(
    profile: HydratedRecommendedProfile,
    in community: BlueCatbirdIntelDefs.CommunitySummary,
    memberRef: BlueCatbirdIntelDefs.CommunityMemberRef? = nil,
    samplePostTexts: [String] = []
  ) -> Assessment {
    assess(
      member: MemberSignals(profile: profile, memberRef: memberRef, samplePostTexts: samplePostTexts),
      in: CommunityDescriptor(summary: community)
    )
  }

  /// Filters out mismatched commentators/journalists from practitioner communities and stably
  /// prioritizes verified practitioners while preserving original server order within each tier.
  public static func filterAndRankProfiles(
    _ profiles: [HydratedRecommendedProfile],
    for community: BlueCatbirdIntelDefs.CommunitySummary,
    postsByAuthorDID: [String: [String]] = [:]
  ) -> [HydratedRecommendedProfile] {
    let descriptor = CommunityDescriptor(summary: community)
    let assessed = profiles.enumerated().compactMap { index, profile -> (Int, HydratedRecommendedProfile, Assessment)? in
      let assessment = assess(
        member: MemberSignals(
          profile: profile,
          samplePostTexts: postsByAuthorDID[profile.did] ?? []
        ),
        in: descriptor
      )
      guard !assessment.shouldExclude else { return nil }
      return (index, profile, assessment)
    }
    return assessed.sorted { lhs, rhs in
      if lhs.2.rankTier != rhs.2.rankTier {
        return lhs.2.rankTier < rhs.2.rankTier
      }
      return lhs.0 < rhs.0
    }.map(\.1)
  }

  // MARK: - Helpers

  private static func domainPractitionerCues(for community: CommunityDescriptor) -> [String] {
    let text = normalized(
      ([community.title, community.sceneTitle, community.description] + community.curatedListTags)
        .joined(separator: " ")
    )
    var cues: [String] = []
    var seen = Set<String>()

    func add(_ token: String) {
      let clean = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard clean.count >= 3,
            !genericNonPractitionerTerms.contains(clean),
            seen.insert(clean).inserted else { return }
      cues.append(clean)
    }

    if matches(text, #"\b(?:ios|swift|swiftui|xcode|macos|uikit|appkit|visionos)\b"#) {
      for cue in appleDevCueTokens { add(cue) }
    }

    for tag in community.curatedListTags {
      add(tag.replacingOccurrences(of: "#", with: ""))
    }

    // Add distinctive technical tokens from the community title (excluding generic nouns).
    let rawWords = community.title
      .lowercased(with: Locale(identifier: "en_US_POSIX"))
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
    for word in rawWords where word.count >= 4 {
      add(word)
    }
    return cues
  }

  private static func normalized(_ value: String) -> String {
    value.lowercased(with: Locale(identifier: "en_US_POSIX"))
      .replacingOccurrences(of: "’", with: "'")
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func matches(_ value: String, _ pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression) != nil
  }
}
