import SwiftUI

// MARK: - Block model

/// Splits an Ask Catbird answer into Markdown blocks. Inline syntax (bold,
/// italics, code, links) is rendered per block by `CopilotReferencePresentation`.
enum AskCatbirdMarkdown {
  enum Block: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullet(indent: Int, text: String)
    case numbered(indent: Int, number: String, text: String)
    case quote(String)
    case code(String)
    case divider
    case entityCard(id: String)
  }

  static let maxRenderedEntityCards = 3

  private final class BlocksBox {
    let value: [Block]
    init(_ value: [Block]) { self.value = value }
  }
  private nonisolated(unsafe) static let cache = NSCache<NSString, BlocksBox>()

  static func blocks(_ text: String) -> [Block] {
    let key = text as NSString
    if let cached = cache.object(forKey: key) { return cached.value }
    let result = parse(text)
    cache.setObject(BlocksBox(result), forKey: key)
    return result
  }

  static func parse(_ text: String) -> [Block] {
    var parser = Parser()
    for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
      parser.consume(String(line))
    }
    return parser.finish()
  }

  /// Line-by-line block parser; each line either extends the open block or starts a new one.
  private struct Parser {
    var blocks: [Block] = []
    var paragraph: [String] = []
    var quote: [String] = []
    var code: [String]?

    mutating func consume(_ line: String) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if code != nil {
        consumeCode(line, trimmed: trimmed)
        return
      }
      if trimmed.hasPrefix("```") {
        flushParagraph(); flushQuote()
        code = []
      } else if trimmed.isEmpty {
        flushParagraph(); flushQuote()
      } else if trimmed.hasPrefix(">") {
        flushParagraph()
        quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
      } else {
        flushQuote()
        consumeText(line, trimmed: trimmed)
      }
    }

    mutating func finish() -> [Block] {
      if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
      code = nil
      flushParagraph(); flushQuote()
      return blocks
    }

    private mutating func consumeCode(_ line: String, trimmed: String) {
      guard trimmed.hasPrefix("```") else {
        code?.append(line)
        return
      }
      blocks.append(.code((code ?? []).joined(separator: "\n")))
      code = nil
    }

    private mutating func consumeText(_ line: String, trimmed: String) {
      if let entityID = AskCatbirdMarkdown.entityCardID(trimmed) {
        flushParagraph()
        blocks.append(.entityCard(id: entityID))
      } else if let block = AskCatbirdMarkdown.heading(trimmed) ?? (AskCatbirdMarkdown.isDivider(trimmed) ? .divider : nil)
        ?? AskCatbirdMarkdown.listItem(line) {
        flushParagraph()
        blocks.append(block)
      } else if paragraph.isEmpty, line.first == " " || line.first == "\t", let last = blocks.last,
                let continued = AskCatbirdMarkdown.continuing(last, with: trimmed) {
        // An indented line directly under a list item continues that item.
        blocks[blocks.count - 1] = continued
      } else {
        paragraph.append(trimmed)
      }
    }

    private mutating func flushParagraph() {
      guard !paragraph.isEmpty else { return }
      blocks.append(.paragraph(paragraph.joined(separator: "\n")))
      paragraph = []
    }

    private mutating func flushQuote() {
      guard !quote.isEmpty else { return }
      blocks.append(.quote(quote.joined(separator: "\n")))
      quote = []
    }
  }

  private static func entityCardID(_ trimmedLine: String) -> String? {
    let prefix = "[[catbird-entity:"
    let suffix = "]]"
    guard trimmedLine.hasPrefix(prefix), trimmedLine.hasSuffix(suffix) else { return nil }
    let idStart = trimmedLine.index(trimmedLine.startIndex, offsetBy: prefix.count)
    let idEnd = trimmedLine.index(trimmedLine.endIndex, offsetBy: -suffix.count)
    guard idStart < idEnd else { return nil }
    let id = String(trimmedLine[idStart..<idEnd])
    guard !id.isEmpty,
          !id.contains("["),
          !id.contains("]"),
          !id.contains(where: \.isWhitespace) else {
      return nil
    }
    return id
  }

  private static func heading(_ line: String) -> Block? {
    let hashes = line.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes) else { return nil }
    let rest = line.dropFirst(hashes)
    guard rest.first == " " else { return nil }
    let text = rest.trimmingCharacters(in: .whitespaces)
      .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
      .trimmingCharacters(in: .whitespaces)
    return text.isEmpty ? nil : .heading(level: hashes, text: text)
  }

  private static func isDivider(_ line: String) -> Bool {
    let compact = line.replacingOccurrences(of: " ", with: "")
    guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
    return compact.allSatisfy { $0 == first }
  }

  private static func listItem(_ line: String) -> Block? {
    let leading = line.prefix { $0 == " " || $0 == "\t" }
    let indent = min(leading.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2, 3)
    let body = line.dropFirst(leading.count)
    if let marker = body.first, "-*+•".contains(marker), body.dropFirst().first == " " {
      let text = body.dropFirst(2).trimmingCharacters(in: .whitespaces)
      return text.isEmpty ? nil : .bullet(indent: indent, text: text)
    }
    let digits = body.prefix { $0.isASCII && $0.isNumber }
    guard (1...3).contains(digits.count) else { return nil }
    let afterDigits = body.dropFirst(digits.count)
    guard let delimiter = afterDigits.first, delimiter == "." || delimiter == ")",
          afterDigits.dropFirst().first == " " else { return nil }
    let text = afterDigits.dropFirst(2).trimmingCharacters(in: .whitespaces)
    return text.isEmpty ? nil : .numbered(indent: indent, number: String(digits), text: text)
  }

  private static func continuing(_ block: Block, with line: String) -> Block? {
    switch block {
    case .bullet(let indent, let text): return .bullet(indent: indent, text: text + "\n" + line)
    case .numbered(let indent, let number, let text): return .numbered(indent: indent, number: number, text: text + "\n" + line)
    default: return nil
    }
  }

  /// Inline Markdown (bold, italics, strikethrough, code, links) with bare web
  /// links detected. Only links whose normalized key appears in `allowedLinkKeys`
  /// (and whose visible label does not disguise a different host or handle) remain
  /// tappable; all other links render as plain text. Unparseable input falls back to plain text.
  static func inline(_ text: String, allowedLinkKeys: Set<String> = []) -> AttributedString {
    guard !text.isEmpty else { return AttributedString() }
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace,
      failurePolicy: .returnPartiallyParsedIfPossible
    )
    guard var attributed = try? AttributedString(markdown: text, options: options) else {
      return ChatTextRenderer.attributedString(for: text)
    }
    // Strip non-web links, blocked internal URLs, unallowlisted destinations, and
    // disguised anchor labels whose visible text looks like a different URL/domain/@handle.
    var strippedLinkRanges: [Range<AttributedString.Index>] = []
    for run in attributed.runs {
      guard let url = run.link else { continue }
      let label = String(attributed[run.range].characters)
      let isPermitted =
        AskCatbirdLinkRouter.isAllowedExternalURL(url)
        && !AskCatbirdLinkRouter.isBlockedInternalURL(url)
        && allowedLinkKeys.contains(AskCatbirdLinkRegistry.key(for: url))
        && !isDisguisedAnchorLabel(label: label, destination: url)
      if !isPermitted {
        attributed[run.range].link = nil
        strippedLinkRanges.append(run.range)
      }
    }
    // Models wrap domains, URLs and @handles in backticks. In code style they read
    // as a different typeface mid-sentence, so they render as ordinary prose.
    var linkLikeCode: [Range<AttributedString.Index>] = []
    for run in attributed.runs {
      guard let intent = run.inlinePresentationIntent, intent.contains(.code),
            isLinkLike(String(attributed[run.range].characters)) else { continue }
      linkLikeCode.append(run.range)
    }
    for range in linkLikeCode {
      let remaining = attributed[range].inlinePresentationIntent?.subtracting(.code)
      attributed[range].inlinePresentationIntent = remaining?.isEmpty == false ? remaining : nil
    }
    let plain = String(attributed.characters)
    let whole = NSRange(plain.startIndex..., in: plain)
    // An @handle opens the profile in Catbird, not the handle's web domain.
    for match in handlePattern?.matches(in: plain, range: whole) ?? [] {
      guard let range = Range(match.range, in: plain),
            let destination = profileURL(forHandle: String(plain[range].dropFirst())) else { continue }
      link(range, to: destination, in: &attributed, plain: plain, blockedRanges: strippedLinkRanges)
    }
    guard let detector = linkDetector else { return attributed }
    for match in detector.matches(in: plain, range: whole) {
      guard let url = match.url,
            AskCatbirdLinkRouter.isAllowedExternalURL(url),
            !AskCatbirdLinkRouter.isBlockedInternalURL(url),
            allowedLinkKeys.contains(AskCatbirdLinkRegistry.key(for: url)),
            let range = Range(match.range, in: plain),
            !isTruncated(plain, range: range),
            range.lowerBound == plain.startIndex || plain[plain.index(before: range.lowerBound)] != "@" else { continue }
      link(range, to: url, in: &attributed, plain: plain, blockedRanges: strippedLinkRanges)
    }
    return attributed
  }

  /// Links a range of the plain text unless part of it is already a link or was stripped.
  private static func link(
    _ range: Range<String.Index>,
    to destination: URL,
    in attributed: inout AttributedString,
    plain: String,
    blockedRanges: [Range<AttributedString.Index>] = []
  ) {
    guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
          let upper = AttributedString.Index(range.upperBound, within: attributed),
          !blockedRanges.contains(where: { $0.overlaps(lower..<upper) }),
          attributed[lower..<upper].runs.allSatisfy({ $0.link == nil }) else { return }
    attributed[lower..<upper].link = destination
  }

  /// Returns true when a Markdown anchor's visible label looks like a URL, domain, or `@handle`
  /// that does not match `destination`'s host or handle (preventing disguised phishing anchors).
  static func isDisguisedAnchorLabel(label: String, destination: URL) -> Bool {
    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }

    // Reject labels that mimic machine identifiers or explicit non-matching schemes.
    let lowered = trimmed.lowercased()
    if lowered.hasPrefix("at://") || lowered.hasPrefix("did:") {
      return true
    }

    // Check @handle mentions inside the visible label.
    let whole = NSRange(trimmed.startIndex..., in: trimmed)
    if let handleMatches = handlePattern?.matches(in: trimmed, range: whole), !handleMatches.isEmpty {
      let destHost = normalizedHost(destination.host)
      guard destHost == "bsky.app" else { return true }
      let segments = destination.path
        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        .split(separator: "/")
        .map { ($0.removingPercentEncoding ?? String($0)).lowercased() }
      let destinationHandle: String?
      if segments.count >= 2 && segments[0] == "profile" {
        destinationHandle = segments[1]
      } else if segments.count >= 3 && (segments[0] == "starter-pack" || segments[0] == "start") {
        destinationHandle = segments[1]
      } else {
        destinationHandle = nil
      }
      for match in handleMatches {
        guard let range = Range(match.range, in: trimmed) else { continue }
        let labelHandle = String(trimmed[range].dropFirst()).lowercased()
        guard let destinationHandle, destinationHandle == labelHandle else {
          return true
        }
      }
    }

    // Check URL or domain-shaped text inside the visible label.
    guard let destHost = normalizedHost(destination.host) else { return true }
    if let detector = linkDetector {
      let matches = detector.matches(in: trimmed, range: whole)
      for match in matches {
        guard let matchedURL = match.url,
              let scheme = matchedURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
          continue
        }
        // Skip email/handle substrings immediately preceded by '@'.
        if let range = Range(match.range, in: trimmed),
           range.lowerBound > trimmed.startIndex,
           trimmed[trimmed.index(before: range.lowerBound)] == "@" {
          continue
        }
        guard let labelHost = normalizedHost(matchedURL.host), labelHost == destHost else {
          return true
        }
      }
    }

    // Also catch truncated or bare domain-shaped labels such as `bsky.app` or `bsky.app/profile/...`
    // (NSDataDetector skips modern bare TLDs like `.app` / `.blue` without a scheme).
    if let bareHost = bareDomainHost(in: trimmed) {
      if bareHost != destHost {
        return true
      }
    }
    if isLinkLike(trimmed), !trimmed.hasPrefix("@") {
      var candidate = trimmed
      for ellipsis in ["...", "…"] where candidate.hasSuffix(ellipsis) {
        candidate.removeLast(ellipsis.count)
      }
      if let detector = linkDetector {
        let candidateRange = NSRange(candidate.startIndex..., in: candidate)
        if let match = detector.matches(in: candidate, range: candidateRange).first,
           let matchedURL = match.url {
          guard let labelHost = normalizedHost(matchedURL.host), labelHost == destHost else {
            return true
          }
        }
      }
    }

    return false
  }

  private static let bareDomainPattern = try? NSRegularExpression(
    pattern: #"^(?:https?://)?([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\.[a-z]{2,24})(?:[:/?#].*)?$"#,
    options: [.caseInsensitive]
  )

  private static func bareDomainHost(in label: String) -> String? {
    var candidate = label.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !candidate.isEmpty, !candidate.contains(where: \.isWhitespace), !candidate.hasPrefix("@") else {
      return nil
    }
    for ellipsis in ["...", "…"] where candidate.hasSuffix(ellipsis) {
      candidate.removeLast(ellipsis.count)
    }
    let range = NSRange(candidate.startIndex..., in: candidate)
    guard let match = bareDomainPattern?.firstMatch(in: candidate, range: range),
          let hostRange = Range(match.range(at: 1), in: candidate) else {
      return nil
    }
    return normalizedHost(String(candidate[hostRange]))
  }

  private static func normalizedHost(_ host: String?) -> String? {
    guard var value = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
          !value.isEmpty else {
      return nil
    }
    while value.hasSuffix(".") { value.removeLast() }
    if value.hasPrefix("www.") {
      let stripped = String(value.dropFirst(4))
      if stripped.contains(".") {
        value = stripped
      }
    }
    return value.isEmpty ? nil : value
  }

  /// Whether inline code holds only a web address, domain or @handle, optionally
  /// cut short with an ellipsis, rather than code.
  static func isLinkLike(_ text: String) -> Bool {
    var candidate = text.trimmingCharacters(in: .whitespaces)
    guard !candidate.isEmpty, !candidate.contains(where: \.isWhitespace) else { return false }
    if candidate.hasPrefix("@") {
      return profileURL(forHandle: String(candidate.dropFirst())) != nil
    }
    for ellipsis in ["...", "…"] where candidate.hasSuffix(ellipsis) {
      candidate.removeLast(ellipsis.count)
    }
    while candidate.hasSuffix("/") { candidate.removeLast() }
    guard !candidate.isEmpty, let detector = linkDetector else { return false }
    let whole = NSRange(candidate.startIndex..., in: candidate)
    return detector.matches(in: candidate, range: whole).contains { match in
      match.range == whole && ["http", "https"].contains(match.url?.scheme?.lowercased() ?? "")
    }
  }

  /// A link that runs into an ellipsis was cut short, so opening it would go to the wrong page.
  private static func isTruncated(_ text: String, range: Range<String.Index>) -> Bool {
    let matched = text[range]
    let rest = text[range.upperBound...]
    return matched.hasSuffix("…") || matched.hasSuffix("...") || rest.hasPrefix("…") || rest.hasPrefix("...")
  }

  /// The Bluesky profile for a handle such as `alice.bsky.social`, or nil when
  /// the text is not a bare handle.
  static func profileURL(forHandle handle: String) -> URL? {
    let lowered = handle.lowercased()
    let labels = lowered.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2,
          labels.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasSuffix("-") }),
          labels.last?.first?.isLetter == true,
          lowered.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "." || $0 == "-" }) else {
      return nil
    }
    return URL(string: "https://bsky.app/profile/\(lowered)")
  }

  /// "@alice.bsky.social" not preceded by a word character, so email addresses don't match.
  private static let handlePattern = try? NSRegularExpression(
    pattern: "(?<![A-Za-z0-9_.@])@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+"
  )

  private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

  /// Removes stray inline `[[catbird-entity:...]]` tokens so internal entity markers
  /// never leak into copied text, VoiceOver, or prose blocks.
  static func stripEntityMarkers(_ text: String) -> String {
    guard text.contains("[[catbird-entity:") else { return text }
    return text.replacingOccurrences(
      of: #"\[\[catbird-entity:[^\]]*\]\]"#,
      with: "",
      options: .regularExpression
    )
  }

  /// A paragraph that is only one to three backticks: what remains when the model wraps a
  /// card ref in code ticks on its own line and the ref is replaced by its card.
  static func isStrayBackticks(_ paragraph: String) -> Bool {
    (1...3).contains(paragraph.count) && paragraph.allSatisfy { $0 == "`" }
  }

  /// Defense-in-depth rendering pass: resolves `.entityCard(id:)` against verified turn entities,
  /// enforces `maxEntityCards` (3), degrades overflow to a Markdown link, and drops unverified tokens.
  static func renderedBlocks(
    from text: String,
    entities: [CopilotEntity],
    maxEntityCards: Int = maxRenderedEntityCards
  ) -> [Block] {
    var byID: [String: CopilotEntity] = [:]
    for entity in entities where byID[entity.id] == nil {
      byID[entity.id] = entity
    }
    var result: [Block] = []
    var renderedIDs = Set<String>()
    var renderedCount = 0
    for block in blocks(text) {
      switch block {
      case .entityCard(let id):
        guard let entity = byID[id] else { continue }
        if renderedIDs.contains(id) {
          continue
        }
        if renderedCount < maxEntityCards {
          result.append(.entityCard(id: id))
          renderedIDs.insert(id)
          renderedCount += 1
        } else {
          result.append(.paragraph("[\(entity.title)](\(entity.id))"))
        }
      case .heading(let level, let content):
        let cleaned = stripEntityMarkers(content).trimmingCharacters(in: .whitespaces)
        if !cleaned.isEmpty { result.append(.heading(level: level, text: cleaned)) }
      case .paragraph(let content):
        let cleaned = stripEntityMarkers(content).trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty, !isStrayBackticks(cleaned) { result.append(.paragraph(cleaned)) }
      case .bullet(let indent, let content):
        let cleaned = stripEntityMarkers(content).trimmingCharacters(in: .whitespaces)
        if !cleaned.isEmpty { result.append(.bullet(indent: indent, text: cleaned)) }
      case .numbered(let indent, let number, let content):
        let cleaned = stripEntityMarkers(content).trimmingCharacters(in: .whitespaces)
        if !cleaned.isEmpty { result.append(.numbered(indent: indent, number: number, text: cleaned)) }
      case .quote(let content):
        let cleaned = stripEntityMarkers(content).trimmingCharacters(in: .whitespaces)
        if !cleaned.isEmpty { result.append(.quote(cleaned)) }
      case .code, .divider:
        result.append(block)
      }
    }
    return result
  }

  /// Returns verified turn entities that were not already rendered inline, capped so
  /// inline + fallback cards never exceed `maxTotalCards` (3). Powers the 4K fallback strip.
  static func fallbackEntities(
    for text: String,
    entities: [CopilotEntity],
    maxTotalCards: Int = maxRenderedEntityCards
  ) -> [CopilotEntity] {
    guard !entities.isEmpty else { return [] }
    let resolved = renderedBlocks(from: text, entities: entities, maxEntityCards: maxTotalCards)
    var inlineIDs = Set<String>()
    for block in resolved {
      if case .entityCard(let id) = block {
        inlineIDs.insert(id)
      }
    }
    let remainingBudget = max(0, maxTotalCards - inlineIDs.count)
    guard remainingBudget > 0 else { return [] }
    var seen = inlineIDs
    var extras: [CopilotEntity] = []
    for entity in entities where seen.insert(entity.id).inserted {
      extras.append(entity)
      if extras.count >= remainingBudget { break }
    }
    return extras
  }

  /// The answer as plain text, for accessibility, copy/share, and history titles.
  static func plainText(_ text: String) -> String {
    blocks(text).map { block -> String in
      switch block {
      case .heading(_, let text), .paragraph(let text), .quote(let text):
        return String(inline(stripEntityMarkers(text)).characters)
          .trimmingCharacters(in: .whitespacesAndNewlines)
      case .bullet(_, let text):
        let cleaned = String(inline(stripEntityMarkers(text)).characters)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "" : "• " + cleaned
      case .numbered(_, let number, let text):
        let cleaned = String(inline(stripEntityMarkers(text)).characters)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "" : number + ". " + cleaned
      case .code(let text):
        return text
      case .divider, .entityCard:
        return ""
      }
    }.filter { !$0.isEmpty }.joined(separator: "\n")
  }
}

// MARK: - View

/// Renders an Ask Catbird answer as Markdown blocks, linking post, profile and
/// web references through `CopilotReferencePresentation` and rendering verified
/// inline entity cards capped at 3 per turn.
struct AskCatbirdMarkdownText<EntityCard: View>: View {
  let text: String
  let sources: [CopilotSource]
  let allowedLinkKeys: Set<String>?
  let entities: [CopilotEntity]
  @ViewBuilder let entityCard: (CopilotEntity) -> EntityCard

  init(
    text: String,
    sources: [CopilotSource],
    allowedLinkKeys: Set<String>? = nil,
    entities: [CopilotEntity] = [],
    @ViewBuilder entityCard: @escaping (CopilotEntity) -> EntityCard
  ) {
    self.text = text
    self.sources = sources
    self.allowedLinkKeys = allowedLinkKeys
    self.entities = entities
    self.entityCard = entityCard
  }

  private var entityLookup: [String: CopilotEntity] {
    var map: [String: CopilotEntity] = [:]
    for entity in entities where map[entity.id] == nil {
      map[entity.id] = entity
    }
    return map
  }

  var body: some View {
    let lookup = entityLookup
    let blocks = AskCatbirdMarkdown.renderedBlocks(from: text, entities: entities)
    VStack(alignment: .leading, spacing: Space.md) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        blockView(block, entityLookup: lookup)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func inline(_ text: String) -> AttributedString {
    CopilotReferencePresentation.render(text, sources: sources, allowedLinkKeys: allowedLinkKeys)
  }

  @ViewBuilder
  private func blockView(
    _ block: AskCatbirdMarkdown.Block,
    entityLookup: [String: CopilotEntity]
  ) -> some View {
    switch block {
    case .entityCard(let id):
      if let entity = entityLookup[id] {
        entityCard(entity)
      }
    case .heading(let level, let text):
      Text(inline(text))
        .appFont((level <= 2 ? AppTextRole.headline : AppTextRole.subheadline).weight(.semibold))
        .padding(.top, Space.xs)
        .accessibilityAddTraits(.isHeader)
        .modifier(AnswerTextModifier())
    case .paragraph(let text):
      Text(inline(text))
        .appFont(AppTextRole.body)
        .lineSpacing(Space.xs)
        .modifier(AnswerTextModifier())
    case .bullet(let indent, let text):
      listRow(marker: indent == 0 ? "•" : "◦", indent: indent, text: text)
    case .numbered(let indent, let number, let text):
      listRow(marker: number + ".", indent: indent, text: text)
    case .quote(let text):
      HStack(alignment: .top, spacing: Space.sm) {
        Capsule()
          .fill(Color.secondary.opacity(0.4))
          .frame(width: 3)
          .accessibilityHidden(true)
        Text(inline(text))
          .appFont(AppTextRole.body)
          .foregroundStyle(.secondary)
          .modifier(AnswerTextModifier())
      }
      .fixedSize(horizontal: false, vertical: true)
    case .code(let text):
      ScrollView(.horizontal, showsIndicators: false) {
        Text(verbatim: text)
          .appFont(AppTextRole.callout.monospaced())
          .textSelection(.enabled)
          .padding(Space.md)
      }
      .background(Color.secondary.opacity(0.1), in: Radius.sm.shape)
    case .divider:
      CatbirdHairline(extent: .fullWidth)
    }
  }

  private func listRow(marker: String, indent: Int, text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      Text(verbatim: marker)
        .appFont(AppTextRole.body)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(inline(text))
        .appFont(AppTextRole.body)
        .lineSpacing(Space.xs)
        .modifier(AnswerTextModifier())
    }
    .padding(.leading, CGFloat(indent) * Space.lg)
  }
}

extension AskCatbirdMarkdownText where EntityCard == EmptyView {
  init(text: String, sources: [CopilotSource], allowedLinkKeys: Set<String>? = nil) {
    self.init(text: text, sources: sources, allowedLinkKeys: allowedLinkKeys, entities: []) { _ in
      EmptyView()
    }
  }
}

private struct AnswerTextModifier: ViewModifier {
  func body(content: Content) -> some View {
    content
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}
