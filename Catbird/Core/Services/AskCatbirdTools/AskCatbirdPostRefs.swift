import Foundation
import os

/// Short names (`p1`, `p2`, …) for the posts one Ask Catbird turn shows the model.
///
/// A post's AT URI costs about 25 tokens, which adds up fast in a small context
/// window. Read results name posts by short id instead; tools resolve ids back to
/// URIs, and ids cited in the answer or kept in stored evidence are expanded so
/// nothing outside the turn ever sees them.
final class AskCatbirdPostRefs: Sendable {
  private struct State {
    var byURI: [String: String] = [:]
    var byRef: [String: String] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The id for a post, assigned on first use and stable for the turn.
  func ref(for uri: String) -> String {
    state.withLock { state in
      if let ref = state.byURI[uri] { return ref }
      let ref = "p\(state.byRef.count + 1)"
      state.byURI[uri] = ref
      state.byRef[ref] = uri
      return ref
    }
  }

  func uri(for ref: String) -> String? {
    state.withLock { $0.byRef[ref.lowercased()] }
  }

  /// The URI an id names, or the input unchanged when it is not a known id.
  func resolve(_ input: String) -> String {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    return uri(for: trimmed) ?? input
  }

  /// Replaces ids used as JSON string values, such as `"id":"p3"`, with their URIs.
  func expandJSON(_ text: String) -> String {
    var result = ""
    var string: String?
    var escaped = false
    for character in text {
      guard var value = string else {
        if character == "\"" { string = "" } else { result.append(character) }
        continue
      }
      if escaped {
        value.append(character)
        escaped = false
      } else if character == "\\" {
        value.append(character)
        escaped = true
      } else if character == "\"" {
        let expanded = Self.isRefShaped(value) ? uri(for: value) ?? value : value
        result += "\"" + expanded + "\""
        string = nil
        continue
      } else {
        value.append(character)
      }
      string = value
    }
    if let value = string { result += "\"" + value }
    return result
  }

  /// Replaces ids cited in answer text, as in `[@alice](p3)` or `(p3)`, with their URIs.
  /// When `registry` is provided, also expands inline Markdown link destinations
  /// such as `[@alice](u1)`, `[feed](f1)`, `[list](l1)`, and `[pack](sp1)`.
  func expandAnswer(
    _ text: String,
    precededBy: Character? = nil,
    registry: AskCatbirdEntityRegistry? = nil
  ) -> String {
    var result = ""
    var previous = precededBy
    var index = text.startIndex
    while index < text.endIndex {
      let character = text[index]
      if character == "p", Self.opensRef(previous) {
        let digitsStart = text.index(after: index)
        let digitsEnd = text[digitsStart...].firstIndex { !($0.isASCII && $0.isNumber) } ?? text.endIndex
        if digitsEnd > digitsStart, Self.closesRef(digitsEnd < text.endIndex ? text[digitsEnd] : nil),
           let uri = uri(for: String(text[index..<digitsEnd])) {
          result += uri
          previous = text[text.index(before: digitsEnd)]
          index = digitsEnd
          continue
        }
      } else if let registry, previous == "(",
                let (refString, afterRef) = Self.parseNonPostEntityRef(in: text, from: index),
                afterRef < text.endIndex, text[afterRef] == ")",
                let uri = registry.uri(forRef: refString) {
        result += uri
        previous = text[text.index(before: afterRef)]
        index = afterRef
        continue
      }
      result.append(character)
      previous = character
      index = text.index(after: index)
    }
    return result
  }

  fileprivate static func parseNonPostEntityRef(in text: String, from start: String.Index) -> (String, String.Index)? {
    let ch = text[start]
    let digitsStart: String.Index
    if ch == "s" {
      let nextIdx = text.index(after: start)
      guard nextIdx < text.endIndex, text[nextIdx] == "p" else { return nil }
      digitsStart = text.index(after: nextIdx)
    } else if ch == "u" || ch == "f" || ch == "l" {
      digitsStart = text.index(after: start)
    } else {
      return nil
    }
    guard digitsStart < text.endIndex else { return nil }
    let digitsEnd = text[digitsStart...].firstIndex { !($0.isASCII && $0.isNumber) } ?? text.endIndex
    guard digitsEnd > digitsStart else { return nil }
    return (String(text[start..<digitsEnd]), digitsEnd)
  }

  static func isRefShaped(_ value: String) -> Bool {
    value.count >= 2 && value.first == "p" && value.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
  }

  static func opensRef(_ character: Character?) -> Bool {
    guard let character else { return true }
    return character.isWhitespace || character == "(" || character == "["
  }

  static func closesRef(_ character: Character?) -> Bool {
    guard let character else { return true }
    return character.isWhitespace || ")].,;:!?".contains(character)
  }
}

/// Expands post & entity refs in a streamed answer without rewriting already-shown text.
///
/// Security invariants:
/// - Strips raw model-authored `[[catbird-entity:...]]` tokens BEFORE ref expansion so
///   untrusted text echoed by the model can never spoof an entity card or bypass the 3-card cap.
/// - Buffers partial `[[...]]` tokens and growing ids (`p1` → `p12`) across chunk boundaries.
/// - Promotes mid-line `[[ref]]` outside list items to `\n\n[[catbird-entity:<id>]]\n\n` and
///   degrades list-item or 4th+ refs cleanly to inline Markdown links `[Title](id)`.
/// - Silently strips unknown/hallucinated `[[u99]]` tokens.
struct AskCatbirdRefStream {
  static let maxInlineEntityCards = 3
  private static let spoofPrefix = "[[catbird-entity:"
  private static let maxSpoofBuffer = 256
  private static let maxRefDirectiveBuffer = 12

  let refs: AskCatbirdPostRefs
  let registry: AskCatbirdEntityRegistry?

  private var consumed = 0
  private var lastConsumed: Character?
  private var lineBuffer = ""
  private var needsBreakAfterEntityBlock = false
  private(set) var emittedEntities: [CopilotEntity] = []
  private var emittedEntityIDs: Set<String> = []

  init(refs: AskCatbirdPostRefs, registry: AskCatbirdEntityRegistry? = nil) {
    self.refs = refs
    self.registry = registry
  }

  /// Compatibility API returning only the text delta.
  mutating func next(_ snapshot: String) -> String {
    nextWithEntities(snapshot).delta
  }

  /// Compatibility API returning only the final text delta.
  mutating func finish(_ snapshot: String) -> String {
    finishWithEntities(snapshot).delta
  }

  /// Processes a new cumulative snapshot, returning newly verified entities (to emit BEFORE
  /// the text delta) alongside the expanded text delta.
  mutating func nextWithEntities(_ snapshot: String) -> (delta: String, newEntities: [CopilotEntity]) {
    process(Array(snapshot), isFinishing: false)
  }

  /// Flushes any held-back tokens once the model stream completes.
  mutating func finishWithEntities(_ snapshot: String) -> (delta: String, newEntities: [CopilotEntity]) {
    process(Array(snapshot), isFinishing: true)
  }

  // MARK: - Streaming Parser

  private mutating func process(
    _ characters: [Character],
    isFinishing: Bool
  ) -> (delta: String, newEntities: [CopilotEntity]) {
    guard characters.count > consumed else { return ("", []) }

    var output = ""
    var newEntities: [CopilotEntity] = []
    var cursor = consumed

    while cursor < characters.count {
      // Handle potential `[[...]]` directive or spoofed `[[catbird-entity:...]]` token.
      if characters[cursor] == "[" {
        if cursor + 1 == characters.count {
          if !isFinishing { break }
          appendPlain(String(characters[cursor]), to: &output)
          cursor += 1
          continue
        }

        if characters[cursor + 1] == "[" {
          // Search for closing `]]` on the same line (up to maxSpoofBuffer).
          let searchLimit = min(characters.count, cursor + Self.maxSpoofBuffer)
          var closeIndex: Int?
          var scan = cursor + 2
          while scan + 1 < searchLimit {
            if characters[scan] == "\n" { break }
            if characters[scan] == "]" && characters[scan + 1] == "]" {
              closeIndex = scan
              break
            }
            scan += 1
          }

          if let close = closeIndex {
            let inner = String(characters[(cursor + 2)..<close])
            let loweredInner = inner.lowercased()
            // 1. Anti-spoofing strip BEFORE ref expansion: raw model-authored entity markers
            //    are always dropped silently and never emit `.entity`.
            if loweredInner.hasPrefix("catbird-entity:") {
              cursor = close + 2
              lastConsumed = "]"
              continue
            }

            // 2. Valid `[[<ref>]]` directive (`pN`, `uN`, `fN`, `lN`, `spN`).
            if AskCatbirdEntityRegistry.isEntityRefShaped(inner) {
              if let entity = registry?.entity(forRef: inner) {
                emitEntityDirective(entity, to: &output, newEntities: &newEntities)
              }
              // Unknown/hallucinated ref (e.g. `[[u99]]`): strip silently.
              cursor = close + 2
              lastConsumed = "]"
              continue
            }

            // Not an entity directive or spoof token — pass through `[[` literally.
            appendPlain("[[", to: &output)
            cursor += 2
            continue
          } else if !isFinishing {
            // Unclosed `[[`: hold back if the trailing slice can still become either a valid
            // `[[ref]]` directive or a spoofed `[[catbird-entity:...]]` marker.
            let tail = String(characters[cursor..<characters.count])
            if Self.couldBeIncompleteDirectiveOrSpoof(tail) {
              break
            }
          } else {
            // Finishing with an unclosed `[[catbird-entity:...` token — strip to end/newline.
            let tail = String(characters[cursor..<characters.count])
            if tail.lowercased().hasPrefix(Self.spoofPrefix) {
              let nextNewline = characters[cursor...].firstIndex(of: "\n") ?? characters.count
              cursor = nextNewline
              continue
            }
          }
        }
      }

      // Advance across ordinary text up to the next `[` or end of buffer.
      var plainEnd = cursor + 1
      while plainEnd < characters.count && characters[plainEnd] != "[" {
        plainEnd += 1
      }

      // If this plain run reaches the end of the snapshot (and we are not finishing),
      // hold back any trailing partial short ref (`p1`, `(u1`, `(sp1`, etc.).
      if !isFinishing && plainEnd == characters.count {
        plainEnd = Self.safePlainBoundary(in: characters, from: cursor, to: plainEnd, hasRegistry: registry != nil)
        if plainEnd == cursor { break }
      }

      let rawSegment = String(characters[cursor..<plainEnd])
      let expanded = refs.expandAnswer(rawSegment, precededBy: lastConsumed, registry: registry)
      appendPlain(expanded, to: &output)
      lastConsumed = characters[plainEnd - 1]
      cursor = plainEnd
    }

    consumed = cursor
    return (output, newEntities)
  }

  private mutating func emitEntityDirective(
    _ entity: CopilotEntity,
    to output: inout String,
    newEntities: inout [CopilotEntity]
  ) {
    let trimmedLine = lineBuffer.trimmingCharacters(in: .whitespaces)
    let isListItem = Self.isMarkdownListItemPrefix(lineBuffer)
    let canEmitCard = !isListItem
      && !emittedEntityIDs.contains(entity.id)
      && emittedEntityIDs.count < Self.maxInlineEntityCards

    if canEmitCard {
      emittedEntityIDs.insert(entity.id)
      emittedEntities.append(entity)
      newEntities.append(entity)

      let marker = "[[catbird-entity:\(entity.id)]]"
      if trimmedLine.isEmpty {
        // Standalone on its own line; if non-newline text follows later on the same line,
        // `needsBreakAfterEntityBlock` inserts `\n\n` before that text.
        if needsBreakAfterEntityBlock {
          output.append("\n")
        }
        output.append(marker)
        lineBuffer = ""
        needsBreakAfterEntityBlock = true
      } else {
        // Mid-line outside a list item: promote cleanly to a standalone block.
        output.append("\n\n\(marker)\n\n")
        lineBuffer = ""
        needsBreakAfterEntityBlock = false
      }
    } else {
      // Degrade cleanly to an inline Markdown link when inside a list, duplicate, or past 3-card cap.
      appendPlain("[\(entity.title)](\(entity.id))", to: &output)
    }
  }

  private mutating func appendPlain(_ text: String, to output: inout String) {
    guard !text.isEmpty else { return }
    if needsBreakAfterEntityBlock {
      if text.first == "\n" {
        needsBreakAfterEntityBlock = false
      } else {
        output.append("\n\n")
        needsBreakAfterEntityBlock = false
        lineBuffer = ""
      }
    }
    output.append(text)
    if let lastNewline = text.lastIndex(of: "\n") {
      lineBuffer = String(text[text.index(after: lastNewline)...])
    } else {
      lineBuffer.append(text)
    }
  }

  private static func isMarkdownListItemPrefix(_ line: String) -> Bool {
    let leadingTrimmed = line.drop { $0 == " " || $0 == "\t" }
    guard !leadingTrimmed.isEmpty else { return false }
    if let first = leadingTrimmed.first, "-*+•".contains(first),
       leadingTrimmed.dropFirst().first == " " {
      return true
    }
    let digits = leadingTrimmed.prefix { $0.isASCII && $0.isNumber }
    guard (1...3).contains(digits.count) else { return false }
    let rest = leadingTrimmed.dropFirst(digits.count)
    guard let delimiter = rest.first, delimiter == "." || delimiter == ")",
          rest.dropFirst().first == " " else { return false }
    return true
  }

  private static func couldBeIncompleteDirectiveOrSpoof(_ tail: String) -> Bool {
    guard !tail.contains("\n") else { return false }
    let lowered = tail.lowercased()
    // Could be a spoofed `[[catbird-entity:...]]` token
    if lowered.count <= spoofPrefix.count, spoofPrefix.hasPrefix(lowered) {
      return true
    }
    if lowered.hasPrefix(spoofPrefix), lowered.count < maxSpoofBuffer {
      return true
    }
    // Could be a valid `[[ref]]` directive (`[[p12]]`, `[[sp1]]`, etc.)
    guard lowered.count <= maxRefDirectiveBuffer, lowered.hasPrefix("[[") else { return false }
    let inner = String(lowered.dropFirst(2))
    let strippedClosing = inner.hasSuffix("]") ? String(inner.dropLast()) : inner
    if strippedClosing.isEmpty { return true }
    if strippedClosing == "s" || strippedClosing == "sp" { return true }
    if strippedClosing.hasPrefix("sp") {
      return strippedClosing.dropFirst(2).allSatisfy { $0.isASCII && $0.isNumber }
    }
    if let first = strippedClosing.first, "pufl".contains(first) {
      return strippedClosing.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }
    return false
  }

  private static func safePlainBoundary(
    in characters: [Character],
    from floor: Int,
    to end: Int,
    hasRegistry: Bool
  ) -> Int {
    var start = end
    while start > floor, characters[start - 1].isASCII, characters[start - 1].isNumber {
      start -= 1
    }
    // Hold back trailing `p` / `p12` opened cleanly.
    if start > floor, characters[start - 1] == "p" {
      let before = start - 1 > 0 ? characters[start - 2] : nil
      if AskCatbirdPostRefs.opensRef(before) {
        return start - 1
      }
      // Hold back `(sp` / `(sp1` when registry is active.
      if hasRegistry, start - 2 >= floor, characters[start - 2] == "s",
         start - 2 > 0, characters[start - 3] == "(" {
        return start - 2
      }
    }
    // Hold back `(u`, `(u1`, `(f`, `(f1`, `(l`, `(l1`, `(s` when registry is active.
    if hasRegistry, start > floor, "ufls".contains(characters[start - 1]),
       start - 1 > 0, characters[start - 2] == "(" {
      return start - 1
    }
    return end
  }
}
