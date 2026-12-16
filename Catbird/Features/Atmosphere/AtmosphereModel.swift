import Foundation
import Observation
import Petrel

/// Join timeline references only to hydrated profiles and typed subjects.
enum AtmosphereTimeline {
  typealias Timeline = AppBskyUnspeccedGetAtmosphereTimelineV2
  typealias Records = AppBskyUnspeccedGetAtmosphereRecordViews

  static func missingSubjects(_ page: Timeline.Output) -> [ATProtocolURI] {
    var seen = Set<String>()
    var result = [ATProtocolURI]()
    for entry in page.feed {
      guard case .appBskyUnspeccedGetAtmosphereTimelineV2ActivityActorGroup(let group) = entry else { continue }
      let hydrated = Set(group.subjects.map { $0.ref.uri.uriString() })
      for activity in group.activities {
        let uri = activity.subject
        guard uri.authority.hasPrefix("did:"), uri.recordKey != nil,
          !hydrated.contains(uri.uriString()), seen.insert(uri.uriString()).inserted
        else { continue }
        result.append(uri)
      }
    }
    return result
  }

  static func hydration(_ output: Records.Output, for requests: [ATProtocolURI]) -> [String: AtmosphereContent] {
    guard output.views.count == requests.count else { return [:] }
    var result = [String: AtmosphereContent]()
    for (uri, record) in zip(requests, output.views) {
      guard let view = record.view else { continue }
      let content: AtmosphereContent?
      switch view {
      case .appBskyEmbedExternalViewArticle(let item): content = AtmosphereContent(.init(item))
      case .appBskyEmbedExternalViewArticlePublication(let item): content = AtmosphereContent(.init(item))
      case .appBskyEmbedExternalViewGallery(let item): content = AtmosphereContent(.init(item))
      case .appBskyEmbedExternalViewLivestream(let item): content = AtmosphereContent(.init(item))
      case .unexpected: continue
      }
      result[uri.uriString()] = content
    }
    return result
  }

  static func content(_ subject: Timeline.ActivitySubject) -> AtmosphereContent? {
    switch subject.view {
    case .appBskyEmbedExternalViewArticle(let item): AtmosphereContent(.init(item))
    case .appBskyEmbedExternalViewArticlePublication(let item): AtmosphereContent(.init(item))
    case .appBskyEmbedExternalViewGallery(let item): AtmosphereContent(.init(item))
    case .appBskyEmbedExternalViewLivestream(let item): AtmosphereContent(.init(item))
    case .unexpected: nil
    }
  }

  static func rows(
    _ page: Timeline.Output, additional: [String: AtmosphereContent],
    policy: ModerationPolicy
  ) -> [AtmosphereContent] {
    var profiles = [String: AtmosphereContent.Profile]()
    for view in page.relatedViews {
      guard case .appBskyActorDefsProfileViewBasic(let profile) = view,
        AtmosphereContent.allows(profile, policy: policy)
      else { continue }
      profiles[profile.did.didString()] = profile
    }
    var rows = [AtmosphereContent]()
    func append(_ content: AtmosphereContent?, actors: [DID], collection: NSID, date: ATProtocolDate) {
      let visible = actors.compactMap { profiles[$0.didString()] }
      guard var content, let actor = visible.first,
        content.kind.accepts(collection: collection.description)
      else { return }
      let name = "@" + actor.handle.value
      let byline = visible.count > 1 ? String(localized: "\(name) and \(visible.count - 1) others") : name
      switch collection.description {
      case "site.standard.document": content.activity = String(localized: "\(byline) published")
      case "site.standard.graph.recommend": content.activity = String(localized: "\(byline) recommended")
      case "site.standard.graph.subscription": content.activity = String(localized: "\(byline) subscribed")
      case "social.grain.gallery": content.activity = String(localized: "\(byline) shared photos")
      case "place.stream.livestream": content.activity = String(localized: "\(byline) streamed")
      default: return
      }
      content.actors = visible
      content.indexedAt = date.date
      rows.append(content)
    }
    for entry in page.feed {
      switch entry {
      case .appBskyUnspeccedGetAtmosphereTimelineV2ActivityItem(let item):
        append(content(item.subject), actors: [item.actor], collection: item.collection, date: item.indexedAt)
      case .appBskyUnspeccedGetAtmosphereTimelineV2ActivitySubjectGroup(let group):
        append(
          content(group.subject), actors: group.activities.map(\.actor), collection: group.collection,
          date: group.indexedAt)
      case .appBskyUnspeccedGetAtmosphereTimelineV2ActivityActorGroup(let group):
        var emitted = Set<String>()
        for item in group.subjects {
          emitted.insert(item.ref.uri.uriString())
          append(content(item), actors: [group.actor], collection: group.collection, date: group.indexedAt)
        }
        for activity in group.activities where emitted.insert(activity.subject.uriString()).inserted {
          append(
            additional[activity.subject.uriString()], actors: [group.actor], collection: group.collection,
            date: activity.indexedAt)
        }
      case .unexpected: continue
      }
    }
    return rows
  }
}

@MainActor @Observable
final class AtmosphereModel {
  enum Tab: Hashable { case activity, explore, apps }
  private(set) var items = [AtmosphereContent]()
  private(set) var recommendations = [AtmosphereContent]()
  private(set) var cursor: String?
  private(set) var isLoading = false
  private(set) var errorMessage: String?
  private(set) var tab: Tab?
  private(set) var account: String?
  private var visited = Set<String>()
  private var generation = 0

  static func explore(_ response: AppBskyUnspeccedGetAtmosphereExploreTab.Output) -> [AtmosphereContent] {
    let articles = response.articles.items.compactMap { AtmosphereContent(.init($0.view)) }
    let publications = response.publications.items.compactMap { AtmosphereContent(.init($0.view)) }
    let photos = response.photos.items.compactMap { AtmosphereContent(.init($0.view)) }
    let streams = response.livestreams.items.compactMap { AtmosphereContent(.init($0.view)) }
    return articles + publications + photos + streams
  }

  static func recommended(_ page: AppBskyUnspeccedGetAtmosphereRecommendedActivity.Output) -> [AtmosphereContent] {
    page.items.compactMap { item in
      switch item.view {
      case .appBskyEmbedExternalViewArticle(let article): AtmosphereContent(.init(article))
      case .appBskyEmbedExternalViewGallery(let gallery): AtmosphereContent(.init(gallery))
      case .unexpected: nil
      }
    }
  }

  private struct Page {
    let rows: [AtmosphereContent]
    var cursor: String?
    var recommendations: [AtmosphereContent] = []
  }

  private func activityPage(
    client: ATProtoClient, cursor: String?, appState: AppState, current: @MainActor () -> Bool
  ) async throws -> Page? {
    let result = try await client.app.bsky.unspecced.getAtmosphereTimelineV2(input: .init(cursor: cursor))
    guard current(), result.responseCode == 200, let page = result.data else { return nil }
    let missing = Array(AtmosphereTimeline.missingSubjects(page).prefix(25))
    var extra = [String: AtmosphereContent]()
    if !missing.isEmpty,
      let response = try? await client.app.bsky.unspecced.getAtmosphereRecordViews(
        input: .init(records: missing.map { .init(uri: $0) })
      ), response.responseCode == 200, let records = response.data
    {
      extra = AtmosphereTimeline.hydration(records, for: missing)
    }
    guard current() else { return nil }
    return Page(
      rows: AtmosphereTimeline.rows(page, additional: extra, policy: appState.moderationPolicy),
      cursor: page.cursor
    )
  }

  private func explorePage(client: ATProtoClient, current: @MainActor () -> Bool) async throws -> Page? {
    let result = try await client.app.bsky.unspecced.getAtmosphereExploreTab(input: .init())
    guard current(), result.responseCode == 200, let page = result.data else { return nil }
    var output = Page(rows: Self.explore(page))
    if let response = try? await client.app.bsky.unspecced.getAtmosphereRecommendedActivity(input: .init()),
      current(), response.responseCode == 200, let suggestions = response.data
    {
      var seen = Set(output.rows.map(\.id))
      output.recommendations = Self.recommended(suggestions).filter { seen.insert($0.id).inserted }
    }
    return output
  }

  private func appsPage(client: ATProtoClient) async throws -> Page? {
    let result = try await client.app.bsky.unspecced.getAtmosphereApps(input: .init())
    guard result.responseCode == 200, let page = result.data else { return nil }
    let apps = page.apps.compactMap {
      AtmosphereContent(
        appURL: $0.url, title: $0.title, summary: $0.description,
        logo: $0.logo, category: $0.category, profile: $0.profile)
    }
    return Page(rows: apps)
  }

  private func fetchPage(
    for selection: Tab, client: ATProtoClient, cursor: String?, appState: AppState, current: @MainActor () -> Bool
  ) async throws -> Page? {
    switch selection {
    case .activity:
      try await activityPage(client: client, cursor: cursor, appState: appState, current: current)
    case .explore:
      try await explorePage(client: client, current: current)
    case .apps:
      try await appsPage(client: client)
    }
  }

  func load(_ selection: Tab, appState: AppState, more: Bool = false) async {
    if more && (tab != selection || isLoading || cursor == nil || account != appState.userDID) { return }
    generation += 1
    let request = generation
    let accountID = appState.userDID
    let next = more ? cursor : nil
    if !more {
      tab = selection
      account = accountID
      items = []
      recommendations = []
      cursor = nil
      visited = []
    }
    isLoading = true
    errorMessage = nil
    defer { if request == generation { isLoading = false } }
    let unavailable = String(localized: "Atmosphere is unavailable for this account or server.")
    guard let client = appState.atProtoClient, !appState.isAccountSwitchSuspended,
      appState.ageAccess.allows(.generalContent), appState.moderationPolicy.isConfirmed,
      appState.moderationPolicy.accountDID == accountID
    else {
      errorMessage = unavailable
      return
    }
    func current() -> Bool {
      !Task.isCancelled && generation == request && appState.userDID == accountID
        && !appState.isAccountSwitchSuspended && appState.atProtoClient === client
        && appState.ageAccess.allows(.generalContent) && appState.moderationPolicy.accountDID == accountID
        && appState.moderationPolicy.isConfirmed
    }
    do {
      let result = try await fetchPage(
        for: selection, client: client, cursor: next, appState: appState, current: current)
      guard current() else { return }
      guard let page = result else {
        errorMessage = unavailable
        return
      }
      var seen = Set(items.map(\.id))
      items += page.rows.filter { seen.insert($0.id).inserted }
      recommendations = page.recommendations
      if let next { visited.insert(next) }
      cursor = page.cursor.flatMap { $0.isEmpty || visited.contains($0) ? nil : $0 }
    } catch {
      guard current() else { return }
      errorMessage = String(localized: "Couldn’t load Atmosphere. Check your connection and try again.")
    }
  }
}
