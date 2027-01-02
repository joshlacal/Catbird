import Foundation

/// One record the group itself wrote in one of its spaces.
struct WorkspaceSpaceRecord: Sendable, Equatable {
  let rkey: String
  /// The record as the host sent it, as JSON.
  let json: Data

  /// The record's fields, including ones this app doesn't know about.
  func fields() throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: json) as? [String: Any] else {
      throw WorkspaceRecordError.unreadableResponse
    }
    return object
  }
}

enum WorkspaceRecordError: UserFacingLocalizedError, Equatable, Sendable {
  case unreadableResponse
  case channelNotFound
  case memberNotFound

  var errorDescription: String? {
    switch self {
    case .unreadableResponse:
      String(
        localized: "The workspace host sent something Catbird couldn't read.",
        comment: "Error when a workspace host response can't be parsed."
      )
    case .channelNotFound:
      String(
        localized: "This channel is no longer in the workspace.",
        comment: "Error when editing a channel whose record is gone."
      )
    case .memberNotFound:
      String(
        localized: "This person is no longer in the workspace.",
        comment: "Error when changing the role of someone who left."
      )
    }
  }
}

extension WorkspaceGroupWriter {
  static let listSpaceRecords = "org.atgrp.internal.listSpaceRecords"
  private static let maximumPages = 100

  /// Every record of `collection` that the group wrote in `space`. Records other accounts put
  /// there are left out: they don't speak for the workspace.
  func records(groupDID: String, space: String, collection: String) async throws -> [WorkspaceSpaceRecord] {
    guard let readToken else { throw WorkspaceGroupWriteError.badHost }
    let token = try await readToken(Self.listSpaceRecords)
    var found: [WorkspaceSpaceRecord] = []
    var cursor: String?
    var seenCursors: Set<String> = []
    for _ in 0..<Self.maximumPages {
      let page = try await recordPage(
        groupDID: groupDID, space: space, collection: collection, cursor: cursor, token: token)
      found += page.records
      guard let next = page.cursor, !next.isEmpty else { return found }
      // A host that repeats itself would otherwise be read forever, and a partial list is not
      // safe to act on.
      guard seenCursors.insert(next).inserted else { break }
      cursor = next
    }
    throw WorkspaceRecordError.unreadableResponse
  }

  private func recordPage(
    groupDID: String,
    space: String,
    collection: String,
    cursor: String?,
    token: String
  ) async throws -> (records: [WorkspaceSpaceRecord], cursor: String?) {
    let endpoint = hostOrigin.appendingPathComponent("xrpc/\(Self.listSpaceRecords)")
    guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
      throw WorkspaceGroupWriteError.badHost
    }
    components.queryItems = [
      URLQueryItem(name: "group", value: groupDID),
      URLQueryItem(name: "space", value: space),
      URLQueryItem(name: "collection", value: collection),
      URLQueryItem(name: "limit", value: "100")
    ]
    if let cursor {
      components.queryItems?.append(URLQueryItem(name: "cursor", value: cursor))
    }
    guard let url = components.url else { throw WorkspaceGroupWriteError.badHost }
    var request = URLRequest(url: url)
    request.timeoutInterval = 20
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await transport(request)
    guard (200..<300).contains(response.statusCode) else {
      throw Self.refusal(status: response.statusCode, data: data)
    }
    return try Self.parseRecordPage(data, groupDID: groupDID)
  }

  static func parseRecordPage(
    _ data: Data,
    groupDID: String
  ) throws -> (records: [WorkspaceSpaceRecord], cursor: String?) {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let entries = object["records"] as? [[String: Any]]
    else { throw WorkspaceRecordError.unreadableResponse }
    let records = try entries.compactMap { entry -> WorkspaceSpaceRecord? in
      if let repo = entry["repo"] as? String, repo != groupDID { return nil }
      guard let uri = entry["uri"] as? String,
        let rkey = uri.split(separator: "/").last.map(String.init),
        let value = entry["value"] as? [String: Any]
      else { return nil }
      return WorkspaceSpaceRecord(rkey: rkey, json: try JSONSerialization.data(withJSONObject: value))
    }
    return (records, object["cursor"] as? String)
  }
}
