//
//  PostParser.swift
//  Catbird
//
//  Created by Josh LaCalamito on 8/16/24.
//

import Foundation
import Petrel

struct URLCardResponse: Codable, Identifiable, Hashable, Sendable {
  var id: String { url }
  let error: String
  let likelyType: String
  let url: String
  let title: String
  let description: String
  let image: String
  let associatedRefs: [ComAtprotoRepoStrongRef]?
  let externalView: AppBskyEmbedExternal.View?
  
  /// Original URL detected in the composer text. Card service may canonicalize `url`,
  /// so keep the full user-provided link for embeds and local caching.
  var sourceURL: String? = nil
  
  /// Cached thumbnail blob after upload (not persisted)
  var thumbnailBlob: Blob? = nil

  init(
    error: String, likelyType: String, url: String, title: String,
    description: String, image: String, sourceURL: String? = nil,
    thumbnailBlob: Blob? = nil, associatedRefs: [ComAtprotoRepoStrongRef]? = nil,
    externalView: AppBskyEmbedExternal.View? = nil
  ) {
    self.error = error
    self.likelyType = likelyType
    self.url = url
    self.title = title
    self.description = description
    self.image = image
    self.sourceURL = sourceURL
    self.thumbnailBlob = thumbnailBlob
    self.associatedRefs = associatedRefs
    self.externalView = externalView
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    error = try container.decode(String.self, forKey: .error)
    likelyType = try container.decode(String.self, forKey: .likelyType)
    url = try container.decode(String.self, forKey: .url)
    title = try container.decode(String.self, forKey: .title)
    description = try container.decode(String.self, forKey: .description)
    image = try container.decode(String.self, forKey: .image)

    // Enhanced metadata is optional; a malformed extension must not discard the card.
    associatedRefs = try? container.decodeIfPresent([ComAtprotoRepoStrongRef].self, forKey: .associatedRefs)
    externalView = (try? container.decodeIfPresent(AppBskyEmbedExternal.View.self, forKey: .externalView))
      ?? (try? container.decodeIfPresent(AppBskyEmbedExternal.View.self, forKey: .legacyExternalView))
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(error, forKey: .error)
    try container.encode(likelyType, forKey: .likelyType)
    try container.encode(url, forKey: .url)
    try container.encode(title, forKey: .title)
    try container.encode(description, forKey: .description)
    try container.encode(image, forKey: .image)
    try container.encodeIfPresent(associatedRefs, forKey: .associatedRefs)
    try container.encodeIfPresent(externalView, forKey: .externalView)
  }

  enum CodingKeys: String, CodingKey {
    case error
    case likelyType = "likely_type"
    case url
    case title
    case description
    case image
    case associatedRefs = "associated_refs"
    case externalView = "view"
    case legacyExternalView = "external_view"
    // thumbnailBlob is excluded from coding
  }

  /// URL string to use when preserving the exact user-provided link.
  var resolvedURL: String { sourceURL ?? url }
}

struct PostParser {
  /// Building a data detector is expensive; matching on a shared one is thread-safe.
  private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

  /// Select a complete address detected by the same rules as the preview.
  /// The displayed text can omit a scheme, or be a prefix of another link.
  static func addressRange(_ address: String, in text: String) -> Range<String.Index>? {
    guard let matches = linkDetector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) else {
      return nil
    }
    for match in matches where match.url?.absoluteString == address {
      return Range(match.range, in: text)
    }
    return nil
  }

  /// Pass `detectLanguage: false` when the caller doesn't read `detectedLanguage`; the
  /// composer detects the language itself, once per text pass. Other callers, such as
  /// CreatePostIntent, rely on the default.
  static func parsePostContent(
    _ content: String,
    resolvedProfiles: [String: AppBskyActorDefs.ProfileViewBasic] = [:],
    detectLanguage shouldDetectLanguage: Bool = true
  ) -> (text: String, hashtags: [String], facets: [AppBskyRichtextFacet], urls: [String], detectedLanguage: String?) {
    var hashtags: [String] = []
    var facets: [AppBskyRichtextFacet] = []
    var urls: [String] = []

    let utf8View = content.utf8
    var currentIndex = content.startIndex

    // Tags and mentions only start at the beginning of a word, so URL fragments
    // ("…/wiki/Swift#History") and email-like text don't become facets.
    func startsWord(_ index: String.Index, allowing openers: Set<Character> = []) -> Bool {
      guard index > content.startIndex else { return true }
      let previous = content[content.index(before: index)]
      return previous.isWhitespace || openers.contains(previous)
    }

    while currentIndex < content.endIndex {
      if content[currentIndex] == "#" && startsWord(currentIndex) {
        let hashtagStart = currentIndex
        let tagStart = content.index(after: currentIndex)
        var tagEnd = tagStart

        // A tag runs to the next whitespace, then drops trailing punctuation ("#swift," → "swift").
        while tagEnd < content.endIndex && !content[tagEnd].isWhitespace {
          tagEnd = content.index(after: tagEnd)
        }
        currentIndex = tagEnd
        while tagEnd > tagStart && content[content.index(before: tagEnd)].isPunctuation {
          tagEnd = content.index(before: tagEnd)
        }

        let tag = String(content[tagStart..<tagEnd])
        // Skip empty, number-only ("#1") and over-long tags, matching the official app.
        let hasWordCharacter = tag.contains { !$0.isNumber && !$0.isPunctuation }
        if !tag.isEmpty && tag.count <= 64 && hasWordCharacter {
          hashtags.append(tag)

          let utf8Start = content[..<hashtagStart].utf8.count
          let utf8End = utf8Start + content[hashtagStart..<tagEnd].utf8.count

          let byteSlice = AppBskyRichtextFacet.ByteSlice(byteStart: utf8Start, byteEnd: utf8End)
          let tagFeature = AppBskyRichtextFacet.Tag(tag: tag)
          let facet = AppBskyRichtextFacet(
            index: byteSlice, features: [.appBskyRichtextFacetTag(tagFeature)])

          facets.append(facet)
        }
      } else if content[currentIndex] == "@" && startsWord(currentIndex, allowing: ["(", "\"", "'", "“", "‘"]) {
        let mentionStart = currentIndex
        currentIndex = content.index(after: currentIndex)

        // Parse mention handle - only consume valid handle characters
        // Handles can contain letters, numbers, dots, and hyphens
        // BUT must be terminated by whitespace, punctuation, or end of string
        while currentIndex < content.endIndex {
          let char = content[currentIndex]
          
          // Valid handle characters: alphanumeric, dot, hyphen
          let isValidHandleChar = char.isLetter || char.isNumber || char == "." || char == "-"
          
          // Check if next character would break the mention
          // Whitespace, punctuation (except . and -), or special chars terminate mentions
          if !isValidHandleChar {
            break
          }
          
          currentIndex = content.index(after: currentIndex)
        }

        // A handle never ends in "." or "-": those end the sentence ("Thanks @bob.bsky.social.").
        let firstHandleIndex = content.index(after: mentionStart)
        while currentIndex > firstHandleIndex {
          let last = content[content.index(before: currentIndex)]
          guard last == "." || last == "-" else { break }
          currentIndex = content.index(before: currentIndex)
        }

        let mention = String(content[mentionStart..<currentIndex])
        if mention.count > 1 {  // Ensure it's not just a lone "@"
          let handle = String(mention.dropFirst())
          let utf8Start = content[..<mentionStart].utf8.count
          let utf8End = utf8Start + content[mentionStart..<currentIndex].utf8.count

          let byteSlice = AppBskyRichtextFacet.ByteSlice(byteStart: utf8Start, byteEnd: utf8End)

          if let profile = resolvedProfiles[handle] {
            let mentionFeature = AppBskyRichtextFacet.Mention(did: profile.did)
            let facet = AppBskyRichtextFacet(
              index: byteSlice, features: [.appBskyRichtextFacetMention(mentionFeature)])
            facets.append(facet)
          }
        }
      } else {
        currentIndex = content.index(after: currentIndex)
      }
    }

    // Add URL detection
    if let detector = Self.linkDetector {
      let matches = detector.matches(
        in: content, options: [], range: NSRange(location: 0, length: content.utf16.count))

      for match in matches {
        guard let range = Range(match.range, in: content),
          let matchUrl = match.url?.absoluteString
        else {
          continue
        }

        urls.append(matchUrl)

        // Convert range to UTF-8 byte offsets for facet
        // Calculate UTF-8 byte positions directly to handle multi-byte characters (emoji, etc.)
        let matchStartIndex = range.lowerBound
        let matchEndIndex = range.upperBound

        let utf8Start = content[..<matchStartIndex].utf8.count
        let utf8End = utf8Start + content[matchStartIndex..<matchEndIndex].utf8.count

        let byteSlice = AppBskyRichtextFacet.ByteSlice(byteStart: utf8Start, byteEnd: utf8End)
        // Create link facet only for well-formed URLs with a non-empty scheme
        if let url = URL(string: matchUrl), let scheme = url.scheme, !scheme.isEmpty {
        let safeURI = URI(uriString: matchUrl) 
          let linkFeature = AppBskyRichtextFacet.Link(uri: safeURI)
          let facet = AppBskyRichtextFacet(
            index: byteSlice, features: [.appBskyRichtextFacetLink(linkFeature)])
          facets.append(facet)
        } else {
          // Skip malformed URLs (e.g., "//") to avoid crashes in URI parsing
          continue
        }
      }
    }

    // A tag inside a link would produce overlapping facets; the link wins.
    let linkSlices: [AppBskyRichtextFacet.ByteSlice] = facets.compactMap { facet in
      guard case .appBskyRichtextFacetLink = facet.features.first else { return nil }
      return facet.index
    }
    if !linkSlices.isEmpty {
      facets.removeAll { facet in
        guard case .appBskyRichtextFacetTag = facet.features.first else { return false }
        return linkSlices.contains { $0.byteStart < facet.index.byteEnd && facet.index.byteStart < $0.byteEnd }
      }
    }

    // Detect language
    let detectedLanguage: String?
    if shouldDetectLanguage {
      detectedLanguage = LanguageDetector.shared.detectLanguage(for: content)
    } else {
      detectedLanguage = nil
    }
    return (content, hashtags, facets, urls, detectedLanguage)
  }
}

// MARK: - Links added by hand

extension PostParser {
  /// What the text itself holds beside the links someone added.
  static func parsePostContent(
    _ content: String,
    addedLinks: [AppBskyRichtextFacet],
    resolvedProfiles: [String: AppBskyActorDefs.ProfileViewBasic]
  ) -> (facets: [AppBskyRichtextFacet], urls: [String]) {
    let found = parsePostContent(content, resolvedProfiles: resolvedProfiles, detectLanguage: false)
    var urls = found.urls
    let facets = found.facets.filter { facet in
      guard let added = addedLinks.first(where: { $0.covers(facet) }) else { return true }
      // The card belongs to the whole address, not to its shortened label.
      if case .appBskyRichtextFacetLink(let link) = facet.features.first,
        case .appBskyRichtextFacetLink(let addedLink) = added.features.first,
        let position = urls.firstIndex(of: link.uri.uriString())
      {
        urls[position] = addedLink.uri.uriString()
      }
      return false
    }
    return (facets, urls)
  }
}

extension AppBskyRichtextFacet {
  /// Whether this link, which someone added, takes the place of `found`. Words that were made a link
  /// are that link, not an address, a hashtag or a mention of their own.
  func covers(_ found: AppBskyRichtextFacet) -> Bool {
    guard index.byteStart < found.index.byteEnd, found.index.byteStart < index.byteEnd else { return false }
    // The editor reads a mention back as an added link. After an edit it may name someone else.
    if case .appBskyRichtextFacetMention = features.first, case .appBskyRichtextFacetMention = found.features.first {
      return self == found
    }
    return true
  }
}

class URLCardService {
  /// Returns `true` when `url` is an encrypted MLS group invite link or route.
  static func isEncryptedInviteURL(_ url: URL) -> Bool {
    if ExternalURLIntent.parseEncryptedGroupJoinFragment(from: url) != nil {
      return true
    }

    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
      return false
    }

    let scheme = (components.scheme ?? "").lowercased()
    let host = (components.host ?? "").lowercased()
    let trimmedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()

    if scheme == "https" || scheme == "http" {
      return ExternalURLIntent.encryptedInviteAllowedHTTPSHosts.contains(host)
        && (trimmedPath == "join" || trimmedPath.hasPrefix("join/"))
    }

    if scheme == "blue.catbird" {
      return host == "join"
    }

    return false
  }

  /// Returns `true` when `urlString` parses to an encrypted MLS invite URL or route.
  static func isEncryptedInviteURL(_ urlString: String) -> Bool {
    guard let url = URL(string: urlString) else { return false }
    return isEncryptedInviteURL(url)
  }

  /// Builds the sanitized `cardyb.bsky.app` extract request URL for `urlString`.
  ///
  /// Rejects non-HTTP(S) schemes and encrypted MLS invite links, strips any `#fragment`,
  /// and encodes query characters including `&`, `=`, and `+`.
  static func makeExtractRequestURL(for urlString: String) -> URL? {
    guard let url = URL(string: urlString),
          var targetComponents = URLComponents(url: url, resolvingAgainstBaseURL: true),
          let scheme = targetComponents.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = targetComponents.host,
          !host.isEmpty,
          !isEncryptedInviteURL(url)
    else {
      return nil
    }

    targetComponents.fragment = nil
    guard let sanitizedTargetURL = targetComponents.url?.absoluteString else {
      return nil
    }

    var requestComponents = URLComponents()
    requestComponents.scheme = "https"
    requestComponents.host = "cardyb.bsky.app"
    requestComponents.path = "/v1/extract"
    requestComponents.queryItems = [URLQueryItem(name: "url", value: sanitizedTargetURL)]

    if let encodedQuery = requestComponents.percentEncodedQuery,
       encodedQuery.hasPrefix("url=")
    {
      let encodedValue = String(encodedQuery.dropFirst(4))
        .replacingOccurrences(of: "+", with: "%2B")
        .replacingOccurrences(of: "=", with: "%3D")
      requestComponents.percentEncodedQuery = "url=\(encodedValue)"
    }

    return requestComponents.url
  }

  static func fetchURLCard(for url: String) async throws -> URLCardResponse {
    guard let requestURL = makeExtractRequestURL(for: url) else {
      throw URLError(.badURL)
    }

    // Create a URL request with custom headers
    var request = URLRequest(url: requestURL)
    request.setValue("blue.catbird/1.0 (iOS; Swift)", forHTTPHeaderField: "User-Agent")

    // Use the request with URLSession instead of just the URL
    let (data, response) = try await URLSession.shared.data(for: request)

    guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }

    return try JSONDecoder().decode(URLCardResponse.self, from: data)
  }
}
