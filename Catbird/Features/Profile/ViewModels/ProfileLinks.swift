import Foundation
import Petrel

enum ProfileLinkError: LocalizedError {
  case invalid, blocked, changed

  var errorDescription: String? {
    switch self {
    case .invalid: String(localized: "Use unique, direct HTTPS links with titles of up to 30 characters.")
    case .blocked: String(localized: "Bluesky blocked one of these links. Remove or replace it before saving.")
    case .changed: String(localized: "Your links changed elsewhere. Reopen Edit Profile and try again.")
    }
  }
}

enum ProfileLinkPolicy {
  static let maxLinks = 10
  static let maxTitle = 30

  // Generic shorteners excluded by Bluesky's profile link editor.
  private static let shorteners: Set<String> = [
    "aceimg.in", "acel.me", "adf.ly", "bit.ly", "bitly.com", "bl.ink", "buff.ly", "clck.ru",
    "cutt.ly", "fc-lc.xyz", "goo.gl", "goto.now", "is.gd", "link2.fm", "ln.run", "lnk.ua",
    "lnkd.in", "n9.cl", "onlylinks.cc", "ow.ly", "psee.io", "rb.gy", "rebrand.ly", "rg.by",
    "s.id", "short.do", "short.gy", "shorten.as", "shorten.ee", "shorten.is", "shorten.so",
    "shorten.tv", "shorten.world", "shorter.me", "shortn.icu", "shorturl.at", "shorturl.lt",
    "shorturl.ly", "slicedrve.in", "slnt.to", "smarturl.lt", "smarturl.my", "sprl.me",
    "sw.run", "t.co", "t.ly", "tiny.cc", "tinyurl.com", "urlr.me", "v.gd", "vdey.in",
    "videy.at", "videy.lt", "videy.my", "x.gd", "zig.ht"
  ]

  static func destination(_ raw: String) -> URL? {
    guard let value = ProfileViewModel.normalizedWebsite(raw),
      !value.contains("\\"),
      (try? ProfileViewModel.validatedWebsiteURI(from: value)) != nil,
      var parts = URLComponents(string: value), parts.scheme?.lowercased() == "https",
      parts.user == nil, parts.password == nil,
      let host = parts.host?.lowercased(),
      !shorteners.contains(where: { host == $0 || host.hasSuffix("." + $0) })
    else { return nil }
    parts.scheme = "https"
    parts.host = host
    if parts.port == 443 { parts.port = nil }
    if parts.path.isEmpty { parts.path = "/" }
    return URLSchemePolicy.validatedWebURL(from: parts.string)
  }

  // Recognize a creator page, never a bare homepage, lookalike or a
  // different path on a general-purpose site such as GitHub.
  private static let supportSites = [
    "backerkit.com", "bigcartel.com", "boosty.to", "booth.pm", "buymeacoffee.com", "cash.app",
    "crowdfundr.com", "donorbox.org", "etsy.com", "fourthwall.com", "givebutter.com", "givesendgo.com",
    "gofundme.com", "gumroad.com", "indiegogo.com", "itch.io", "justgiving.com", "kickstarter.com",
    "ko-fi.com", "liberapay.com", "opencollective.com", "patreon.com", "paypal.me", "fanbox.cc",
    "redbubble.com", "skeb.jp", "buy.stripe.com", "donate.stripe.com", "substack.com", "throne.com",
    "venmo.com", "vgen.co", "zeffy.com"
  ]

  static func isSupportPage(_ url: URL) -> Bool {
    guard let host = url.host?.lowercased() else { return false }
    let segments = url.standardized.path.lowercased().split(separator: "/")
    func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
    if let site = supportSites.first(where: matches) {
      return !segments.isEmpty || (host != site && host != "www." + site)
    }
    guard segments.count >= 2 else { return false }
    switch segments[0] {
    case "campaign", "project": return matches("chuffed.org")
    case "sponsors": return matches("github.com")
    case "gallery": return matches("inprnt.com")
    case "paypalme": return matches("paypal.com")
    default: return false
    }
  }

  static func ownedKey(_ uri: ATProtocolURI, by owner: String) -> RecordKey? {
    guard uri.authority == owner, uri.collectionNSID == AppBskyActorLink.typeNSID,
      !uri.isSpace
    else { return nil }
    return uri.rkey
  }

  struct Visible: Identifiable {
    let record: AppBskyActorDefs.ProfileLinkView
    let url: URL
    var id: String { record.uri.uriString() }
  }

  static func visible(
    _ links: [AppBskyActorDefs.ProfileLinkView], owner: String, policy: ModerationPolicy
  ) -> [Visible] {
    guard policy.isConfirmed else { return [] }
    let options = policy.options()
    var destinations = Set<URL>()
    var records = Set<String>()
    var result = [Visible]()
    for link in links {
      guard ownedKey(link.uri, by: owner) != nil, let url = destination(link.url.uriString()) else { continue }
      var decision = ModerationDecision(did: try? DID(didString: owner))
      for label in link.labels ?? [] {
        decision.addLabel(.content, label, options: options)
      }
      let list = decision.ui(.contentList)
      let media = decision.ui(.contentMedia)
      guard !list.filter, !list.blur, !media.filter, !media.blur,
        destinations.insert(url).inserted, records.insert(link.uri.uriString()).inserted
      else { continue }
      result.append(Visible(record: link, url: url))
      if result.count == maxLinks { break }
    }
    return result
  }

  enum Safety: String, Decodable {
    case block
    case warn
    case trusted = "whitelist"
    case none
  }

  static func checkURL(for url: URL) -> URL? {
    var parts = URLComponents(string: "https://go.bsky.app/safelink/check")
    parts?.queryItems = [URLQueryItem(name: "u", value: url.absoluteString)]
    let encoded = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    parts?.percentEncodedQuery = encoded
    return parts?.url
  }

  /// Only send a URL to SafeLink on an explicit save or open, never while typing.
  static func check(_ url: URL) async -> Safety {
    struct Response: Decodable { let action: Safety }
    guard let endpoint = checkURL(for: url) else { return .none }
    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
    request.httpShouldHandleCookies = false
    guard let (data, response) = try? await URLSession.shared.data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200
    else { return .none }
    return (try? JSONDecoder().decode(Response.self, from: data).action) ?? .none
  }
}

struct ProfileLinkDraft: Identifiable, Sendable, Equatable {
  let id = UUID()
  var url = ""
  var title = ""
  var reference: ComAtprotoRepoStrongRef?
  var stored: AppBskyActorLink?

  var destination: URL? { ProfileLinkPolicy.destination(url) }
  var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
  var hasSameURL: Bool { stored.flatMap { ProfileLinkPolicy.destination($0.url.uriString()) } == destination }
}

struct ProfileLinkChanges: Sendable {
  let owner: String
  let original: [ProfileLinkDraft]
  var items: [ProfileLinkDraft]

  init(owner: String, original: [ProfileLinkDraft]) {
    self.owner = owner
    self.original = original
    self.items = original
  }

  var hasChanges: Bool { items != original }
  var isValid: Bool {
    items.count <= ProfileLinkPolicy.maxLinks
      && Set(items.compactMap(\.destination)).count == items.count
      && items.allSatisfy { $0.trimmedTitle.count <= ProfileLinkPolicy.maxTitle && $0.trimmedTitle.utf8.count <= 320 }
  }

  static func read(_ refs: [ComAtprotoRepoStrongRef], owner: String, client: ATProtoClient) async throws
    -> [ProfileLinkDraft]
  {
    guard refs.count <= ProfileLinkPolicy.maxLinks else { throw ProfileLinkError.changed }
    let repo = try ATIdentifier(string: owner)
    var result = [ProfileLinkDraft]()
    var seen = Set<String>()
    for ref in refs {
      guard let key = ProfileLinkPolicy.ownedKey(ref.uri, by: owner),
        seen.insert(ref.uri.uriString()).inserted
      else { throw ProfileLinkError.changed }
      let (status, output) = try await client.com.atproto.repo.getRecord(
        input: .init(repo: repo, collection: AppBskyActorLink.typeNSID, rkey: key)
      )
      guard status == 200, let output, output.uri == ref.uri, output.cid == ref.cid,
        let value = output.value.decoded(AppBskyActorLink.self)
      else { throw ProfileLinkError.changed }
      result.append(.init(url: value.url.uriString(), title: value.title ?? "", reference: ref, stored: value))
    }
    return result
  }

  /// Build new records and profile references together. Preserve original refs
  /// on a reorder and opaque fields, labels and creation dates on edits.
  func writes() async throws -> (
    refs: [ComAtprotoRepoStrongRef], writes: [ComAtprotoRepoApplyWrites.InputWritesUnion]
  ) {
    guard isValid else { throw ProfileLinkError.invalid }
    typealias Write = ComAtprotoRepoApplyWrites
    let collection = AppBskyActorLink.typeNSID
    var refs = [ComAtprotoRepoStrongRef]()
    var writes = [Write.InputWritesUnion]()
    for item in items {
      guard let url = item.destination else { throw ProfileLinkError.invalid }
      if let ref = item.reference, item.hasSameURL, item.title == (item.stored?.title ?? "") {
        refs.append(ref)
        continue
      }
      let record = AppBskyActorLink(
        url: try URI(validating: url.absoluteString),
        title: item.trimmedTitle.isEmpty ? nil : item.trimmedTitle,
        icon: item.hasSameURL ? item.stored?.icon : nil,
        createdAt: item.stored?.createdAt ?? ATProtocolDate(date: Date()),
        labels: item.stored?.labels,
        extraFields: item.stored?.extraFields ?? [:]
      )
      let uri: ATProtocolURI
      if let ref = item.reference {
        guard let key = ProfileLinkPolicy.ownedKey(ref.uri, by: owner) else { throw ProfileLinkError.changed }
        uri = ref.uri
        writes.append(.init(Write.Update(collection: collection, rkey: key, value: .record(record))))
      } else {
        let tid = await TIDGenerator.nextTID().description
        let key = try RecordKey(keyString: tid)
        uri = try ATProtocolURI(uriString: "at://\(owner)/\(AppBskyActorLink.typeIdentifier)/\(tid)")
        writes.append(.init(Write.Create(collection: collection, rkey: key, value: .record(record))))
      }
      refs.append(.init(uri: uri, cid: CIDString(CID.fromDAGCBOR(try record.encodedDAGCBOR()))))
    }
    for ref in original.compactMap(\.reference) where !refs.contains(where: { $0.uri == ref.uri }) {
      guard let key = ProfileLinkPolicy.ownedKey(ref.uri, by: owner) else { throw ProfileLinkError.changed }
      writes.append(.init(Write.Delete(collection: collection, rkey: key)))
    }
    return (refs, writes)
  }

  /// Capture the repository revision before re-reading the profile and links.
  /// applyWrites then rejects a concurrent change instead of partially saving.
  func revision(client: ATProtoClient, currentUser: String) async throws -> CIDString {
    guard owner == currentUser, try await client.getDid() == owner else { throw ProfileLinkError.changed }
    guard isValid else { throw ProfileLinkError.invalid }
    for item in items where !item.hasSameURL {
      if let url = item.destination, await ProfileLinkPolicy.check(url) == .block { throw ProfileLinkError.blocked }
    }
    try Task.checkCancellation()
    let (code, head) = try await client.com.atproto.sync.getLatestCommit(input: .init(did: try DID(didString: owner)))
    guard code == 200, let head else { throw ProfileLinkError.changed }
    return head.cid
  }

  func save(client: ATProtoClient, revision: CIDString, profile: AppBskyActorProfile) async throws {
    let baseline = original.compactMap(\.reference)
    guard profile.extraFields["links"] == nil, baseline == (profile.links ?? []) else {
      throw ProfileLinkError.changed
    }
    // Also check the link records themselves. They may have changed without
    // updating the references on the profile.
    _ = try await Self.read(baseline, owner: owner, client: client)
    let batch = try await writes()
    let updated = AppBskyActorProfile(
      displayName: profile.displayName, description: profile.description, pronouns: profile.pronouns,
      website: profile.website, avatar: profile.avatar, banner: profile.banner, labels: profile.labels,
      joinedViaStarterPack: profile.joinedViaStarterPack, pinnedPost: profile.pinnedPost,
      links: batch.refs, createdAt: profile.createdAt, extraFields: profile.extraFields
    )
    let update = ComAtprotoRepoApplyWrites.Update(
      collection: AppBskyActorProfile.typeNSID, rkey: .selfKey, value: .record(updated)
    )
    try Task.checkCancellation()
    let (status, _) = try await client.com.atproto.repo.applyWrites(
      input: .init(
        repo: try ATIdentifier(string: owner), writes: batch.writes + [.init(update)], swapCommit: revision
      ))
    guard status == 200 else { throw ProfileLinkError.changed }
  }
}
