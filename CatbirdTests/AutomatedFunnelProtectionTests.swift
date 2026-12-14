import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Automated-funnel label protection")
struct AutomatedFunnelProtectionTests {
  private typealias Fix = AutomatedFunnelTestFixtures

  // MARK: - Label Detection, Negation, Expiry & Trust

  @Test("Detects active label from intel.catbird.blue and subscribed labelers only")
  func detectsTrustedActiveLabel() throws {
    let subject = "did:plc:funnelbot1"
    let intelLabel = try Fix.label(uri: subject, src: Fix.intelLabelerDID)
    #expect(AutomatedFunnelLabelPolicy.hasActiveLabel(in: [intelLabel], policy: Fix.policy(), now: Fix.referenceNow))

    let normalized = AutomatedFunnelLabelRecord(
      src: "DID:WEB:INTEL.CATBIRD.BLUE",
      uri: subject,
      val: " Automated-Funnel "
    )
    #expect(AutomatedFunnelLabelPolicy.hasActiveLabel(in: [normalized], now: Fix.referenceNow))

    let customLabel = try Fix.label(uri: subject, src: Fix.customLabelerDID)
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [customLabel], policy: Fix.policy(), now: Fix.referenceNow))
    #expect(
      AutomatedFunnelLabelPolicy.hasActiveLabel(
        in: [customLabel],
        policy: Fix.policy(labelerDIDs: [Fix.customLabelerDID]),
        now: Fix.referenceNow
      )
    )

    let otherLabel = try Fix.label(val: "bot", uri: subject, src: Fix.intelLabelerDID)
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [otherLabel], policy: Fix.policy(), now: Fix.referenceNow))
  }

  @Test("Honors active negation while ignoring expired negations and respecting expiry")
  func honorsNegationAndExpiry() throws {
    let subject = "did:plc:funnelbot2"
    let now = Fix.referenceNow
    let positive = try Fix.label(uri: subject, src: Fix.intelLabelerDID)
    let negation = try Fix.label(uri: subject, src: Fix.intelLabelerDID, neg: true)
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [positive, negation], policy: Fix.policy(), now: now))

    let expiredNeg = try Fix.label(uri: subject, neg: true, exp: now.addingTimeInterval(-1))
    let boundaryNeg = try Fix.label(uri: subject, neg: true, exp: now)
    let futureNeg = try Fix.label(uri: subject, neg: true, exp: now.addingTimeInterval(600))
    #expect(AutomatedFunnelLabelPolicy.hasActiveLabel(in: [positive, expiredNeg], policy: Fix.policy(), now: now))
    #expect(AutomatedFunnelLabelPolicy.hasActiveLabel(in: [positive, boundaryNeg], policy: Fix.policy(), now: now))
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [positive, futureNeg], policy: Fix.policy(), now: now))

    let customActive = try Fix.label(uri: subject, src: Fix.customLabelerDID)
    #expect(
      AutomatedFunnelLabelPolicy.hasActiveLabel(
        in: [positive, negation, customActive],
        policy: Fix.policy(labelerDIDs: [Fix.customLabelerDID]),
        now: now
      )
    )

    let expired = try Fix.label(uri: subject, exp: now.addingTimeInterval(-1))
    let boundary = try Fix.label(uri: subject, exp: now)
    let future = try Fix.label(uri: subject, exp: now.addingTimeInterval(3600))
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [expired], policy: Fix.policy(), now: now))
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [boundary], policy: Fix.policy(), now: now))
    #expect(AutomatedFunnelLabelPolicy.hasActiveLabel(in: [future], policy: Fix.policy(), now: now))
  }

  @Test("Respects explicit user ignore preferences for automated-funnel")
  func respectsUserIgnorePreferences() throws {
    let subject = "did:plc:funnelbot3"
    let intelLabel = try Fix.label(uri: subject, src: Fix.intelLabelerDID)
    let intelDID = try DID(didString: Fix.intelLabelerDID)

    let ignoredPerLabeler = Fix.policy(
      labelerDIDs: [Fix.intelLabelerDID],
      labelPrefs: [
        ContentLabelPreference(
          labelerDid: intelDID,
          label: AutomatedFunnelLabelPolicy.labelValue,
          visibility: "ignore"
        )
      ]
    )
    #expect(
      !AutomatedFunnelLabelPolicy.hasActiveLabel(in: [intelLabel], policy: ignoredPerLabeler, now: Fix.referenceNow))

    let ignoredGlobally = Fix.policy(
      labelPrefs: [
        ContentLabelPreference(
          labelerDid: nil,
          label: AutomatedFunnelLabelPolicy.labelValue,
          visibility: "ignore"
        )
      ]
    )
    #expect(
      !AutomatedFunnelLabelPolicy.hasActiveLabel(in: [intelLabel], policy: ignoredGlobally, now: Fix.referenceNow))
  }

  // MARK: - Viewer-Follows & Self Exemptions

  @Test("Thread reply sinking exempts viewer-followed authors and viewer self")
  func threadReplyExemptions() throws {
    let botDID = "did:plc:botauthor1"
    let now = Fix.referenceNow
    let authorLabel = try Fix.label(uri: botDID)

    let unfollowed = try Fix.makePost(.init(rkey: "r1", authorDID: botDID, authorLabels: [authorLabel]))
    #expect(AutomatedFunnelLabelPolicy.shouldSinkThreadReply(post: unfollowed, policy: Fix.policy(), now: now))

    let postURI = try Fix.uri("r2", did: botDID).uriString()
    let postLabeled = try Fix.makePost(.init(rkey: "r2", authorDID: botDID, postLabels: [try Fix.label(uri: postURI)]))
    #expect(AutomatedFunnelLabelPolicy.shouldSinkThreadReply(post: postLabeled, policy: Fix.policy(), now: now))

    let followed = try Fix.makePost(
      .init(
        rkey: "r3",
        authorDID: botDID,
        authorLabels: [authorLabel],
        postLabels: [try Fix.label(uri: try Fix.uri("r3", did: botDID).uriString())],
        isFollowedByViewer: true
      )
    )
    #expect(!AutomatedFunnelLabelPolicy.shouldSinkThreadReply(post: followed, policy: Fix.policy(), now: now))

    let selfReply = try Fix.makePost(
      .init(rkey: "r4", authorDID: Fix.viewerDID, authorLabels: [try Fix.label(uri: Fix.viewerDID)])
    )
    #expect(!AutomatedFunnelLabelPolicy.shouldSinkThreadReply(post: selfReply, policy: Fix.policy(), now: now))
  }

  @Test("Profile bio callout requires active label and exempts self and followed accounts")
  func profileCalloutPredicate() throws {
    let botDID = "did:plc:profilebot1"
    let now = Fix.referenceNow
    let active = try Fix.label(uri: botDID)

    let unlabeled = try Fix.makeProfile(did: botDID, labels: nil)
    #expect(!AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(profile: unlabeled, policy: Fix.policy(), now: now))

    let activeUnfollowed = try Fix.makeProfile(did: botDID, labels: [active], isFollowedByViewer: false)
    #expect(
      AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(profile: activeUnfollowed, policy: Fix.policy(), now: now))

    let activeFollowed = try Fix.makeProfile(did: botDID, labels: [active], isFollowedByViewer: true)
    #expect(
      !AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(profile: activeFollowed, policy: Fix.policy(), now: now))

    let ownByDID = try Fix.makeProfile(did: Fix.viewerDID, labels: [try Fix.label(uri: Fix.viewerDID)])
    #expect(!AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(profile: ownByDID, policy: Fix.policy(), now: now))

    let ownByFlag = try Fix.makeProfile(did: botDID, labels: [active])
    #expect(
      !AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(
        profile: ownByFlag,
        policy: Fix.policy(),
        isCurrentUser: true,
        now: now
      )
    )

    let negated = try Fix.makeProfile(did: botDID, labels: [active, try Fix.label(uri: botDID, neg: true)])
    #expect(!AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(profile: negated, policy: Fix.policy(), now: now))

    let expired = try Fix.makeProfile(
      did: botDID, labels: [try Fix.label(uri: botDID, exp: now.addingTimeInterval(-30))])
    #expect(!AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(profile: expired, policy: Fix.policy(), now: now))
  }
}

@Suite("Automated-funnel thread sinking")
struct AutomatedFunnelThreadSinkingTests {
  private typealias Fix = AutomatedFunnelTestFixtures

  @Test(
    "Human replies render first; automated-funnel replies sink behind disclosure and toggle inline",
    arguments: [ThreadLayoutMode.linear, .tree]
  )
  func threadReplySinkingOrderAndToggle(mode: ThreadLayoutMode) throws {
    let anchor = try Fix.makePost(.init(rkey: "anchor", authorDID: "did:plc:opauthor"))
    let opCont = try Fix.makePost(.init(rkey: "op1", authorDID: "did:plc:opauthor", parent: anchor.uri))
    let bot1 = try Fix.makePost(
      .init(
        rkey: "bot1", authorDID: "did:plc:bot1", parent: anchor.uri,
        authorLabels: [try Fix.label(uri: "did:plc:bot1")]))
    let human1 = try Fix.makePost(.init(rkey: "human1", authorDID: "did:plc:human1", parent: anchor.uri))
    let followedBot = try Fix.makePost(
      .init(
        rkey: "fbot", authorDID: "did:plc:followedbot", parent: anchor.uri,
        authorLabels: [try Fix.label(uri: "did:plc:followedbot")], isFollowedByViewer: true))
    let bot2 = try Fix.makePost(
      .init(
        rkey: "bot2", authorDID: "did:plc:bot2", parent: anchor.uri,
        authorLabels: [try Fix.label(uri: "did:plc:bot2")]))
    let replyToBot2 = try Fix.makePost(
      .init(rkey: "bot2reply", authorDID: "did:plc:human2", parent: bot2.uri, root: anchor.uri))
    let human2 = try Fix.makePost(.init(rkey: "human2", authorDID: "did:plc:human2", parent: anchor.uri))

    let items = [
      Fix.threadItem(anchor, depth: 0), Fix.threadItem(bot1, depth: 1),
      Fix.threadItem(human1, depth: 1), Fix.threadItem(opCont, depth: 1, opThread: true),
      Fix.threadItem(followedBot, depth: 1), Fix.threadItem(bot2, depth: 1),
      Fix.threadItem(replyToBot2, depth: 2), Fix.threadItem(human2, depth: 1)
    ].map { ThreadRowBuilder.Item($0, moderationPolicy: Fix.policy(), now: Fix.referenceNow) }

    let expectedVisible = [
      anchor.uri.uriString(), opCont.uri.uriString(),
      human1.uri.uriString(), followedBot.uri.uriString(), human2.uri.uriString()
    ]
    let collapsed = ThreadRowBuilder.build(items: items, mode: mode, maxIndentLevels: 5)
    #expect(collapsed.map(\.id) == expectedVisible + [ThreadRowBuilder.automatedFunnelDisclosureID])
    #expect(collapsed.last?.kind == .automatedFunnelDisclosure(count: 2, isExpanded: false))

    let expanded = ThreadRowBuilder.build(
      items: items, mode: mode, maxIndentLevels: 5, isAutomatedFunnelRepliesExpanded: true)
    #expect(
      expanded.map(\.id)
        == expectedVisible + [
          ThreadRowBuilder.automatedFunnelDisclosureID,
          bot1.uri.uriString(), bot2.uri.uriString(), replyToBot2.uri.uriString()
        ])
    #expect(expanded[5].kind == .automatedFunnelDisclosure(count: 2, isExpanded: true))
  }

  @Test(
    "Unfollowed automated-funnel OP-thread reply sinks behind disclosure; followed OP stays pinned",
    arguments: [ThreadLayoutMode.linear, .tree]
  )
  func funnelStatusOverridesOpThreadPinning(mode: ThreadLayoutMode) throws {
    let botOP = "did:plc:botop"
    let label = try Fix.label(uri: botOP)
    let anchor = try Fix.makePost(.init(rkey: "anchor", authorDID: botOP, authorLabels: [label]))
    let botOPReply = try Fix.makePost(
      .init(rkey: "opreply", authorDID: botOP, parent: anchor.uri, authorLabels: [label]))
    let humanReply = try Fix.makePost(.init(rkey: "human1", authorDID: "did:plc:humanreader", parent: anchor.uri))

    let items = [
      Fix.threadItem(anchor, depth: 0),
      Fix.threadItem(botOPReply, depth: 1, opThread: true),
      Fix.threadItem(humanReply, depth: 1)
    ].map { ThreadRowBuilder.Item($0, moderationPolicy: Fix.policy(), now: Fix.referenceNow) }

    let collapsed = ThreadRowBuilder.build(items: items, mode: mode, maxIndentLevels: 5)
    #expect(
      collapsed.map(\.id) == [
        anchor.uri.uriString(), humanReply.uri.uriString(), ThreadRowBuilder.automatedFunnelDisclosureID
      ])
    #expect(collapsed.last?.kind == .automatedFunnelDisclosure(count: 1, isExpanded: false))

    let expanded = ThreadRowBuilder.build(
      items: items, mode: mode, maxIndentLevels: 5, isAutomatedFunnelRepliesExpanded: true)
    #expect(
      expanded.map(\.id)
        == [
          anchor.uri.uriString(), humanReply.uri.uriString(), ThreadRowBuilder.automatedFunnelDisclosureID,
          botOPReply.uri.uriString()
        ]
    )

    let followedOPReply = try Fix.makePost(
      .init(rkey: "fop", authorDID: botOP, parent: anchor.uri, authorLabels: [label], isFollowedByViewer: true)
    )
    let followedItems = [
      Fix.threadItem(anchor, depth: 0),
      Fix.threadItem(humanReply, depth: 1),
      Fix.threadItem(followedOPReply, depth: 1, opThread: true)
    ].map { ThreadRowBuilder.Item($0, moderationPolicy: Fix.policy(), now: Fix.referenceNow) }

    let followedRows = ThreadRowBuilder.build(items: followedItems, mode: mode, maxIndentLevels: 5)
    #expect(
      followedRows.map(\.id) == [anchor.uri.uriString(), followedOPReply.uri.uriString(), humanReply.uri.uriString()])
  }

  @Test(
    "Nested automated-funnel sibling replies sink below normal sibling replies under their parent",
    arguments: [ThreadLayoutMode.linear, .tree]
  )
  func nestedSiblingSinking(mode: ThreadLayoutMode) throws {
    let anchor = try Fix.makePost(.init(rkey: "anchor", authorDID: "did:plc:op"))
    let parentHuman = try Fix.makePost(.init(rkey: "h1", authorDID: "did:plc:h1", parent: anchor.uri))
    let nestedBot = try Fix.makePost(
      .init(
        rkey: "nestedbot",
        authorDID: "did:plc:botnested",
        parent: parentHuman.uri,
        root: anchor.uri,
        authorLabels: [try Fix.label(uri: "did:plc:botnested")]
      )
    )
    let nestedHuman = try Fix.makePost(
      .init(rkey: "nestedhuman", authorDID: "did:plc:h2", parent: parentHuman.uri, root: anchor.uri))

    let items = [
      Fix.threadItem(anchor, depth: 0),
      Fix.threadItem(parentHuman, depth: 1),
      Fix.threadItem(nestedBot, depth: 2),
      Fix.threadItem(nestedHuman, depth: 2)
    ].map { ThreadRowBuilder.Item($0, moderationPolicy: Fix.policy(), now: Fix.referenceNow) }

    let rows = ThreadRowBuilder.build(items: items, mode: mode, maxIndentLevels: 5)
    #expect(
      rows.map(\.id) == [
        anchor.uri.uriString(), parentHuman.uri.uriString(), nestedHuman.uri.uriString(), nestedBot.uri.uriString()
      ])
  }

  @Test("Reply sinking coexists cleanly with PR #445 collapsedCycle guard and anchor-first extraction")
  func coexistsWithCollapsedCycleGuard() throws {
    let cycleURI = try Fix.uri("selfcycle", did: "did:plc:cycle")
    let cyclePost = try Fix.makePost(
      .init(rkey: "selfcycle", authorDID: "did:plc:cycle", parent: cycleURI, root: cycleURI))
    let botReply = try Fix.makePost(
      .init(
        rkey: "botreply",
        authorDID: "did:plc:bot1",
        parent: cycleURI,
        root: cycleURI,
        authorLabels: [try Fix.label(uri: "did:plc:bot1")]
      )
    )
    let humanReply = try Fix.makePost(
      .init(rkey: "humanreply", authorDID: "did:plc:human1", parent: cycleURI, root: cycleURI))

    let items = [
      Fix.threadItem(cyclePost, depth: -1, moreParents: true),
      Fix.threadItem(cyclePost, depth: 0),
      Fix.threadItem(botReply, depth: 1),
      Fix.threadItem(humanReply, depth: 1)
    ].map { ThreadRowBuilder.Item($0, moderationPolicy: Fix.policy(), now: Fix.referenceNow) }

    #expect(ThreadRowBuilder.hasCyclicParentChain(in: items))
    let rows = ThreadRowBuilder.build(items: items, mode: .tree, maxIndentLevels: 5, showsOtherRepliesPrompt: true)
    #expect(
      rows.map(\.kind)
        == [
          .collapsedCycle(collapsedCount: 1), .anchor, .reply, .automatedFunnelDisclosure(count: 1, isExpanded: false),
          .showOtherReplies
        ]
    )
    #expect(rows[1].id == cycleURI.uriString())
    #expect(rows[2].id == humanReply.uri.uriString())
    #expect(!rows.contains { $0.kind == .readMoreUp })
  }

  @Test("Disclosure title and profile callout copy match wire contract")
  func disclosureTitleFormatting() {
    #expect(
      AutomatedFunnelLabelPolicy.hiddenRepliesDisclosureTitle(count: 1) == "1 automated promo-funnel reply hidden")
    #expect(
      AutomatedFunnelLabelPolicy.hiddenRepliesDisclosureTitle(count: 3) == "3 automated promo-funnel replies hidden")
    #expect(
      AutomatedFunnelLabelPolicy.profileBioCalloutCopy
        == "Heads up: this account mass-replies across unrelated threads to drive clicks to an external link."
    )
  }
}
