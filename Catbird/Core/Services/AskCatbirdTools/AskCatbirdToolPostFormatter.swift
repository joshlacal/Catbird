import Foundation
import Petrel

/// The model-facing shape of a post in Ask Catbird read results.
///
/// Read results share a small context window, so each post carries only what
/// helps an answer: who wrote it, when, the authored text, engagement, short
/// media descriptions and quoted text. Storage identities other than the post
/// identifier (CIDs, DIDs, reply references) are left out, and coverage that is
/// the same for every post is stated once per result rather than per post.
enum AskCatbirdToolPostFormatter {
  /// A post is at most 300 graphemes, so this keeps whole posts and bounds quotes.
  static let textLimit = 300
  static let quotedTextLimit = 300
  static let mediaTextLimit = 200

  static let coverage = """
  Post text, attachment descriptions, link previews and quoted posts only. Images, video and \
  linked pages were not inspected. Counts are as of retrieval. A post's id (such as p3) is for tool \
  arguments and citation links like [@alice](p3), never visible text.
  """

  struct Quoted: Codable, Equatable {
    /// Lets the model fetch the quoted post or its thread.
    var id: String?
    var author: String?
    var text: String?
    var textTruncated: Bool?
    var media: [String]?
    var links: [String]?
    var status: String?
  }

  struct Post: Codable, Equatable {
    let id: String
    var author: String?
    var authorName: String?
    var posted: String?
    var text: String?
    var textTruncated: Bool?
    var isReply: Bool?
    var likes: Int?
    var reposts: Int?
    var replies: Int?
    var quotes: Int?
    var media: [String]?
    /// Link URLs, kept apart from media descriptions so result trimming never cuts them.
    var links: [String]?
    var quotedPosts: [Quoted]?
    var notes: [String]?
    var contentStatus: String?
  }

  /// Posts an evidence selection left out of a result, stated so the model does
  /// not mistake a narrowed result for the whole conversation.
  struct Omitted: Encodable, Equatable {
    let count: Int
    let replies: Int
    let note: String

    init(count: Int, replies: Int) {
      self.count = count
      self.replies = replies
      self.note = Self.note(count: count)
    }

    static func note(count: Int) -> String {
      "Only widely shared posts and posts with links are shown for this topic; "
        + "\(count) lower-engagement \(count == 1 ? "post was" : "posts were") left out."
    }
  }

  struct List: Encodable {
    let posts: [Post]
    let coverage: String
    /// Encoded only when posts were left out, so ordinary results keep their shape.
    var omitted: Omitted?
  }

  // MARK: - Shared post inspection

  /// Likes, reposts and quotes. Replies are conversation, not endorsement.
  static func engagement(_ view: AppBskyFeedDefs.PostView) -> Int {
    max(0, view.likeCount ?? 0) + max(0, view.repostCount ?? 0) + max(0, view.quoteCount ?? 0)
  }

  /// Whether the post carries an external link preview, alone or beside media.
  static func hasLinkCard(_ view: AppBskyFeedDefs.PostView) -> Bool {
    switch view.embed {
    case .appBskyEmbedExternalView:
      return true
    case .appBskyEmbedRecordWithMediaView(let embed):
      if case .appBskyEmbedExternalView = embed.media { return true }
      return false
    default:
      return false
    }
  }

  /// Whether the post quotes another record.
  static func quotesRecord(_ view: AppBskyFeedDefs.PostView) -> Bool {
    switch view.embed {
    case .appBskyEmbedRecordView, .appBskyEmbedRecordWithMediaView:
      return true
    default:
      return false
    }
  }

  static func isReply(_ view: AppBskyFeedDefs.PostView) -> Bool {
    view.record.decoded(AppBskyFeedPost.self)?.reply != nil
  }

  /// Per-post coverage the builder adds for every post; it is stated once per result.
  private static let sharedCoverage: Set<String> = [
    "Snapshot of supplied post and available quoted records only; reply parent/root identifiers are not their contents.",
    "Media contains supplied alt text and link previews only. Images, video, audio, captions and linked pages were not inspected."
  ]

  /// JSON for a list of posts with one shared coverage statement.
  static func list(
    _ posts: [AppBskyFeedDefs.PostView],
    refs: AskCatbirdPostRefs? = nil,
    now: Date = Date(),
    sanitizeSensitiveLanguage: Bool = false,
    omitted: Omitted? = nil
  ) -> String {
    let items = posts.map {
      post($0, refs: refs, now: now, sanitizeSensitiveLanguage: sanitizeSensitiveLanguage)
    }
    return CopilotPrompt.sourceJSON(List(posts: items, coverage: coverage, omitted: omitted))
  }

  static func post(
    _ view: AppBskyFeedDefs.PostView,
    textLimit: Int = textLimit,
    refs: AskCatbirdPostRefs? = nil,
    now: Date = Date(),
    sanitizeSensitiveLanguage: Bool = false
  ) -> Post {
    post(
      CopilotPostEvidenceBuilder.build(view),
      view: view,
      textLimit: textLimit,
      refs: refs,
      now: now,
      sanitizeSensitiveLanguage: sanitizeSensitiveLanguage
    )
  }

  /// Posts are named by short id when `refs` is given, otherwise by AT URI.
  static func post(
    _ evidence: CopilotPostEvidence,
    view: AppBskyFeedDefs.PostView,
    textLimit: Int = textLimit,
    refs: AskCatbirdPostRefs? = nil,
    now: Date = Date(),
    sanitizeSensitiveLanguage: Bool = false
  ) -> Post {
    let selected = evidence.selectedPost
    func name(_ uri: String) -> String { refs?.ref(for: uri) ?? uri }
    var result = Post(id: name(selected.uri))
    result.author = selected.authorHandle.map { "@" + $0 }
    result.authorName = selected.authorName.flatMap { $0.isEmpty ? nil : $0 }
    if let body = view.record.decoded(AppBskyFeedPost.self) {
      result.posted = age(of: body.createdAt.date, now: now)
      result.isReply = body.reply == nil ? nil : true
    }
    if let text = selected.text {
      let cleaned = sanitizeSensitiveLanguage
        ? AskCatbirdSearchPostFilter.sanitizeForModelSafety(text)
        : text
      result.text = String(cleaned.prefix(textLimit))
      result.textTruncated = selected.textTruncated || cleaned.count > textLimit ? true : nil
    }
    result.likes = positive(view.likeCount)
    result.reposts = positive(view.repostCount)
    result.replies = positive(view.replyCount)
    result.quotes = positive(view.quoteCount)
    result.media = describe(selected.media, sanitizeSensitiveLanguage: sanitizeSensitiveLanguage)
    result.links = links(selected.media)
    result.notes = notes(selected.coverage + evidence.coverage)
    if selected.contentStatus != .available {
      result.contentStatus = "\(selected.contentStatus.rawValue); do not infer its contents"
    }
    var quoted = evidence.quotedPosts.map {
      quote($0, id: name($0.uri), sanitizeSensitiveLanguage: sanitizeSensitiveLanguage)
    }
    if quoted.isEmpty, let uri = selected.quotedPostURI {
      // An unhydrated quote still names the post, so the model can fetch it.
      quoted = [Quoted(id: name(uri), status: "contents not supplied; fetch it to read")]
    }
    result.quotedPosts = quoted.isEmpty ? nil : quoted
    return result
  }

  /// The post as a JSON object, for callers that add fields such as thread position.
  static func dictionary(_ post: Post) -> [String: Any] {
    guard let data = try? JSONEncoder().encode(post),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return ["id": post.id, "contentStatus": "unavailable; do not infer its contents"]
    }
    return object
  }

  private static func quote(
    _ post: CopilotPostEvidence.Post,
    id: String,
    sanitizeSensitiveLanguage: Bool = false
  ) -> Quoted {
    guard post.contentStatus == .available else {
      return Quoted(id: id, author: post.authorHandle.map { "@" + $0 },
                    status: "\(post.contentStatus.rawValue); contents unknown")
    }
    var quoted = Quoted(id: id, author: post.authorHandle.map { "@" + $0 })
    if let text = post.text {
      let cleaned = sanitizeSensitiveLanguage
        ? AskCatbirdSearchPostFilter.sanitizeForModelSafety(text)
        : text
      quoted.text = String(cleaned.prefix(quotedTextLimit))
      quoted.textTruncated = post.textTruncated || cleaned.count > quotedTextLimit ? true : nil
    }
    quoted.media = describe(post.media, sanitizeSensitiveLanguage: sanitizeSensitiveLanguage)
    quoted.links = links(post.media)
    return quoted
  }

  private static func links(_ media: [CopilotPostEvidence.Media]) -> [String]? {
    let links = media.compactMap { $0.kind == .externalLink ? $0.uri : nil }
    return links.isEmpty ? nil : links
  }

  private static func describe(
    _ media: [CopilotPostEvidence.Media],
    sanitizeSensitiveLanguage: Bool = false
  ) -> [String]? {
    let lines = media.map { item -> String in
      func short(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let value = sanitizeSensitiveLanguage
          ? AskCatbirdSearchPostFilter.sanitizeForModelSafety(raw)
          : raw
        return value.count > mediaTextLimit ? String(value.prefix(mediaTextLimit)) + "…" : value
      }
      switch item.kind {
      case .image: return short(item.altText).map { "image: \($0)" } ?? "image (no description)"
      case .video: return short(item.altText).map { "video: \($0)" } ?? "video (no description)"
      case .externalLink:
        let label = [short(item.title), short(item.description)].compactMap { $0 }.joined(separator: " — ")
        return "link: " + (label.isEmpty ? "untitled" : label)
      }
    }
    return lines.isEmpty ? nil : lines
  }

  private static func notes(_ coverage: [String]) -> [String]? {
    var seen = Set<String>()
    let notes = coverage.filter { !sharedCoverage.contains($0) && seen.insert($0).inserted }
    return notes.isEmpty ? nil : notes
  }

  private static func positive(_ value: Int?) -> Int? {
    guard let value, value > 0 else { return nil }
    return value
  }

  /// A short age such as "5m", "3h", "2d" or an ISO date for older posts.
  static func age(of date: Date, now: Date) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    switch seconds {
    case ..<60: return "just now"
    case ..<3_600: return "\(Int(seconds / 60))m ago"
    case ..<86_400: return "\(Int(seconds / 3_600))h ago"
    case ..<(86_400 * 30): return "\(Int(seconds / 86_400))d ago"
    default:
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withFullDate]
      return formatter.string(from: date)
    }
  }
}

/// Moderation, mute/block, and text-hygiene filtering for raw Bluesky search results
/// before feeding untrusted social posts into Private Cloud Compute or on-device models.
enum AskCatbirdSearchPostFilter {
  /// Non-negated labels that should exclude a search post from model input to prevent
  /// unrequested adult/graphic/abusive content from tripping strict cloud guardrails.
  private static let blockedLabelValues: Set<String> = [
    "porn", "sexual", "nudity", "graphic-media", "nsfw", "gore",
    "self-harm", "intolerant", "rude", "spam", "!hide", "!warn"
  ]

  /// Word-boundary severe profanity patterns masked in untrusted search snippets so heated
  /// political/news commentary does not trip Apple's unconfigurable PCC server guardrail
  /// mid-response while preserving full topical substance.
  private static let severeProfanityPattern =
    #"(?i)\b(?:motherfuck\w*|fuck\w*|bullshit\w*|shitt\w*|shit\b|bitch\w*|asshole\w*|cunt\w*)\b"#

  static func isViewerMutedOrBlocked(_ author: AppBskyActorDefs.ProfileViewBasic) -> Bool {
    guard let viewer = author.viewer else { return false }
    return viewer.muted == true
      || viewer.mutedByList != nil
      || viewer.blocking != nil
      || viewer.blockingByList != nil
      || viewer.blockedBy == true
  }

  static func hasBlockedLabels(_ labels: [ComAtprotoLabelDefs.Label]?) -> Bool {
    guard let labels else { return false }
    for label in labels {
      if label.neg == true { continue }
      if blockedLabelValues.contains(label.val.lowercased()) {
        return true
      }
    }
    return false
  }

  static func hasBlockedModeration(_ post: AppBskyFeedDefs.PostView) -> Bool {
    if hasBlockedLabels(post.labels) || hasBlockedLabels(post.author.labels) {
      return true
    }
    if let feedPost = post.record.decoded(AppBskyFeedPost.self),
       case .comAtprotoLabelDefsSelfLabels(let declared) = feedPost.labels {
      if declared.values.contains(where: { blockedLabelValues.contains($0.val.lowercased()) }) {
        return true
      }
    }
    switch post.embed {
    case .appBskyEmbedRecordView(let view):
      if case .appBskyEmbedRecordViewRecord(let quoted) = view.record,
         hasBlockedLabels(quoted.labels) || hasBlockedLabels(quoted.author.labels) {
        return true
      }
    case .appBskyEmbedRecordWithMediaView(let view):
      if case .appBskyEmbedRecordViewRecord(let quoted) = view.record.record,
         hasBlockedLabels(quoted.labels) || hasBlockedLabels(quoted.author.labels) {
        return true
      }
    default:
      break
    }

    let decision = ModerationPolicy.failClosed.decide(post: post)
    if decision.ui(.contentList).filter
      || decision.ui(.contentView).filter
      || decision.ui(.contentView).blur {
      return true
    }
    return false
  }

  static func isEligibleForSearch(_ post: AppBskyFeedDefs.PostView) -> Bool {
    guard !isViewerMutedOrBlocked(post.author) else { return false }
    guard !hasBlockedModeration(post) else { return false }
    return true
  }

  static func filterVisibleSearchPosts(
    _ posts: [AppBskyFeedDefs.PostView],
    limit: Int
  ) -> (posts: [AppBskyFeedDefs.PostView], filteredCount: Int) {
    var kept: [AppBskyFeedDefs.PostView] = []
    kept.reserveCapacity(min(posts.count, max(0, limit)))
    var filteredCount = 0
    for post in posts {
      if isEligibleForSearch(post) {
        if kept.count < limit {
          kept.append(post)
        }
      } else {
        filteredCount += 1
      }
    }
    return (kept, filteredCount)
  }

  /// Strips spoofing/control characters, collapses excessive whitespace, masks severe raw
  /// profanity that trips PCC guardrails, and optionally bounds length cleanly.
  static func sanitizeForModelSafety(_ text: String, maxLength: Int? = nil) -> String {
    let strippedScalars = text.unicodeScalars.filter { scalar in
      // Strip zero-width & bidirectional override chars and C0/C1 control chars (except \n, \r, \t).
      switch scalar.value {
      case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF:
        return false
      case 0x0000...0x0008, 0x000B...0x000C, 0x000E...0x001F, 0x007F...0x009F:
        return false
      default:
        return true
      }
    }
    var cleaned = String(String.UnicodeScalarView(strippedScalars))
      .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)

    cleaned = cleaned.replacingOccurrences(
      of: severeProfanityPattern,
      with: "[expletive]",
      options: .regularExpression
    )

    if let maxLength, maxLength > 0, cleaned.count > maxLength {
      let idx = cleaned.index(cleaned.startIndex, offsetBy: maxLength)
      cleaned = cleaned[..<idx].trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
    return cleaned
  }
}
