import Foundation
import Testing

@testable import Catbird
@testable import Petrel

@Suite("Edit profile validation and image removal", .serialized)
@MainActor
struct EditProfileValidationTests {
  // MARK: - Website normalization & validation

  @Test(
    "Bare domains and valid web URLs normalize and validate",
    arguments: [
      ("example.com", "https://example.com"),
      ("  example.com/about  ", "https://example.com/about"),
      ("sub.example.co.uk:8443/path?a=1#frag", "https://sub.example.co.uk:8443/path?a=1#frag"),
      ("https://catbird.blue", "https://catbird.blue"),
      ("http://example.org/blog", "http://example.org/blog"),
      ("HTTPS://EXAMPLE.COM/Path", "HTTPS://EXAMPLE.COM/Path")
    ]
  )
  func validWebsitesNormalizeAndParse(raw: String, expected: String) throws {
    let normalized = try #require(ProfileViewModel.normalizedWebsite(raw))
    #expect(normalized == expected)

    let uri = try #require(try ProfileViewModel.validatedWebsiteURI(from: normalized))
    #expect(uri.uriString() == expected)
  }

  @Test("Empty and whitespace website inputs clear the website without error", arguments: ["", "   ", "\n\t "])
  func blankWebsiteClearsValue(raw: String) throws {
    #expect(ProfileViewModel.normalizedWebsite(raw) == nil)
    #expect(try ProfileViewModel.validatedWebsiteURI(from: raw) == nil)
  }

  @Test(
    "Malformed URLs, missing hosts, spaces, and non-web schemes fail validation",
    arguments: [
      "not a url",
      "https://bad host.com",
      "https://",
      "http:///path",
      "ftp://example.com",
      "javascript:alert(1)",
      "mailto:user@example.com",
      "data:text/html,hello",
      "hello",
      "https://.com",
      "https://example.",
      "https://example..com",
      "https://-example.com"
    ]
  )
  func invalidWebsitesFailValidation(raw: String) {
    let normalized = ProfileViewModel.normalizedWebsite(raw) ?? raw
    #expect(throws: ProfileViewModel.ProfileUpdateError.invalidWebsiteURL) {
      _ = try ProfileViewModel.validatedWebsiteURI(from: normalized)
    }
  }

  // MARK: - Unsaved changes & staged image state

  @Test("Draft state detects text edits and resets when reverted")
  func draftStateTracksTextEdits() {
    var draft = EditProfileDraftState(
      displayName: "Alice",
      description: "Hello",
      pronouns: "she/her",
      website: "https://example.com",
      hasInitialAvatar: true,
      hasInitialBanner: true
    )

    #expect(!draft.hasUnsavedChanges)

    draft.displayName = "Alice B."
    #expect(draft.hasUnsavedChanges)

    draft.displayName = "Alice"
    #expect(!draft.hasUnsavedChanges)

    draft.website = "https://catbird.blue"
    #expect(draft.hasUnsavedChanges)
  }

  @Test("Draft state tracks picked photos, removals, and pick-after-remove")
  func draftStateTracksImageLifecycle() {
    var draft = EditProfileDraftState(hasInitialAvatar: true, hasInitialBanner: true)
    #expect(!draft.hasUnsavedChanges)
    #expect(draft.hasDisplayedAvatar)
    #expect(draft.hasDisplayedBanner)

    // Remove existing avatar -> staged removal counts as unsaved change and hides avatar.
    draft.stageRemoveAvatar()
    #expect(draft.removeAvatar)
    #expect(!draft.hasDisplayedAvatar)
    #expect(draft.hasUnsavedChanges)

    // Picking a new avatar clears the removal flag and displays the picked avatar.
    draft.stagePickedAvatar()
    #expect(!draft.removeAvatar)
    #expect(draft.hasPickedAvatar)
    #expect(draft.hasDisplayedAvatar)
    #expect(draft.hasUnsavedChanges)

    // Removing a picked image when there was no initial image leaves no unsaved changes.
    var emptyDraft = EditProfileDraftState(hasInitialAvatar: false, hasInitialBanner: false)
    emptyDraft.stagePickedBanner()
    #expect(emptyDraft.hasUnsavedChanges)
    emptyDraft.stageRemoveBanner()
    #expect(!emptyDraft.removeBanner)
    #expect(!emptyDraft.hasDisplayedBanner)
    #expect(!emptyDraft.hasUnsavedChanges)
  }

  // MARK: - ProfileViewModel.updateProfile integration

  @Test("updateProfile throws on malformed website URI and does not write nil")
  func updateProfileThrowsOnMalformedWebsite() async throws {
    let server = EditProfileStubProtocol.makeServer()
    defer { EditProfileStubProtocol.release(server) }
    let viewModel = try await Self.makeViewModel(server: server)

    await #expect(throws: ProfileViewModel.ProfileUpdateError.invalidWebsiteURL) {
      try await viewModel.updateProfile(website: "not a url")
    }
    await #expect(throws: ProfileViewModel.ProfileUpdateError.invalidWebsiteURL) {
      try await viewModel.updateProfile(website: "ftp://example.com")
    }

    #expect(server.putRecordPayloads.isEmpty)
    #expect(server.createRecordPayloads.isEmpty)
  }

  @Test("updateProfile clears website on empty string and preserves it on nil")
  func updateProfileClearsOrPreservesWebsite() async throws {
    let server = EditProfileStubProtocol.makeServer()
    defer { EditProfileStubProtocol.release(server) }
    let viewModel = try await Self.makeViewModel(server: server)

    // nil preserves existing website
    try await viewModel.updateProfile(displayName: "Updated Name")
    let preservedRecord = try #require(server.putRecordPayloads.last?["record"] as? [String: Any])
    #expect(preservedRecord["website"] as? String == "https://existing.example.com")

    // blank string clears website
    try await viewModel.updateProfile(website: "   ")
    let clearedRecord = try #require(server.putRecordPayloads.last?["record"] as? [String: Any])
    #expect(clearedRecord["website"] == nil)

    // valid URL writes website
    try await viewModel.updateProfile(website: "https://catbird.blue")
    let updatedRecord = try #require(server.putRecordPayloads.last?["record"] as? [String: Any])
    #expect(updatedRecord["website"] as? String == "https://catbird.blue")
  }

  @Test("Updating a bio preserves ordered link references and future profile fields")
  func updateProfilePreservesLinks() async throws {
    let server = EditProfileStubProtocol.makeServer()
    defer { EditProfileStubProtocol.release(server) }
    let viewModel = try await Self.makeViewModel(server: server)
    try await viewModel.updateProfile(description: "New bio")
    let record = try #require(server.putRecordPayloads.last?["record"] as? [String: Any])
    let links = try #require(record["links"] as? [[String: Any]])
    #expect(links.compactMap { ($0["uri"] as? String)?.components(separatedBy: "/").last } == ["second", "first"])
    #expect(record["futureField"] as? String == "preserve me")
  }

  @Test("updateProfile preserves existing avatar and banner by default and clears them when requested")
  func updateProfileRemovesOrPreservesImages() async throws {
    let server = EditProfileStubProtocol.makeServer()
    defer { EditProfileStubProtocol.release(server) }
    let viewModel = try await Self.makeViewModel(server: server)

    // Default call preserves both avatar and banner (matches text-only edits).
    try await viewModel.updateProfile(displayName: "Keep Images")
    let preservedRecord = try #require(server.putRecordPayloads.last?["record"] as? [String: Any])
    #expect(preservedRecord["avatar"] != nil)
    #expect(preservedRecord["banner"] != nil)

    // Removing avatar clears avatar while preserving banner.
    try await viewModel.updateProfile(removeAvatar: true)
    let avatarRemovedRecord = try #require(server.putRecordPayloads.last?["record"] as? [String: Any])
    #expect(avatarRemovedRecord["avatar"] == nil)
    #expect(avatarRemovedRecord["banner"] != nil)

    // Removing banner clears banner while preserving avatar.
    try await viewModel.updateProfile(removeBanner: true)
    let bannerRemovedRecord = try #require(server.putRecordPayloads.last?["record"] as? [String: Any])
    #expect(bannerRemovedRecord["avatar"] != nil)
    #expect(bannerRemovedRecord["banner"] == nil)

    // Providing a new avatar blob takes precedence even if removeAvatar is true.
    let newAvatar = Blob(
      type: "blob",
      ref: ATProtoLink(cid: CID.fromBlob(Data("replacement-avatar".utf8))),
      mimeType: "image/jpeg",
      size: 2048
    )
    try await viewModel.updateProfile(avatar: newAvatar, removeAvatar: true)
    let replacedRecord = try #require(server.putRecordPayloads.last?["record"] as? [String: Any])
    let replacedAvatar = try #require(replacedRecord["avatar"] as? [String: Any])
    #expect(replacedAvatar["size"] as? Int == 2048)
  }

  @Test("updateProfile validates website when creating a brand-new profile record")
  func updateProfileValidatesWebsiteOnCreate() async throws {
    let server = EditProfileStubProtocol.makeServer(hasExistingRecord: false)
    defer { EditProfileStubProtocol.release(server) }
    let viewModel = try await Self.makeViewModel(server: server)

    await #expect(throws: ProfileViewModel.ProfileUpdateError.invalidWebsiteURL) {
      try await viewModel.updateProfile(displayName: "New User", website: "invalid url")
    }
    #expect(server.createRecordPayloads.isEmpty)

    try await viewModel.updateProfile(displayName: "New User", website: "https://catbird.blue")
    let createdRecord = try #require(server.createRecordPayloads.last?["record"] as? [String: Any])
    #expect(createdRecord["website"] as? String == "https://catbird.blue")
  }

  // MARK: - Helpers

  private static func makeViewModel(server: EditProfileStubServer) async throws -> ProfileViewModel {
    let client = try await ModerationStateNetworkHook.withProtocol(EditProfileStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    return ProfileViewModel(
      client: client,
      userDID: EditProfileStubServer.userDID,
      currentUserDID: EditProfileStubServer.userDID
    )
  }
}

// MARK: - Stub Server

private final class EditProfileStubServer: @unchecked Sendable {
  static let userDID = "did:plc:profileeditortest"
  private static let recordCID = CID.fromBlob(Data("profile-record".utf8)).string
  private static let avatarCID = CID.fromBlob(Data("existing-avatar".utf8)).string
  private static let bannerCID = CID.fromBlob(Data("existing-banner".utf8)).string

  let port: Int
  private let hasExistingRecord: Bool
  private let lock = NSLock()
  private var _putRecordPayloads: [[String: Any]] = []
  private var _createRecordPayloads: [[String: Any]] = []

  init(port: Int, hasExistingRecord: Bool) {
    self.port = port
    self.hasExistingRecord = hasExistingRecord
  }

  var baseURL: URL { URL(string: "https://127.0.0.1:\(port)")! }
  var putRecordPayloads: [[String: Any]] { lock.withLock { _putRecordPayloads } }
  var createRecordPayloads: [[String: Any]] { lock.withLock { _createRecordPayloads } }

  private static var existingRecord: String {
    """
      {
        "uri": "at://\(Self.userDID)/app.bsky.actor.profile/self",
        "cid": "\(Self.recordCID)",
        "value": {
          "$type": "app.bsky.actor.profile",
          "displayName": "Alice",
          "description": "Original bio",
          "pronouns": "she/her",
          "website": "https://existing.example.com",
          "futureField": "preserve me",
          "links": [
            {"uri": "at://\(Self.userDID)/app.bsky.actor.link/second", "cid": "\(Self.recordCID)"},
            {"uri": "at://\(Self.userDID)/app.bsky.actor.link/first", "cid": "\(Self.recordCID)"}
          ],
          "avatar": {
            "$type": "blob",
            "ref": { "$link": "\(Self.avatarCID)" },
            "mimeType": "image/jpeg",
            "size": 1024
          },
          "banner": {
            "$type": "blob",
            "ref": { "$link": "\(Self.bannerCID)" },
            "mimeType": "image/jpeg",
            "size": 4096
          }
        }
      }
      """
  }

  func reply(for url: URL, bodyData: Data?) -> (status: Int, body: Data) {
    switch url.path {
    case "/xrpc/com.atproto.repo.getRecord":
      guard hasExistingRecord else {
        return (400, Data(#"{"error":"RecordNotFound","message":"Profile record not found"}"#.utf8))
      }
      let json = Self.existingRecord
      return (200, Data(json.utf8))

    case "/xrpc/com.atproto.repo.putRecord":
      if let bodyData,
         let parsed = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
        lock.withLock { _putRecordPayloads.append(parsed) }
      }
      let json = #"{"uri":"at://\#(Self.userDID)/app.bsky.actor.profile/self","cid":"\#(Self.recordCID)"}"#
      return (200, Data(json.utf8))

    case "/xrpc/com.atproto.repo.createRecord":
      if let bodyData,
         let parsed = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
        lock.withLock { _createRecordPayloads.append(parsed) }
      }
      let json = #"{"uri":"at://\#(Self.userDID)/app.bsky.actor.profile/self","cid":"\#(Self.recordCID)"}"#
      return (200, Data(json.utf8))

    case "/xrpc/app.bsky.actor.getProfile":
      let json = #"{"did":"\#(Self.userDID)","handle":"alice.example.test"}"#
      return (200, Data(json.utf8))

    default:
      return (404, Data(#"{"error":"NotFound"}"#.utf8))
    }
  }
}

private final class EditProfileStubProtocol: URLProtocol, @unchecked Sendable {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var servers: [Int: EditProfileStubServer] = [:]
  nonisolated(unsafe) private static var nextPort = 45_000

  static func makeServer(hasExistingRecord: Bool = true) -> EditProfileStubServer {
    lock.withLock {
      nextPort += 1
      let server = EditProfileStubServer(port: nextPort, hasExistingRecord: hasExistingRecord)
      servers[nextPort] = server
      return server
    }
  }

  static func release(_ server: EditProfileStubServer) {
    lock.withLock { _ = servers.removeValue(forKey: server.port) }
  }

  override static func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, url.host == "127.0.0.1", let port = url.port,
          let server = Self.lock.withLock({ Self.servers[port] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }

    let bodyData = Self.readBody(from: request)
    let (status, body) = server.reply(for: url, bodyData: bodyData)
    guard let response = HTTPURLResponse(
      url: url, statusCode: status, httpVersion: nil,
      headerFields: ["Content-Type": "application/json"]
    ) else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  private static func readBody(from request: URLRequest) -> Data? {
    if let body = request.httpBody {
      return body
    }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
      let read = stream.read(&buffer, maxLength: buffer.count)
      if read <= 0 { break }
      data.append(buffer, count: read)
    }
    return data
  }
}
