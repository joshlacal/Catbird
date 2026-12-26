import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Catbird spam label hydration, visibility, and folding")
struct CatbirdSpamLabelVisibilityTests {
  static let viewerDID = "did:plc:viewer1234567890"
  static let intelDID = AutomatedFunnelLabelPolicy.primaryLabelerDID
  static let referenceNow = Date(timeIntervalSince1970: 1_800_000_000)

  private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) { self.current = initial }

    var now: Date { lock.withLock { current } }

    func advance(by seconds: TimeInterval) {
      lock.withLock { current = current.addingTimeInterval(seconds) }
    }
  }

  private actor BatchRecorder {
    private(set) var batches: [[String]] = []
    var shouldThrow = false
    var labelsByDID: [String: [ComAtprotoLabelDefs.Label]] = [:]

    func setShouldThrow(_ value: Bool) { shouldThrow = value }
    func setLabels(_ map: [String: [ComAtprotoLabelDefs.Label]]) { labelsByDID = map }

    func fetch(_ dids: [String]) throws -> [ComAtprotoLabelDefs.Label] {
      batches.append(dids)
      if shouldThrow { throw URLError(.notConnectedToInternet) }
      return dids.flatMap { labelsByDID[$0] ?? [] }
    }
  }

  func makeLabel(
    val: String,
    uri: String,
    src: String = intelDID,
    neg: Bool? = nil,
    cts: Date = referenceNow,
    exp: Date? = nil
  ) throws -> ComAtprotoLabelDefs.Label {
    ComAtprotoLabelDefs.Label(
      ver: 1,
      src: try DID(didString: src),
      uri: URI(uriString: uri),
      val: val,
      neg: neg,
      cts: ATProtocolDate(date: cts),
      exp: exp.map(ATProtocolDate.init(date:))
    )
  }

  func makeNotification(
    reason: String,
    token: String,
    authorDID: String = "did:plc:spammer1",
    labels: [ComAtprotoLabelDefs.Label]? = nil,
    following: Bool = false
  ) throws -> AppBskyNotificationListNotifications.Notification {
    let viewer: AppBskyActorDefs.ViewerState? =
      following
      ? AppBskyActorDefs.ViewerState(
        following: try ATProtocolURI(uriString: "at://\(Self.viewerDID)/app.bsky.graph.follow/\(token)")
      )
      : nil
    let author = AppBskyActorDefs.ProfileView(
      did: try DID(didString: authorDID),
      handle: try Handle(handleString: "\(token).bsky.social"),
      displayName: "Account \(token)",
      viewer: viewer,
      labels: labels
    )
    return AppBskyNotificationListNotifications.Notification(
      uri: try ATProtocolURI(uriString: "at://\(authorDID)/app.bsky.feed.post/\(token)"),
      cid: CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")),
      author: author,
      reason: reason,
      reasonSubject: nil,
      record: .data(.object([:])),
      isRead: false,
      indexedAt: ATProtocolDate(date: Self.referenceNow)
    )
  }

  // MARK: - Hydrator Batching, TTL Cache & Fail-Open

  @Test("getSpamLabels chunks by 100 DIDs and honors positive/negative TTL cache")
  func hydratorBatchingAndTTLCache() async throws {
    let clock = MutableClock(Self.referenceNow)
    let hydrator = CatbirdSpamLabelHydrator(positiveTTL: 600, negativeTTL: 300, now: { clock.now })
    let recorder = BatchRecorder()
    let spamDID = "did:plc:actor000"
    let cleanDID = "did:plc:actor001"
    let followSpam = try makeLabel(
      val: "follow-spam",
      uri: spamDID,
      exp: Self.referenceNow.addingTimeInterval(3_600)
    )
    await recorder.setLabels([spamDID: [followSpam]])

    var dids = (0..<250).map { String(format: "did:plc:actor%03d", $0) }
    dids.append(contentsOf: [spamDID.uppercased(), "not-a-did", ""])

    let first = await hydrator.getSpamLabels(dids: dids) { try await recorder.fetch($0) }
    #expect(await recorder.batches.map(\.count).sorted(by: >) == [100, 100, 50])
    #expect(first[spamDID]?.map(\.val) == ["follow-spam"])
    #expect(first[cleanDID] == nil)

    clock.advance(by: 120)
    let cached = await hydrator.getSpamLabels(dids: [spamDID, cleanDID]) { try await recorder.fetch($0) }
    #expect(cached[spamDID]?.map(\.val) == ["follow-spam"])
    #expect(await recorder.batches.count == 3)

    clock.advance(by: 185)
    _ = await hydrator.getSpamLabels(dids: [spamDID, cleanDID]) { try await recorder.fetch($0) }
    #expect(await recorder.batches.count == 4)
    #expect(await recorder.batches.last == [cleanDID])
  }

  @Test("getSpamLabels fails open on network errors without poisoning negative cache")
  func hydratorFailsOpenWithoutNegativeCachePoison() async throws {
    let hydrator = CatbirdSpamLabelHydrator(positiveTTL: 600, negativeTTL: 300, now: { Self.referenceNow })
    let recorder = BatchRecorder()
    let failingDID = "did:plc:offlinebot"

    await recorder.setShouldThrow(true)
    let failed = await hydrator.getSpamLabels(dids: [failingDID]) { try await recorder.fetch($0) }
    #expect(failed.isEmpty)
    #expect(await hydrator.cachedLabels(for: failingDID) == nil)

    await recorder.setShouldThrow(false)
    let recoveredLabel = try makeLabel(val: "solicitation-funnel", uri: failingDID)
    await recorder.setLabels([failingDID: [recoveredLabel]])
    let recovered = await hydrator.getSpamLabels(dids: [failingDID]) { try await recorder.fetch($0) }
    #expect(recovered[failingDID]?.map(\.val) == ["solicitation-funnel"])
  }

  @Test("A removed label clears a held warning, and a failed lookup keeps it")
  func answersReplaceHeldLabels() async throws {
    let clock = MutableClock(Self.referenceNow)
    let hydrator = CatbirdSpamLabelHydrator(now: { clock.now })
    let recorder = BatchRecorder()
    let did = "did:plc:labeledsender"
    let label = try makeLabel(val: "impostor-staff", uri: did)
    await recorder.setLabels([did: [label]])

    func refresh(_ held: [String: [ComAtprotoLabelDefs.Label]]) async -> [String: [ComAtprotoLabelDefs.Label]] {
      _ = await hydrator.getSpamLabels(dids: [did]) { try await recorder.fetch($0) }
      return CatbirdSpamLabelHydrator.merging(await hydrator.cachedAnswers(for: [did]), into: held)
    }

    let labeled = await refresh([:])
    #expect(labeled[did]?.map(\.val) == ["impostor-staff"])

    clock.advance(by: CatbirdSpamLabelHydrator.defaultPositiveTTL + 1)
    await recorder.setShouldThrow(true)
    let afterFailure = await refresh(labeled)
    #expect(afterFailure[did]?.map(\.val) == ["impostor-staff"])

    await recorder.setShouldThrow(false)
    await recorder.setLabels([:])
    let afterRemoval = await refresh(afterFailure)
    #expect(afterRemoval.isEmpty)
  }

  @Test("Decodes blue.catbird.intel.getSpamLabels wire JSON contract and merges without duplicates")
  func wireContractDecodingAndDedupMerge() throws {
    let json = """
      {
        "labels": [
          {
            "ver": 1,
            "src": "did:web:intel.catbird.blue",
            "uri": "did:plc:wirebot1",
            "val": "follow-spam",
            "cts": "2026-12-15T20:00:00.000Z",
            "exp": "2026-12-29T20:00:00.000Z"
          }
        ]
      }
      """
    let decoded = try JSONDecoder().decode(CatbirdSpamLabelsOutput.self, from: Data(json.utf8))
    #expect(decoded.labels.count == 1)
    #expect(decoded.labels.first?.src.didString() == Self.intelDID)
    #expect(decoded.labels.first?.val == "follow-spam")

    let grouped = CatbirdSpamLabelHydrator.groupLabelsByActorDID(decoded.labels)
    let profile = try AutomatedFunnelTestFixtures.makeProfile(did: "did:plc:wirebot1", labels: decoded.labels)
    let hydrated = CatbirdSpamLabelHydrator.hydrateProfile(profile, labelsByDID: grouped)
    #expect(hydrated.labels?.count == 1)
  }

  // MARK: - All 6 Labels & AccountLabelPresentation

  @Test(
    "AccountLabelPresentation exposes friendly names, descriptions, and warning pills for all 6 Catbird labels",
    arguments: [
      ("automated-funnel", "Automated Promo Funnel"),
      ("follow-spam", "Follow Spam"),
      ("solicitation-funnel", "Solicitation Funnel"),
      ("cloaked-reply", "Cloaked Reply"),
      ("mention-spam", "Mention Spam"),
      ("compromised-account", "Possibly Compromised")
    ]
  )
  func allSixCatbirdLabelPresentations(val: String, expectedName: String) throws {
    let subject = "did:plc:target1"
    let label = try makeLabel(val: val, uri: subject, cts: Date(), exp: Date().addingTimeInterval(3_600))
    let info = AccountLabelPresentation(label: label, labeler: nil)

    #expect(info.name == expectedName)
    #expect(info.description != nil)
    #expect(info.issuer == "Catbird Anti-Spam")
    #expect(info.severity == .warning)

    let visible = AccountLabelPresentation.accountLabels([label], subjectDID: subject, subscribedIssuers: [])
    #expect(visible.map(\.val) == [val])

    let negation = try makeLabel(val: val, uri: subject, neg: true, cts: Date())
    let afterNeg = AccountLabelPresentation.accountLabels(
      [label, negation],
      subjectDID: subject,
      subscribedIssuers: []
    )
    #expect(afterNeg.isEmpty)
  }

  // MARK: - V10 follow-spam Scope & Thread Sinking
}

extension CatbirdSpamLabelVisibilityTests {

  @Test("follow-spam filters follow notifications/pushes but never hides replies")
  func followSpamAppliesOnlyToFollowNotifications() throws {
    #expect(NotificationSpamShield.spamLabelValues.contains("follow-spam"))
    #expect(NotificationSpamShield.spamLabelApplies("follow-spam", toNotificationReason: "follow"))
    #expect(!NotificationSpamShield.spamLabelApplies("follow-spam", toNotificationReason: "reply"))

    let followPush = NotificationSpamShield.evaluatePushUserInfo([
      "reason": "follow", "actorDid": "did:plc:followbot", "labels": ["follow-spam"]
    ])
    let replyPush = NotificationSpamShield.evaluatePushUserInfo([
      "reason": "reply", "actorDid": "did:plc:followbot", "labels": ["follow-spam"]
    ])
    #expect(followPush.signal == .spamLabel("follow-spam"))
    #expect(!replyPush.isSuppressed)

    let followLabel = try makeLabel(
      val: "follow-spam",
      uri: "did:plc:followbot",
      exp: Self.referenceNow.addingTimeInterval(3_600)
    )
    var prefs = NotificationPreferences()
    prefs.filterSuspectedSpam = true

    let followNotif = try makeNotification(
      reason: "follow",
      token: "f1",
      authorDID: "did:plc:followbot",
      labels: [followLabel]
    )
    let replyNotif = try makeNotification(
      reason: "reply",
      token: "r1",
      authorDID: "did:plc:followbot",
      labels: [followLabel]
    )
    #expect(!NotificationListVisibilityPolicy.allows(followNotif, preferences: prefs, now: Self.referenceNow))
    #expect(NotificationListVisibilityPolicy.allows(replyNotif, preferences: prefs, now: Self.referenceNow))
  }

  @Test("Thread reply sinking covers the 5 reply/account spam labels and never hides follow-spam")
  func threadReplySinkingCoversFiveSpamLabelsAndExcludesFollowSpam() throws {
    let followLabel = try makeLabel(
      val: "follow-spam",
      uri: "did:plc:followbot",
      exp: Self.referenceNow.addingTimeInterval(3_600)
    )
    let followSpamPost = try AutomatedFunnelTestFixtures.makePost(
      .init(rkey: "fp1", authorDID: "did:plc:followbot", authorLabels: [followLabel])
    )
    #expect(
      !AutomatedFunnelLabelPolicy.shouldSinkThreadReply(
        post: followSpamPost,
        policy: AutomatedFunnelTestFixtures.policy(),
        now: Self.referenceNow
      )
    )

    let sinkable = [
      "automated-funnel",
      "solicitation-funnel",
      "cloaked-reply",
      "mention-spam",
      "compromised-account"
    ]
    for labelVal in sinkable {
      let sinkLabel = try makeLabel(
        val: labelVal,
        uri: "did:plc:spambot",
        exp: Self.referenceNow.addingTimeInterval(3_600)
      )
      let spamPost = try AutomatedFunnelTestFixtures.makePost(
        .init(rkey: "sp-\(labelVal)", authorDID: "did:plc:spambot", authorLabels: [sinkLabel])
      )
      #expect(
        AutomatedFunnelLabelPolicy.shouldSinkThreadReply(
          post: spamPost,
          policy: AutomatedFunnelTestFixtures.policy(),
          now: Self.referenceNow
        ),
        "Expected \(labelVal) reply to sink"
      )
    }
  }

  // MARK: - Notifications Hydration & Inspectable Folded Spam Drawer

  @Test("NotificationsViewModel hydrates Catbird spam labels and exposes caught notifications in foldedSpam")
  @MainActor
  func notificationsViewModelHydratesAndFoldsWithReasons() async throws {
    let followBotDID = "did:plc:followbot99"
    let promoBotDID = "did:plc:promobot99"
    let humanDID = "did:plc:human99"

    let notifications = [
      try makeNotification(reason: "follow", token: "fb1", authorDID: followBotDID),
      try makeNotification(reason: "reply", token: "fbr1", authorDID: followBotDID),
      try makeNotification(reason: "mention", token: "pm1", authorDID: promoBotDID),
      try makeNotification(reason: "like", token: "hl1", authorDID: humanDID)
    ]
    let followSpamLabel = try makeLabel(
      val: "follow-spam",
      uri: followBotDID,
      cts: Date(),
      exp: Date().addingTimeInterval(3_600)
    )
    let promoLabel = try makeLabel(
      val: "solicitation-funnel",
      uri: promoBotDID,
      cts: Date(),
      exp: Date().addingTimeInterval(3_600)
    )

    let viewModel = NotificationsViewModel(
      client: nil,
      notificationManager: nil,
      moderationPolicy: AutomatedFunnelTestFixtures.policy(),
      pageLoader: { _, _ in
        (200, AppBskyNotificationListNotifications.Output(cursor: nil, notifications: notifications))
      },
      spamLabelFetcher: { _ in
        [followBotDID: [followSpamLabel], promoBotDID: [promoLabel]]
      }
    )

    await viewModel.loadNotifications()
    await viewModel.waitForSpamHydration()

    let visibleReasons = viewModel.groupedNotifications.flatMap(\.notifications).map(\.reason).sorted()
    #expect(visibleReasons == ["like", "reply"])
    #expect(viewModel.foldedSpamCount == 2)
    #expect(Set(viewModel.foldedSpamReasonSummary) == ["Follow Spam", "Solicitation Funnel"])
  }

  // MARK: - Path 2 Forward-Compatible acceptLabelers

  @Test("PreferencesManager.acceptLabelers appends intel.catbird.blue when filterSuspectedSpam is enabled")
  func acceptLabelersIncludesCatbirdSpamLabelerWhenEnabled() {
    let defaultLabelers = PreferencesManager.acceptLabelers(subscribedDIDs: [])
    #expect(defaultLabelers.map { $0.did.didString() } == [ModerationPrefs.blueskyModerationDID])

    let enabledLabelers = PreferencesManager.acceptLabelers(
      subscribedDIDs: [],
      includeCatbirdSpamLabeler: true
    )
    #expect(
      enabledLabelers.map { $0.did.didString() } == [
        ModerationPrefs.blueskyModerationDID,
        AutomatedFunnelLabelPolicy.primaryLabelerDID
      ]
    )
    #expect(enabledLabelers.map(\.redact) == [true, false])

    let many = (0..<25).map { "did:plc:sublabeler\($0)" }
    let capped = PreferencesManager.acceptLabelers(subscribedDIDs: many, includeCatbirdSpamLabeler: true)
    #expect(capped.count == 20)
    #expect(capped.first?.redact == true)
  }
}
