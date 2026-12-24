import Foundation

// MARK: - Mention Candidate

/// A user who can be inserted as an `@handle` mention in a chat composer.
struct ChatMentionCandidate: Identifiable, Equatable, Hashable, Sendable {
  let did: String
  let handle: String
  let displayName: String?
  let avatarURL: URL?
  let isLocalMember: Bool

  var id: String { did.lowercased() }

  init(
    did: String,
    handle: String,
    displayName: String? = nil,
    avatarURL: URL? = nil,
    isLocalMember: Bool
  ) {
    self.did = did
    self.handle = Self.normalizedHandle(handle) ?? handle
    let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.displayName = (trimmedName?.isEmpty == false) ? trimmedName : nil
    self.avatarURL = avatarURL
    self.isLocalMember = isLocalMember
  }

  /// Normalizes a candidate handle by trimming whitespace and stripping a leading `@`.
  /// Returns `nil` when the handle is empty, unresolved (`handle.invalid`), or a raw DID.
  nonisolated static func normalizedHandle(_ raw: String?) -> String? {
    guard let raw else { return nil }
    var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.hasPrefix("@") {
      cleaned.removeFirst()
    }
    guard !cleaned.isEmpty else { return nil }
    let lower = cleaned.lowercased()
    guard lower != "handle.invalid", !lower.hasPrefix("did:") else { return nil }
    return cleaned
  }

  /// Builds a candidate only when `handle` is a valid, non-empty, non-DID handle.
  nonisolated static func validated(
    did: String,
    handle: String?,
    displayName: String? = nil,
    avatarURL: URL? = nil,
    isLocalMember: Bool
  ) -> ChatMentionCandidate? {
    let trimmedDID = did.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty, let cleanHandle = normalizedHandle(handle) else { return nil }
    return ChatMentionCandidate(
      did: trimmedDID,
      handle: cleanHandle,
      displayName: displayName,
      avatarURL: avatarURL,
      isLocalMember: isLocalMember
    )
  }
}

// MARK: - Mention Source (Privacy Boundary)

/// Structurally enforces the privacy boundary between encrypted MLS chats and Bluesky DMs.
///
/// Encrypted chats use `.encryptedLocalOnly`, which carries no network client or remote
/// search hook, making remote typeahead calls impossible by construction.
enum ChatMentionSource: Sendable {
  /// Encrypted MLS chat: 100% local to the active conversation's member roster.
  case encryptedLocalOnly(
    currentUserDID: String?,
    members: @MainActor @Sendable () -> [ChatMentionCandidate]
  )

  /// Bluesky DM: local conversation members first, plus debounced remote typeahead when query >= 1 char.
  case bluesky(
    currentUserDID: String?,
    localMembers: @MainActor @Sendable () -> [ChatMentionCandidate],
    remoteSearch: @MainActor @Sendable (_ query: String) async -> [ChatMentionCandidate],
    onDidSelectCandidate: (@MainActor @Sendable (ChatMentionCandidate) -> Void)? = nil
  )

  var allowsRemoteSearch: Bool {
    switch self {
    case .encryptedLocalOnly:
      return false
    case .bluesky:
      return true
    }
  }
}

// MARK: - Active Mention Query

/// Represents an active `@query` span immediately preceding the text cursor.
struct ChatMentionQuery: Equatable, Sendable {
  /// Substring between `@` and the cursor (empty string on bare `@`).
  let query: String
  /// Start index of the `@` character in the source text.
  let atIndex: String.Index
  /// Cursor index at the end of the active query.
  let cursorIndex: String.Index
  /// UTF-16 range covering `@query` (from `@` inclusive to cursor exclusive).
  let utf16Range: NSRange

  var replacementRange: Range<String.Index> {
    atIndex..<cursorIndex
  }
}

// MARK: - Detector, Ranker & Replacement

/// Pure, cross-platform mention detection, local/remote ranking, and replacement logic.
enum ChatMentionDetector {
  struct SelectionResult: Equatable, Sendable {
    let text: String
    let cursorIndex: String.Index
    let cursorUTF16Offset: Int
  }

  private static let explicitOpeningPunctuation: Set<Character> = [
    "(", "[", "{", "<", "\"", "'",
    "\u{201C}", "\u{2018}", "\u{00AB}", "\u{201E}", "\u{201A}",
    "\u{FF08}", "\u{FF3B}", "\u{FF5B}", "\u{300C}", "\u{300E}", "\u{3010}",
    "\u{00A1}", "\u{00BF}"
  ]

  /// Returns `true` when `character` may legally precede an `@` mention trigger.
  nonisolated static func isValidTriggerBoundary(_ character: Character) -> Bool {
    if character.isWhitespace || character.isNewline {
      return true
    }
    if explicitOpeningPunctuation.contains(character) {
      return true
    }
    if let scalar = character.unicodeScalars.first {
      switch scalar.properties.generalCategory {
      case .openPunctuation, .initialPunctuation:
        return true
      default:
        break
      }
    }
    return false
  }

  /// Detects an active `@query` immediately before `selectedUTF16Range` (UIKit `UITextView`).
  /// Returns `nil` when there is a non-empty text selection or no valid trigger.
  nonisolated static func activeMention(
    in text: String,
    selectedUTF16Range: NSRange
  ) -> ChatMentionQuery? {
    guard selectedUTF16Range.length == 0,
      selectedUTF16Range.location != NSNotFound,
      selectedUTF16Range.location >= 0,
      selectedUTF16Range.location <= text.utf16.count
    else {
      return nil
    }

    let utf16Index = text.utf16.index(text.utf16.startIndex, offsetBy: selectedUTF16Range.location)
    guard let cursorIndex = String.Index(utf16Index, within: text) else {
      return nil
    }
    return activeMention(in: text, cursorIndex: cursorIndex)
  }

  /// Detects an active `@query` immediately before `cursorIndex` (SwiftUI `TextSelection`).
  nonisolated static func activeMention(
    in text: String,
    cursorIndex: String.Index
  ) -> ChatMentionQuery? {
    guard cursorIndex >= text.startIndex, cursorIndex <= text.endIndex else {
      return nil
    }

    var scan = cursorIndex
    while scan > text.startIndex {
      let prev = text.index(before: scan)
      let character = text[prev]

      if character.isWhitespace || character.isNewline {
        return nil
      }

      if character == "@" {
        if prev > text.startIndex {
          let beforeAt = text[text.index(before: prev)]
          guard isValidTriggerBoundary(beforeAt) else {
            return nil
          }
        }
        let queryStart = text.index(after: prev)
        let query = String(text[queryStart..<cursorIndex])
        let utf16Start = text.utf16.distance(
          from: text.utf16.startIndex, to: prev.samePosition(in: text.utf16) ?? text.utf16.startIndex)
        let utf16End = text.utf16.distance(
          from: text.utf16.startIndex, to: cursorIndex.samePosition(in: text.utf16) ?? text.utf16.endIndex)
        return ChatMentionQuery(
          query: query,
          atIndex: prev,
          cursorIndex: cursorIndex,
          utf16Range: NSRange(location: utf16Start, length: max(0, utf16End - utf16Start))
        )
      }

      scan = prev
    }

    return nil
  }

  /// Replaces the active `@query` span up to cursor with `@<handle> `, placing the cursor
  /// immediately after the inserted space while preserving all trailing text.
  nonisolated static func applySelection(
    handle: String,
    to text: String,
    query: ChatMentionQuery
  ) -> SelectionResult {
    let cleanHandle =
      ChatMentionCandidate.normalizedHandle(handle)
      ?? handle.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    let insertion = "@\(cleanHandle) "

    let prefix = text[text.startIndex..<query.atIndex]
    let suffix = text[query.cursorIndex..<text.endIndex]
    let updatedText = String(prefix) + insertion + String(suffix)

    let prefixUTF16Count = prefix.utf16.count
    let cursorUTF16Offset = prefixUTF16Count + insertion.utf16.count
    let utf16Cursor = updatedText.utf16.index(updatedText.utf16.startIndex, offsetBy: cursorUTF16Offset)
    let cursorIndex = String.Index(utf16Cursor, within: updatedText) ?? updatedText.endIndex

    return SelectionResult(
      text: updatedText,
      cursorIndex: cursorIndex,
      cursorUTF16Offset: cursorUTF16Offset
    )
  }

  // MARK: - Filtering, Ranking & Deduplication

  /// Canonical root DID normalization for self-exclusion and deduplication.
  nonisolated static func canonicalRootDID(_ rawDID: String) -> String {
    let trimmed = rawDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let withoutFragment = trimmed.split(separator: "#", maxSplits: 1).first.map(String.init) ?? trimmed
    return withoutFragment.lowercased()
  }

  /// Filters and ranks local conversation members.
  ///
  /// - Excludes self (`excludingDID`) and candidates with empty/invalid/`did:` handles.
  /// - Deduplicates by canonical root DID.
  /// - On bare `@` (`query.isEmpty`), returns all eligible local members sorted by handle.
  /// - Otherwise matches case-insensitively on handle or display name, ranking prefix matches
  ///   ahead of substring matches (handle prefix > display name prefix > handle substring > display name substring).
  nonisolated static func filterAndRankLocal(
    _ candidates: [ChatMentionCandidate],
    query: String,
    excludingDID currentUserDID: String?
  ) -> [ChatMentionCandidate] {
    let selfRoot = currentUserDID.map(canonicalRootDID) ?? ""
    var seenDIDs = Set<String>()
    var eligible: [ChatMentionCandidate] = []
    eligible.reserveCapacity(candidates.count)

    for candidate in candidates {
      let root = canonicalRootDID(candidate.did)
      guard !root.isEmpty,
        root != selfRoot,
        let cleanHandle = ChatMentionCandidate.normalizedHandle(candidate.handle),
        seenDIDs.insert(root).inserted
      else {
        continue
      }
      eligible.append(
        ChatMentionCandidate(
          did: candidate.did,
          handle: cleanHandle,
          displayName: candidate.displayName,
          avatarURL: candidate.avatarURL,
          isLocalMember: true
        )
      )
    }

    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if trimmedQuery.isEmpty {
      return eligible.sorted {
        $0.handle.localizedCaseInsensitiveCompare($1.handle) == .orderedAscending
      }
    }

    let ranked: [(rank: Int, candidate: ChatMentionCandidate)] = eligible.compactMap { candidate in
      matchRank(for: candidate, query: trimmedQuery).map { ($0, candidate) }
    }

    return
      ranked
      .sorted { lhs, rhs in
        if lhs.rank != rhs.rank {
          return lhs.rank < rhs.rank
        }
        return lhs.candidate.handle.localizedCaseInsensitiveCompare(rhs.candidate.handle) == .orderedAscending
      }
      .map(\.candidate)
  }

  private nonisolated static func matchRank(for candidate: ChatMentionCandidate, query: String) -> Int? {
    let handleLower = candidate.handle.lowercased()
    let nameLower = candidate.displayName?.lowercased() ?? ""

    if handleLower.hasPrefix(query) { return 0 }
    if !nameLower.isEmpty, nameLower.hasPrefix(query) { return 1 }
    if handleLower.contains(query) { return 2 }
    if !nameLower.isEmpty, nameLower.contains(query) { return 3 }
    return nil
  }

  /// Merges ranked local conversation members ahead of remote typeahead results,
  /// deduplicating by canonical DID and excluding self and invalid handles.
  nonisolated static func merge(
    local: [ChatMentionCandidate],
    remote: [ChatMentionCandidate],
    excludingDID currentUserDID: String?
  ) -> [ChatMentionCandidate] {
    let selfRoot = currentUserDID.map(canonicalRootDID) ?? ""
    var seenDIDs = Set<String>()
    var merged: [ChatMentionCandidate] = []
    merged.reserveCapacity(local.count + remote.count)

    for candidate in local {
      let root = canonicalRootDID(candidate.did)
      guard !root.isEmpty,
        root != selfRoot,
        let cleanHandle = ChatMentionCandidate.normalizedHandle(candidate.handle),
        seenDIDs.insert(root).inserted
      else {
        continue
      }
      merged.append(
        ChatMentionCandidate(
          did: candidate.did,
          handle: cleanHandle,
          displayName: candidate.displayName,
          avatarURL: candidate.avatarURL,
          isLocalMember: true
        )
      )
    }

    for candidate in remote {
      let root = canonicalRootDID(candidate.did)
      guard !root.isEmpty,
        root != selfRoot,
        let cleanHandle = ChatMentionCandidate.normalizedHandle(candidate.handle),
        seenDIDs.insert(root).inserted
      else {
        continue
      }
      merged.append(
        ChatMentionCandidate(
          did: candidate.did,
          handle: cleanHandle,
          displayName: candidate.displayName,
          avatarURL: candidate.avatarURL,
          isLocalMember: false
        )
      )
    }

    return merged
  }
}
