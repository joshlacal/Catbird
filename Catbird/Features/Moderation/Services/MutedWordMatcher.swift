import Foundation
import Petrel

/// Complete muted-word rules, evaluated against each known post's own author.
enum MutedWordMatcher {
  private static let hashCharacterSet = CharacterSet(charactersIn: "#")

  /// Precompiled muted-word matcher built once per settings snapshot.
  /// Pre-trims needles, pre-folds text for case/diacritic insensitivity,
  /// indexes tag needles in a Set for O(1) matching, pre-filters expired rules,
  /// and compiles every content needle into one Aho-Corasick automaton over
  /// UTF-16 code units, so a post is scanned once regardless of rule count.
  struct Compiled: Sendable, Equatable {
    let tagNeedlesAll: Set<String>
    let tagNeedlesUnfollowedOnly: Set<String>
    let contentNeedlesAll: [String]
    let contentNeedlesUnfollowedOnly: [String]
    let fingerprint: UInt64
    /// Derived from the content needles; excluded from equality.
    private let automaton: ContentAutomaton

    static let empty = Compiled(words: [])

    var isEmpty: Bool {
      tagNeedlesAll.isEmpty && tagNeedlesUnfollowedOnly.isEmpty
        && contentNeedlesAll.isEmpty && contentNeedlesUnfollowedOnly.isEmpty
    }

    static func == (lhs: Compiled, rhs: Compiled) -> Bool {
      lhs.fingerprint == rhs.fingerprint
        && lhs.tagNeedlesAll == rhs.tagNeedlesAll
        && lhs.tagNeedlesUnfollowedOnly == rhs.tagNeedlesUnfollowedOnly
        && lhs.contentNeedlesAll == rhs.contentNeedlesAll
        && lhs.contentNeedlesUnfollowedOnly == rhs.contentNeedlesUnfollowedOnly
    }

    init(words: [MutedWord], now: Date = Date()) {
      var tagAll = Set<String>()
      var tagUnfollowed = Set<String>()
      var contentAll: [String] = []
      var contentUnfollowed: [String] = []

      for word in words {
        if let expiresAt = word.expiresAt, expiresAt <= now {
          continue
        }
        let needle = word.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { continue }

        let targetsContent = word.targets.contains("content")
        let targetsTag = word.targets.contains("tag")
        guard targetsContent || targetsTag else { continue }

        let excludeFollowing = (word.actorTarget == "exclude-following")

        let tagNeedle = needle.trimmingCharacters(in: MutedWordMatcher.hashCharacterSet)
        if !tagNeedle.isEmpty {
          let normalizedTag = MutedWordMatcher.fold(tagNeedle)
          if !normalizedTag.isEmpty {
            if excludeFollowing {
              tagUnfollowed.insert(normalizedTag)
            } else {
              tagAll.insert(normalizedTag)
            }
          }
        }

        if targetsContent {
          let foldedNeedle = MutedWordMatcher.fold(needle)
          if !foldedNeedle.isEmpty {
            if excludeFollowing {
              contentUnfollowed.append(foldedNeedle)
            } else {
              contentAll.append(foldedNeedle)
            }
          }
        }
      }

      self.tagNeedlesAll = tagAll
      self.tagNeedlesUnfollowedOnly = tagUnfollowed
      self.contentNeedlesAll = contentAll
      self.contentNeedlesUnfollowedOnly = contentUnfollowed
      self.automaton = ContentAutomaton(all: contentAll, unfollowedOnly: contentUnfollowed)
      self.fingerprint = Self.computeFingerprint(
        tagAll: tagAll,
        tagUnfollowed: tagUnfollowed,
        contentAll: contentAll,
        contentUnfollowed: contentUnfollowed
      )
    }

    private static func computeFingerprint(
      tagAll: Set<String>,
      tagUnfollowed: Set<String>,
      contentAll: [String],
      contentUnfollowed: [String]
    ) -> UInt64 {
      var h: UInt64 = 0xcbf2_9ce4_8422_2325
      @inline(__always) func mix(_ s: String, salt: UInt64) -> UInt64 {
        var v = salt
        for b in s.utf8 {
          v ^= UInt64(b)
          v &*= 0x0000_0100_0000_01b3
        }
        v ^= v >> 33
        v &*= 0xff51_afd7_ed55_8ccd
        return v ^ (v >> 33)
      }
      var tagAllSum: UInt64 = 0
      for t in tagAll { tagAllSum &+= mix(t, salt: 0x1111_2222_3333_4444) }
      var tagUnfSum: UInt64 = 0
      for t in tagUnfollowed { tagUnfSum &+= mix(t, salt: 0x5555_6666_7777_8888) }
      h ^= tagAllSum
      h &*= 0x0000_0100_0000_01b3
      h ^= tagUnfSum
      h &*= 0x0000_0100_0000_01b3
      for c in contentAll {
        h ^= mix(c, salt: 0x9999_aaaa_bbbb_cccc)
        h &*= 0x0000_0100_0000_01b3
      }
      for c in contentUnfollowed {
        h ^= mix(c, salt: 0xdddd_eeee_ffff_0001)
        h &*= 0x0000_0100_0000_01b3
      }
      return h
    }

    func matches(feedPost: AppBskyFeedDefs.FeedViewPost) -> Bool {
      guard !isEmpty else { return false }
      if matches(post: feedPost.post) { return true }
      if case .appBskyFeedDefsPostView(let parent) = feedPost.reply?.parent {
        return matches(post: parent)
      }
      return false
    }

    func matches(post: AppBskyFeedDefs.PostView) -> Bool {
      guard !isEmpty else { return false }
      guard case .knownType(let value) = post.record, let record = value as? AppBskyFeedPost else { return false }
      let authorIsFollowed = post.author.viewer?.following != nil

      // Tags are only inspected when a tag rule can apply to this author, without allocating intermediate arrays/sets.
      if hasTagRules(authorIsFollowed: authorIsFollowed) {
        if let recordTags = record.tags {
          for rawTag in recordTags where matchesSingleTag(rawTag, authorIsFollowed: authorIsFollowed) {
            return true
          }
        }
        if let facets = record.facets {
          for facet in facets {
            for feature in facet.features {
              if case .appBskyRichtextFacetTag(let tag) = feature,
                 matchesSingleTag(tag.tag, authorIsFollowed: authorIsFollowed) {
                return true
              }
            }
          }
        }
      }

      if hasContentRules(authorIsFollowed: authorIsFollowed) {
        if !record.text.isEmpty && automaton.matches(unfolded: record.text, authorIsFollowed: authorIsFollowed) {
          return true
        }
        let alt = MutedWordMatcher.altText(post)
        if !alt.isEmpty && automaton.matches(unfolded: alt, authorIsFollowed: authorIsFollowed) {
          return true
        }
      }

      return false
    }

    func matches(text: String, tags: [String], altText: String, authorIsFollowed: Bool) -> Bool {
      guard !isEmpty else { return false }
      if !tags.isEmpty && hasTagRules(authorIsFollowed: authorIsFollowed) {
        for rawTag in tags where matchesSingleTag(rawTag, authorIsFollowed: authorIsFollowed) {
          return true
        }
      }
      if hasContentRules(authorIsFollowed: authorIsFollowed) {
        if !text.isEmpty && automaton.matches(unfolded: text, authorIsFollowed: authorIsFollowed) {
          return true
        }
        if !altText.isEmpty && automaton.matches(unfolded: altText, authorIsFollowed: authorIsFollowed) {
          return true
        }
      }
      return false
    }

    @inline(__always)
    private func hasContentRules(authorIsFollowed: Bool) -> Bool {
      !contentNeedlesAll.isEmpty || (!authorIsFollowed && !contentNeedlesUnfollowedOnly.isEmpty)
    }

    @inline(__always)
    private func hasTagRules(authorIsFollowed: Bool) -> Bool {
      !tagNeedlesAll.isEmpty || (!authorIsFollowed && !tagNeedlesUnfollowedOnly.isEmpty)
    }

    private func matchesSingleTag(_ tag: String, authorIsFollowed: Bool) -> Bool {
      let trimmed = tag.trimmingCharacters(in: MutedWordMatcher.hashCharacterSet)
      guard !trimmed.isEmpty else { return false }
      let normalized = MutedWordMatcher.fold(trimmed)
      guard !normalized.isEmpty else { return false }
      if tagNeedlesAll.contains(normalized) { return true }
      if !authorIsFollowed && tagNeedlesUnfollowedOnly.contains(normalized) { return true }
      return false
    }
  }

  // MARK: - Folding

  /// Case- and diacritic-insensitive folding. Pure-ASCII text folds to its
  /// ASCII lowercase form, so it skips the Foundation round trip.
  static func fold(_ text: String) -> String {
    if let lowered = asciiLowercased(text) { return lowered }
    return text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
  }

  /// The ASCII-lowercased text, or `nil` when the text is not pure ASCII.
  static func asciiLowercased(_ text: String) -> String? {
    var hasUpper = false
    for byte in text.utf8 {
      if byte >= 0x80 { return nil }
      if byte >= 0x41 && byte <= 0x5A { hasUpper = true }
    }
    guard hasUpper else { return text }
    return String(decoding: text.utf8.map { ($0 >= 0x41 && $0 <= 0x5A) ? $0 | 0x20 : $0 }, as: UTF8.self)
  }

  // MARK: - Aho-Corasick automaton

  /// Every content needle compiled into one automaton over UTF-16 code units.
  /// `.literal` NSString search compares UTF-16 code units exactly, so a code
  /// unit automaton preserves the old `range(of:options: .literal)` semantics,
  /// including matches inside grapheme clusters (👍 inside 👍🏽).
  struct ContentAutomaton: Sendable {
    private static let asciiWidth = 128
    private static let flagAll: UInt8 = 1
    private static let flagUnfollowed: UInt8 = 2

    /// Fully resolved ASCII transitions: `ascii[state * 128 + unit]`.
    private let ascii: [Int32]
    /// Unresolved non-ASCII goto edges per state (empty when none).
    private let nonASCII: [[UInt16: Int32]]
    private let fail: [Int32]
    /// Output flags per state, propagated through failure links.
    private let flags: [UInt8]
    private let hasNonASCII: Bool
    let isEmpty: Bool

    init(all: [String], unfollowedOnly: [String]) {
      var gotoASCII: [[Int32]] = [Array(repeating: -1, count: Self.asciiWidth)]
      var gotoNonASCII: [[UInt16: Int32]] = [[:]]
      var outputs: [UInt8] = [0]
      var sawNonASCII = false

      func insert(_ needle: String, flag: UInt8) {
        var state = 0
        for unit in needle.utf16 {
          if unit < 0x80 {
            let next = gotoASCII[state][Int(unit)]
            if next >= 0 {
              state = Int(next)
            } else {
              gotoASCII.append(Array(repeating: -1, count: Self.asciiWidth))
              gotoNonASCII.append([:])
              outputs.append(0)
              let created = gotoASCII.count - 1
              gotoASCII[state][Int(unit)] = Int32(created)
              state = created
            }
          } else {
            sawNonASCII = true
            if let next = gotoNonASCII[state][unit] {
              state = Int(next)
            } else {
              gotoASCII.append(Array(repeating: -1, count: Self.asciiWidth))
              gotoNonASCII.append([:])
              outputs.append(0)
              let created = gotoASCII.count - 1
              gotoNonASCII[state][unit] = Int32(created)
              state = created
            }
          }
        }
        if state != 0 { outputs[state] |= flag }
      }

      for needle in all { insert(needle, flag: Self.flagAll) }
      for needle in unfollowedOnly { insert(needle, flag: Self.flagUnfollowed) }

      let stateCount = gotoASCII.count
      var failLinks = Array(repeating: Int32(0), count: stateCount)
      var resolved = Array(repeating: Int32(0), count: stateCount * Self.asciiWidth)
      var queue: [Int] = []
      queue.reserveCapacity(stateCount)

      // Root: missing ASCII edges loop back to the root.
      for unit in 0..<Self.asciiWidth {
        let child = gotoASCII[0][unit]
        if child >= 0 {
          resolved[unit] = child
          failLinks[Int(child)] = 0
          queue.append(Int(child))
        } else {
          resolved[unit] = 0
        }
      }
      for (_, child) in gotoNonASCII[0] {
        failLinks[Int(child)] = 0
        queue.append(Int(child))
      }

      var head = 0
      while head < queue.count {
        let state = queue[head]
        head += 1
        let failState = Int(failLinks[state])
        outputs[state] |= outputs[failState]
        let base = state * Self.asciiWidth
        let failBase = failState * Self.asciiWidth
        for unit in 0..<Self.asciiWidth {
          let child = gotoASCII[state][unit]
          if child >= 0 {
            failLinks[Int(child)] = resolved[failBase + unit]
            resolved[base + unit] = child
            queue.append(Int(child))
          } else {
            resolved[base + unit] = resolved[failBase + unit]
          }
        }
        for (unit, child) in gotoNonASCII[state] {
          var probe = failState
          var target: Int32 = 0
          while true {
            if let next = gotoNonASCII[probe][unit], Int(next) != Int(child) {
              target = next
              break
            }
            if probe == 0 { break }
            probe = Int(failLinks[probe])
          }
          failLinks[Int(child)] = target
          queue.append(Int(child))
        }
      }

      self.ascii = resolved
      self.nonASCII = gotoNonASCII
      self.fail = failLinks
      self.flags = outputs
      self.hasNonASCII = sawNonASCII
      self.isEmpty = stateCount == 1
    }

    /// Folds `text` the way needles were folded, then scans it once.
    func matches(unfolded text: String, authorIsFollowed: Bool) -> Bool {
      guard !isEmpty else { return false }
      let requiredMask: UInt8 = authorIsFollowed ? Self.flagAll : (Self.flagAll | Self.flagUnfollowed)

      if let fastMatch = asciiScanIfPureASCII(text, requiredMask: requiredMask) {
        return fastMatch
      }
      let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      return matches(folded: folded, requiredMask: requiredMask)
    }

    @inline(__always)
    private func asciiScanIfPureASCII(_ text: String, requiredMask: UInt8) -> Bool? {
      if let contiguousResult = text.utf8.withContiguousStorageIfAvailable({ buffer -> Bool? in
        for byte in buffer where byte >= 0x80 {
          return nil
        }
        return ascii.withUnsafeBufferPointer { asciiBuf in
          flags.withUnsafeBufferPointer { flagsBuf in
            var state = 0
            for byte in buffer {
              let unit = (byte >= 0x41 && byte <= 0x5A) ? Int(byte | 0x20) : Int(byte)
              state = Int(asciiBuf[state &* Self.asciiWidth &+ unit])
              if (flagsBuf[state] & requiredMask) != 0 {
                return true
              }
            }
            return false
          }
        }
      }) {
        return contiguousResult
      }

      for byte in text.utf8 where byte >= 0x80 {
        return nil
      }
      var state = 0
      for byte in text.utf8 {
        let unit = (byte >= 0x41 && byte <= 0x5A) ? Int(byte | 0x20) : Int(byte)
        state = Int(ascii[state &* Self.asciiWidth &+ unit])
        if (flags[state] & requiredMask) != 0 { return true }
      }
      return false
    }

    /// Scans already-folded text.
    private func matches(folded text: String, requiredMask: UInt8) -> Bool {
      guard !isEmpty else { return false }
      var state = 0
      for unit in text.utf16 {
        if unit < 0x80 {
          state = Int(ascii[state &* Self.asciiWidth &+ Int(unit)])
        } else if !hasNonASCII {
          state = 0
        } else {
          var probe = state
          while true {
            if let next = nonASCII[probe][unit] {
              state = Int(next)
              break
            }
            if probe == 0 {
              state = 0
              break
            }
            probe = Int(fail[probe])
          }
        }
        if (flags[state] & requiredMask) != 0 { return true }
      }
      return false
    }
  }

  static func matches(feedPost: AppBskyFeedDefs.FeedViewPost, words: [MutedWord], now: Date = Date()) -> Bool {
    guard !words.isEmpty else { return false }
    let compiled = Compiled(words: words, now: now)
    return compiled.matches(feedPost: feedPost)
  }

  static func matches(post: AppBskyFeedDefs.PostView, words: [MutedWord], now: Date = Date()) -> Bool {
    guard !words.isEmpty else { return false }
    let compiled = Compiled(words: words, now: now)
    return compiled.matches(post: post)
  }

  static func matches(
    text: String, tags: [String], altText: String, authorIsFollowed: Bool,
    words: [MutedWord], now: Date = Date()
  ) -> Bool {
    guard !words.isEmpty else { return false }
    let compiled = Compiled(words: words, now: now)
    return compiled.matches(text: text, tags: tags, altText: altText, authorIsFollowed: authorIsFollowed)
  }

  private static func altText(_ post: AppBskyFeedDefs.PostView) -> String {
    switch post.embed {
    case .appBskyEmbedImagesView(let images):
      if images.images.count == 1 { return images.images[0].alt }
      guard images.images.contains(where: { !$0.alt.isEmpty }) else { return "" }
      return images.images.map(\.alt).joined(separator: " ")
    case .appBskyEmbedGalleryView(let gallery):
      var parts: [String] = []
      for item in gallery.items {
        if case .appBskyEmbedGalleryViewImage(let image) = item, !image.alt.isEmpty {
          parts.append(image.alt)
        }
      }
      return parts.isEmpty ? "" : parts.joined(separator: " ")
    case .appBskyEmbedVideoView(let video):
      return video.alt ?? ""
    case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
      // Only this post's attached media; the quoted record is outside mute scope.
      switch recordWithMedia.media {
      case .appBskyEmbedImagesView(let images):
        if images.images.count == 1 { return images.images[0].alt }
        guard images.images.contains(where: { !$0.alt.isEmpty }) else { return "" }
        return images.images.map(\.alt).joined(separator: " ")
      case .appBskyEmbedGalleryView(let gallery):
        var parts: [String] = []
        for item in gallery.items {
          if case .appBskyEmbedGalleryViewImage(let image) = item, !image.alt.isEmpty {
            parts.append(image.alt)
          }
        }
        return parts.isEmpty ? "" : parts.joined(separator: " ")
      case .appBskyEmbedVideoView(let video):
        return video.alt ?? ""
      default:
        return ""
      }
    default:
      return ""
    }
  }
}
