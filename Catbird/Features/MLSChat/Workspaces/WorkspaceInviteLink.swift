import Foundation

/// The app link that brings someone to a workspace: `blue.catbird://workspace?handle=<handle>`.
///
/// It only ever carries the workspace's public handle or DID. Links arrive from outside the app,
/// so anything that is not exactly that shape is rejected.
enum WorkspaceInviteLink {
  static let host = "workspace"

  private static let schemes: Set<String> = ["blue.catbird", "catbird"]
  private static let queryName = "handle"

  /// Whether `url` is addressed to the workspace route, even if what it carries is unusable.
  static func matches(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else { return false }
    return url.host?.lowercased() == host
  }

  static func url(for handleOrDID: String) -> URL? {
    guard let identifier = validatedIdentifier(handleOrDID) else { return nil }
    var components = URLComponents()
    components.scheme = "blue.catbird"
    components.host = host
    components.queryItems = [URLQueryItem(name: queryName, value: identifier)]
    return components.url
  }

  /// The handle or DID a workspace link names, or `nil` for any other or malformed link.
  static func identifier(from url: URL) -> String? {
    guard matches(url),
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.user == nil, components.password == nil, components.port == nil,
      components.fragment == nil, components.path.isEmpty || components.path == "/",
      let items = components.queryItems, items.count == 1,
      items[0].name == queryName, let value = items[0].value
    else { return nil }
    return validatedIdentifier(value)
  }

  /// `identifier(from:)` for text someone pasted.
  static func identifier(fromText text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed) else { return nil }
    return identifier(from: url)
  }

  /// A lowercased domain-style handle or a well-formed `did:`, otherwise `nil`.
  static func validatedIdentifier(_ raw: String) -> String? {
    if raw.hasPrefix("did:") {
      let didPattern = /did:[a-z]+:[A-Za-z0-9._:%\-]*[A-Za-z0-9._\-]/
      return raw.count <= 2048 && raw.wholeMatch(of: didPattern) != nil ? raw : nil
    }
    let handle = raw.lowercased()
    let handlePattern = /([a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?\.)+[a-z]([a-z0-9\-]{0,61}[a-z0-9])?/
    // `lowercased()` maps some non-ASCII letters to ASCII, so check what was actually received.
    guard raw.allSatisfy(\.isASCII), handle.count <= 253,
      handle.wholeMatch(of: handlePattern) != nil
    else { return nil }
    return handle
  }
}
