import Foundation
import Petrel

enum PostEditPolicy {
  static let window: TimeInterval = 300

  static func canEdit(_ post: AppBskyFeedDefs.PostView, now: Date = Date()) -> Bool {
    post.uri.spaceRef == nil && post.uri.collectionNSID == AppBskyFeedPost.typeNSID
      && eligible(
        indexed: post.indexedAt.date, created: post.author.createdAt?.date,
        edited: post.editedAt != nil, now: now)
  }

  static func eligible(indexed: Date, created: Date?, edited: Bool, now: Date) -> Bool {
    !edited && now.timeIntervalSince(indexed) < window
      && (created.map { now.timeIntervalSince($0) >= 7 * 86_400 } ?? true)
  }
}

enum PostEditError: LocalizedError {
  case changed, expired, account, unconfirmed, facets, invalid, languages

  var errorDescription: String? {
    switch self {
    case .changed: String(localized: "The post changed. Refresh it before editing again.")
    case .expired: String(localized: "The five-minute edit window has closed.")
    case .account: String(localized: "Switch back to the account that wrote this post.")
    case .unconfirmed:
      String(localized: "Your server saved this edit, but Bluesky hasn’t confirmed it. Refresh the post to check.")
    case .facets:
      String(localized: "Keep the existing links, mentions and hashtags in place. You can edit the text around them.")
    case .invalid: String(localized: "Check the post length and image descriptions.")
    case .languages: String(localized: "Enter up to three language codes, like en, fr or pt-BR.")
    }
  }
}

struct PostEditDraft: Equatable {
  var text: String
  var alts: [String]
  var languages: String
  var labels: Set<String>
  let allowsLabels: Bool

  init(record: ATProtoData) {
    text = record["text"]?.stringValue ?? ""
    languages = record["langs"]?.arrayValue?.compactMap(\.stringValue).joined(separator: ", ") ?? ""
    let media = record["embed"]?["media"] ?? record["embed"]
    let items = media?["images"] ?? media?["items"]
    alts = items?.arrayValue?.compactMap { $0["alt"]?.stringValue } ?? []
    labels = Set(record["labels"]?["values"]?.arrayValue?.compactMap { $0["val"]?.stringValue } ?? [])
    allowsLabels =
      ["app.bsky.embed.images", "app.bsky.embed.gallery", "app.bsky.embed.external", "app.bsky.embed.video"]
      .contains(media?.typeIdentifier ?? "")
      && (record["labels"] == nil || record["labels"]?.typeIdentifier == "com.atproto.label.defs#selfLabels")
  }

  /// Patch the raw repository tree. Rebuilding a typed post could rewrite dates
  /// or discard fields the installed SDK doesn't yet understand.
  func applying(to record: ATProtoData) throws -> ATProtoData {
    guard var tree = record.objectValue, record.typeIdentifier == AppBskyFeedPost.typeIdentifier,
      let old = tree["text"]?.stringValue, text.count <= 300, text.utf8.count <= 3000,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || tree["embed"] != nil,
      alts.allSatisfy({ $0.count <= 2000 })
    else { throw PostEditError.invalid }

    let original = PostEditDraft(record: record)
    if text != old {
      if let facets = tree["facets"]?.arrayValue {
        tree["facets"] = .array(try Self.reindex(facets, from: old, to: text))
      }
      tree["text"] = .string(text)
    }
    if languages != original.languages {
      let codes = languages.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      guard codes.count <= 3, codes.allSatisfy({ (try? Petrel.LanguageTag($0)) != nil }) else {
        throw PostEditError.languages
      }
      tree["langs"] = codes.isEmpty ? nil : .array(codes.map(ATProtoData.string))
    }
    if alts != original.alts {
      try updateDescriptions(in: &tree, original: original)
    }
    let additions = labels.subtracting(original.labels)
    if original.allowsLabels && !additions.isEmpty {
      var object = tree["labels"]?.objectValue ?? ["$type": .string("com.atproto.label.defs#selfLabels")]
      let existing = object["values"]?.arrayValue ?? []
      object["values"] = .array(existing + additions.sorted().map { .object(["val": .string($0)]) })
      tree["labels"] = .object(object)
    }
    return .object(tree)
  }

  private func updateDescriptions(in tree: inout [String: ATProtoData], original: PostEditDraft) throws {
    guard alts.count == original.alts.count, var embed = tree["embed"]?.objectValue else {
      throw PostEditError.changed
    }
    var media = embed["media"]?.objectValue ?? embed
    let key = media["images"] == nil ? "items" : "images"
    guard var items = media[key]?.arrayValue else { throw PostEditError.changed }
    var replacements = alts.makeIterator()
    for index in items.indices {
      guard var image = items[index].objectValue, image["alt"]?.stringValue != nil,
        let alt = replacements.next()
      else { continue }
      image["alt"] = .string(alt)
      items[index] = .object(image)
    }
    media[key] = .array(items)
    if embed["media"] != nil { embed["media"] = .object(media) } else { embed = media }
    tree["embed"] = .object(embed)
  }

  /// The edit validator allows only index changes on rich-text facets.
  /// Preserve features byte-for-byte and refuse ambiguous or reordered matches.
  private static func reindex(_ facets: [ATProtoData], from old: String, to text: String) throws -> [ATProtoData] {
    let source = Data(old.utf8)
    let target = Data(text.utf8)
    var cursor = 0
    return try facets.map { facet in
      guard var object = facet.objectValue, var index = object["index"]?.objectValue,
        let start = index["byteStart"]?.intValue, let end = index["byteEnd"]?.intValue,
        start >= 0, end > start, end <= source.count
      else { throw PostEditError.facets }
      let token = source[start..<end]
      let before = source.ranges(of: token)
      let after = target.ranges(of: token)
      guard before.count == after.count, let offset = before.firstIndex(of: start..<end),
        after[offset].lowerBound >= cursor
      else { throw PostEditError.facets }
      let match = after[offset]
      cursor = match.upperBound
      index["byteStart"] = .integer(match.lowerBound)
      index["byteEnd"] = .integer(match.upperBound)
      object["index"] = .object(index)
      return .object(object)
    }
  }
}

@MainActor
enum PostEditService {
  static func save(_ draft: PostEditDraft, post: AppBskyFeedDefs.PostView, state: AppState) async throws
    -> AppBskyFeedDefs.PostView
  {
    let owner = post.author.did.didString()
    guard let client = state.atProtoClient, owner == state.userDID, post.uri.authority == owner,
      let key = post.uri.rkey, !state.isAccountSwitchSuspended
    else { throw PostEditError.account }
    let repo = try ATIdentifier(string: owner)
    let (_, current) = try await ATProtoDecoding.withGenericUnknownDecoding {
      try await client.com.atproto.repo.getRecord(
        input: .init(repo: repo, collection: AppBskyFeedPost.typeNSID, rkey: key))
    }
    guard let current, current.cid == post.cid, current.uri == post.uri,
      let raw = current.value.rawData
    else { throw PostEditError.changed }
    let updated = try draft.applying(to: raw)
    guard updated != raw else { throw PostEditError.invalid }
    guard PostEditPolicy.canEdit(post) else { throw PostEditError.expired }
    guard state.atProtoClient === client, owner == state.userDID, !state.isAccountSwitchSuspended else {
      throw PostEditError.account
    }
    let saved: ComAtprotoRepoPutRecord.Output
    do {
      let (_, result) = try await client.com.atproto.repo.putRecord(
        input: .init(
          repo: repo, collection: AppBskyFeedPost.typeNSID, rkey: key, record: .data(updated),
          swapRecord: .value(post.cid)
        ))
      guard let result, result.uri == post.uri else { throw PostEditError.changed }
      saved = result
    } catch ComAtprotoRepoPutRecord.Error.invalidSwap {
      throw PostEditError.changed
    } catch let error as ATProtoError<ComAtprotoRepoPutRecord.Error> where error.error == .invalidSwap {
      throw PostEditError.changed
    } catch let error as ATProtoXRPCError where error.error == "InvalidSwap" {
      throw PostEditError.changed
    }
    return try await confirm(saved, post: post, client: client, state: state)
  }

  private static func confirm(
    _ saved: ComAtprotoRepoPutRecord.Output, post: AppBskyFeedDefs.PostView, client: ATProtoClient, state: AppState
  ) async throws -> AppBskyFeedDefs.PostView {
    let owner = post.author.did.didString()
    for attempt in 0..<15 {
      if attempt > 0 { try await Task.sleep(for: .seconds(1)) }
      guard state.atProtoClient === client, owner == state.userDID else { throw PostEditError.account }
      if let response = try? await client.app.bsky.feed.getPosts(input: .init(uris: [post.uri])),
        let fresh = response.data?.posts.first, fresh.uri == post.uri, fresh.cid == saved.cid
      {
        guard state.atProtoClient === client, owner == state.userDID else { throw PostEditError.account }
        return fresh
      }
    }
    throw PostEditError.unconfirmed
  }
}
