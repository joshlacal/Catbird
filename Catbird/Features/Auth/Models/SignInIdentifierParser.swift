import Foundation

/// Parsed classification of the raw text entered in the sign-in identifier field.
enum SignInIdentifierResult: Equatable, Sendable {
  /// The field is empty (or contains only whitespace / a lone `@`).
  case empty
  /// A normalized AT Protocol handle (lowercased, single leading `@` removed) or DID.
  case handle(String)
  /// A single-label username without a domain (e.g. `alice` or `@alice`), with a
  /// one-tap suggestion to append `.bsky.social`.
  case bareUsername(username: String, suggestedHandle: String)
  /// An email address (`local@domain.tld`). Internal `@` characters are never stripped.
  case email(String)
  /// Input that is neither a valid handle, DID, bare username, nor email address.
  case invalid(String)
}

/// Pure, deterministic parser for sign-in handles, bare usernames, email addresses,
/// and custom PDS URLs.
enum SignInIdentifierParser: Sendable {
  private static let defaultBlueskyDomain = "bsky.social"
  private static let maxHandleLength = 253
  private static let maxLabelLength = 63

  /// Parses raw sign-in input:
  /// - Trims surrounding whitespace and newlines.
  /// - Strips at most a single leading `@`.
  /// - Never strips internal `@` characters.
  /// - Detects email addresses (`local@domain.tld`) before any network call.
  /// - Detects bare usernames without a dot and suggests `<username>.bsky.social`.
  static func parse(_ rawInput: String) -> SignInIdentifierResult {
    let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .empty }

    let withoutLeadingAt = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
    guard !withoutLeadingAt.isEmpty else { return .empty }

    // Never strip internal `@` characters; classify email addresses before handle parsing.
    if withoutLeadingAt.contains("@") {
      if isEmailAddress(withoutLeadingAt) {
        return .email(withoutLeadingAt)
      }
      return .invalid(withoutLeadingAt)
    }

    // Reject internal whitespace.
    if withoutLeadingAt.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
      return .invalid(withoutLeadingAt)
    }

    // Accept valid DIDs (e.g. did:plc:... or did:web:...) as-is.
    if withoutLeadingAt.hasPrefix("did:") {
      return isValidDID(withoutLeadingAt) ? .handle(withoutLeadingAt) : .invalid(withoutLeadingAt)
    }

    // Reject URL schemes or paths in the handle field.
    if withoutLeadingAt.contains(":") || withoutLeadingAt.contains("/") {
      return .invalid(withoutLeadingAt)
    }

    let lowercased = withoutLeadingAt.lowercased()

    // Bare username without a dot (e.g. `alice` or `@alice`).
    if !lowercased.contains(".") {
      guard isValidHandleLabel(lowercased) else {
        return .invalid(withoutLeadingAt)
      }
      return .bareUsername(
        username: lowercased,
        suggestedHandle: "\(lowercased).\(defaultBlueskyDomain)"
      )
    }

    // Full domain handle.
    guard isValidFullHandle(lowercased) else {
      return .invalid(withoutLeadingAt)
    }
    return .handle(lowercased)
  }

  /// Parses and validates a custom PDS URL entered by the user.
  /// Accepts full `https://` URLs (and `http://` for local loopback hosts) as well as
  /// bare hostnames like `pds.example.com` (normalized to `https://pds.example.com`).
  static func parsePDSURL(_ rawInput: String) -> URL? {
    let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
    guard !trimmed.contains("@") else { return nil }

    let candidateString: String
    if trimmed.contains("://") {
      candidateString = trimmed
    } else {
      candidateString = "https://\(trimmed)"
    }

    guard let components = URLComponents(string: candidateString),
          let scheme = components.scheme?.lowercased(),
          let host = components.host?.lowercased(),
          !host.isEmpty else {
      return nil
    }

    let isLocalhost = host == "localhost" || host == "127.0.0.1"
    guard scheme == "https" || (scheme == "http" && isLocalhost) else {
      return nil
    }

    if !isLocalhost {
      guard isValidFullHandle(host) else { return nil }
    }

    return components.url
  }

  // MARK: - Private Helpers

  private static func isEmailAddress(_ candidate: String) -> Bool {
    guard candidate.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
      return false
    }
    let parts = candidate.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return false }

    let localPart = parts[0]
    let domainPart = String(parts[1]).lowercased()
    guard !localPart.isEmpty, !domainPart.isEmpty else { return false }

    return isValidFullHandle(domainPart)
  }

  private static func isValidDID(_ candidate: String) -> Bool {
    let segments = candidate.split(separator: ":", omittingEmptySubsequences: false)
    guard segments.count >= 3, segments[0] == "did" else { return false }
    let method = segments[1]
    let identifier = segments[2...].joined(separator: ":")
    guard !method.isEmpty, !identifier.isEmpty else { return false }
    return method.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) }
  }

  private static func isValidFullHandle(_ candidate: String) -> Bool {
    guard candidate.count <= maxHandleLength else { return false }
    let labels = candidate.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2 else { return false }

    for label in labels {
      guard isValidHandleLabel(String(label)) else { return false }
    }

    // Per AT Protocol handle syntax, the TLD must be at least 2 characters and start with a letter.
    guard let tld = labels.last, tld.count >= 2, let firstChar = tld.first,
          firstChar.isASCII && firstChar.isLetter else {
      return false
    }
    return true
  }

  private static func isValidHandleLabel(_ label: String) -> Bool {
    guard !label.isEmpty, label.count <= maxLabelLength else { return false }
    guard !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
    return label.allSatisfy { char in
      char.isASCII && (char.isLetter || char.isNumber || char == "-")
    }
  }
}
