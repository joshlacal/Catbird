import Foundation
import Petrel

/// Only the AppView's typed metadata contributes to these cards. No provider
/// HTML, raw records, tracking pixels, or embedded players are loaded.
struct AtmosphereContent: Identifiable {
  typealias Profile = AppBskyActorDefs.ProfileViewBasic
  typealias Label = ComAtprotoLabelDefs.Label
  enum Kind: String, Hashable {
    case article, publication, gallery, livestream, app, link

    func accepts(collection: String) -> Bool {
      switch (self, collection) {
      case (.article, "site.standard.document"), (.article, "site.standard.graph.recommend"),
        (.publication, "site.standard.graph.subscription"), (.gallery, "social.grain.gallery"),
        (.livestream, "place.stream.livestream"):
        true
      default: false
      }
    }
  }

  let kind: Kind
  let url: URL
  let title: String
  let summary: String
  let image: URL?
  let alt: String
  let profiles: [Profile]
  var actors: [Profile] = []
  let labels: [Label]
  var detail: String?
  var category: String?
  var activity: String?
  var indexedAt: Date?
  var id: String { [kind.rawValue, url.absoluteString, activity ?? ""].joined(separator: "|") }

  static func destination(_ uri: URI?) -> URL? {
    guard let uri,
      let url = try? WebFetchURLPolicy.validate(uri.originalString ?? uri.uriString()),
      url.scheme?.lowercased() == "https"
    else { return nil }
    return url
  }

  static func thumbnail(_ uri: URI?) -> URL? {
    guard let url = destination(uri), let host = url.host?.lowercased(),
      host == "cdn.bsky.app" || host == "cdn.bsky.social"
    else { return nil }
    return url
  }

  init?(
    kind: Kind, uri: URI?, title: String?, summary: String?, image: URI? = nil,
    alt: String? = nil, profiles: [Profile]? = nil, labels: [Label]? = nil,
    detail: String? = nil, outer: AppBskyEmbedExternal.ViewExternal? = nil
  ) {
    guard let url = Self.destination(uri), let host = url.host else { return nil }
    self.kind = kind
    self.url = url
    let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    self.title = name.isEmpty ? host : name
    self.summary = summary ?? ""
    self.image = Self.thumbnail(image) ?? (kind == .article ? Self.thumbnail(outer?.thumb) : nil)
    self.alt = alt ?? ""
    self.labels = (labels ?? []) + (outer?.labels ?? [])
    self.profiles = (profiles ?? []) + (outer?.associatedProfiles ?? [])
    self.detail = detail
  }

  init?(
    _ data: AppBskyEmbedExternal.ViewDataUnion,
    outer: AppBskyEmbedExternal.ViewExternal? = nil, now: Date = Date()
  ) {
    switch data {
    case .appBskyEmbedExternalViewArticle(let view):
      let minutes = view.readingTime.flatMap { $0 > 0 ? String(localized: "\($0) min read") : nil }
      let publisher = view.publisher
      let detail = [publisher?.title, minutes].compactMap { $0 }.joined(separator: " · ")
      self.init(
        kind: .article, uri: view.uri, title: view.title, summary: view.description,
        image: view.image, profiles: (view.associatedProfiles ?? []) + (publisher?.associatedProfiles ?? []),
        labels: (view.labels ?? []) + (publisher?.labels ?? []), detail: detail, outer: outer)
    case .appBskyEmbedExternalViewArticlePublication(let view):
      self.init(
        kind: .publication, uri: view.uri, title: view.title, summary: view.description,
        image: view.image ?? view.logo, profiles: view.associatedProfiles, labels: view.labels, outer: outer)
    case .appBskyEmbedExternalViewGallery(let view):
      let images = view.items.compactMap { item -> AppBskyEmbedExternal.ViewGalleryImage? in
        guard case .appBskyEmbedExternalViewGalleryImage(let image) = item else { return nil }
        return image
      }
      guard let first = images.first, view.associatedProfiles?.isEmpty == false else {
        guard let outer else { return nil }
        self.init(
          kind: .link, uri: outer.uri, title: outer.title, summary: outer.description,
          profiles: view.associatedProfiles, labels: view.labels, outer: outer)
        return
      }
      self.init(
        kind: .gallery, uri: view.uri, title: view.title, summary: view.description,
        image: first.thumbnail, alt: first.alt, profiles: view.associatedProfiles, labels: view.labels,
        detail: String(localized: "Photos: \(max(images.count, view.photoCount ?? 0))"), outer: outer)
    case .appBskyEmbedExternalViewLivestream(let view):
      let live =
        view.active && view.endedAt == nil && (view.lastSeenAt.map { now.timeIntervalSince($0.date) < 120 } ?? true)
      self.init(
        kind: .livestream, uri: view.uri, title: view.title, summary: view.description,
        image: view.image, profiles: view.associatedProfiles, labels: view.labels,
        detail: live ? String(localized: "Live now") : String(localized: "Ended"), outer: outer)
    case .unexpected:
      guard let outer else { return nil }
      self.init(kind: .link, uri: outer.uri, title: outer.title, summary: outer.description, outer: outer)
    }
  }

  init?(
    appURL: URI?, title: String?, summary: String?, logo: URI?, category: String?,
    profile: AppBskyActorDefs.ProfileViewDetailed?
  ) {
    let profiles = profile.map { [Profile(did: $0.did, handle: $0.handle, viewer: $0.viewer, labels: $0.labels)] }
    self.init(kind: .app, uri: appURL, title: title, summary: summary, image: logo, profiles: profiles)
    self.category = category
  }

  static func allows(_ profile: Profile, policy: ModerationPolicy) -> Bool {
    let viewer = profile.viewer
    guard viewer?.blockedBy != true, viewer?.blocking == nil, viewer?.blockingByList == nil,
      viewer?.muted != true, viewer?.mutedByList == nil
    else { return false }
    let decision = policy.decide(profile: profile)
    return !decision.ui(.profileList).filter && !decision.ui(.profileView).blur
      && !decision.ui(.displayName).blur && !decision.ui(.avatar).blur
  }

  func allowed(
    policy: ModerationPolicy,
    mutedWords: [AppBskyActorDefs.MutedWord],
    embedded: Bool = false,
    now: Date = Date()
  ) -> Bool {
    let combinedText = [title, summary, detail ?? "", activity ?? "", category ?? "", url.absoluteString]
      .joined(separator: " ")
    let primaryProfile = profiles.first
    let matchesMuted =
      !mutedWords.isEmpty
      && (Moderation.hasMutedWord(mutedWords: mutedWords, text: combinedText, actor: primaryProfile, now: now)
        || (!alt.isEmpty && Moderation.hasMutedWord(mutedWords: mutedWords, text: alt, actor: primaryProfile, now: now)))
    guard (profiles + actors).allSatisfy({ Self.allows($0, policy: policy) }), !matchesMuted else { return false }
    // Embedded previews use ExternalEmbedLabelGate for a deliberate reveal.
    if !embedded, ExternalEmbedSystemLabelVisibility.resolve(labels) != .show { return false }
    var decision = ModerationDecision()
    let options = policy.options(now: now)
    for label in labels { decision.addLabel(.content, label, options: options) }
    let list = decision.ui(.contentList)
    let media = decision.ui(.contentMedia)
    return !list.filter && !media.filter && (embedded || (!list.blur && !media.blur))
  }
}
