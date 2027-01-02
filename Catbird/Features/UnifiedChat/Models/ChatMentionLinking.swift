import Foundation

/// Finds `@handle` mentions of known conversation members in plain message text and links them to
/// the member's profile. Encrypted messages carry no facets, so the roster is the only authority.
enum ChatMentionLinking {
  /// Lowercased handle to DID.
  typealias Roster = [String: String]

  struct Mention: Equatable, Sendable {
    /// Covers the `@` and the handle.
    let range: Range<String.Index>
    let did: String
  }

  /// A mention is an `@` at the start of the text or after whitespace or an opening bracket,
  /// followed by the handle of someone in `roster`. Email addresses and `@` inside URLs are not
  /// preceded by such a boundary, so they never match.
  nonisolated static func mentions(in text: String, roster: Roster) -> [Mention] {
    guard !roster.isEmpty, text.contains("@") else { return [] }
    var result: [Mention] = []
    var index = text.startIndex
    while let atIndex = text[index...].firstIndex(of: "@") {
      let handleStart = text.index(after: atIndex)
      index = handleStart
      if atIndex > text.startIndex,
        !ChatMentionDetector.isValidTriggerBoundary(text[text.index(before: atIndex)])
      {
        continue
      }
      var end = handleStart
      while end < text.endIndex, isHandleCharacter(text[end]) {
        end = text.index(after: end)
      }
      if end < text.endIndex, continuesToken(text[end]) { continue }
      // A sentence's closing period or dash is not part of the handle.
      while end > handleStart {
        let last = text[text.index(before: end)]
        guard last == "." || last == "-" else { break }
        end = text.index(before: end)
      }
      guard end > handleStart, let did = roster[text[handleStart..<end].lowercased()] else {
        continue
      }
      result.append(Mention(range: atIndex..<end, did: did))
      index = end
    }
    return result
  }

  nonisolated static func profileURL(did: String) -> URL? {
    guard let encoded = did.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
      return nil
    }
    return URL(string: "mention://\(encoded)")
  }

  nonisolated static func isMentionURL(_ url: URL) -> Bool {
    url.scheme == "mention"
  }

  /// Adds a profile link to each mention in `attributed`, which must hold exactly `text`.
  nonisolated static func linking(
    _ attributed: AttributedString,
    text: String,
    roster: Roster
  ) -> AttributedString {
    var result = attributed
    for mention in mentions(in: text, roster: roster) {
      guard let url = profileURL(did: mention.did),
        let range = Range(mention.range, in: result),
        // A longer link around the handle (a domain followed by a path) is left alone.
        !result.runs.contains(where: { run in
          run.link != nil && run.range.overlaps(range)
            && (run.range.lowerBound < range.lowerBound || run.range.upperBound > range.upperBound)
        })
      else {
        continue
      }
      result[range].link = url
      result[range].underlineStyle = nil
      result[range].inlinePresentationIntent = .stronglyEmphasized
    }
    return result
  }

  private nonisolated static func isHandleCharacter(_ character: Character) -> Bool {
    character.isASCII && (character.isLetter || character.isNumber || character == "." || character == "-")
  }

  /// Whether `character` means the handle-like run before it is only part of a longer word.
  private nonisolated static func continuesToken(_ character: Character) -> Bool {
    character == "_" || character == "@" || character.isLetter || character.isNumber
  }
}
