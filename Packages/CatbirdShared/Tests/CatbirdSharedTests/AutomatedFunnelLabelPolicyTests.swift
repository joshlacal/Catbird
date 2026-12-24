import CatbirdShared
import Foundation
import Testing

@Suite("AutomatedFunnelLabelPolicy (CatbirdShared)")
struct AutomatedFunnelLabelPolicyTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func makeLabel(
    src: String = AutomatedFunnelLabelPolicy.primaryLabelerDID,
    uri: String = "did:plc:bot1",
    val: String = AutomatedFunnelLabelPolicy.labelValue,
    neg: Bool = false,
    exp: Date? = nil
  ) -> AutomatedFunnelLabelRecord {
    AutomatedFunnelLabelRecord(src: src, uri: uri, val: val, neg: neg, exp: exp)
  }

  @Test("Detects active label from intel.catbird.blue and subscribed labelers only")
  func activeAndTrustRules() {
    let active = makeLabel(exp: now.addingTimeInterval(14 * 86_400))
    #expect(AutomatedFunnelLabelPolicy.hasActiveLabel(in: [active], now: now))

    let expired = makeLabel(exp: now.addingTimeInterval(-1))
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [expired], now: now))

    let thirdParty = makeLabel(src: "did:plc:thirdparty")
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [thirdParty], now: now))
    #expect(
      AutomatedFunnelLabelPolicy.hasActiveLabel(
        in: [thirdParty],
        context: AutomatedFunnelEvaluationContext(subscribedLabelerDIDs: ["did:plc:thirdparty"]),
        now: now
      )
    )
  }

  @Test("Honors active negation while ignoring expired negation labels")
  func negationAndExpiredNegationRules() {
    let active = makeLabel(exp: now.addingTimeInterval(14 * 86_400))
    let negated = makeLabel(neg: true)
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [active, negated], now: now))

    let expiredNegation = makeLabel(neg: true, exp: now.addingTimeInterval(-1))
    let boundaryNegation = makeLabel(neg: true, exp: now)
    let futureNegation = makeLabel(neg: true, exp: now.addingTimeInterval(60))
    #expect(AutomatedFunnelLabelPolicy.hasActiveLabel(in: [active, expiredNegation], now: now))
    #expect(AutomatedFunnelLabelPolicy.hasActiveLabel(in: [active, boundaryNegation], now: now))
    #expect(!AutomatedFunnelLabelPolicy.hasActiveLabel(in: [active, futureNegation], now: now))
  }

  @Test("Thread reply predicate exempts followed authors and viewer self")
  func threadReplyExemptions() {
    let active = makeLabel()
    #expect(
      AutomatedFunnelLabelPolicy.shouldSinkThreadReply(
        authorDID: "did:plc:bot1",
        authorLabels: [active],
        postLabels: [],
        viewerDID: "did:plc:viewer",
        isAuthorFollowedByViewer: false,
        now: now
      )
    )
    #expect(
      !AutomatedFunnelLabelPolicy.shouldSinkThreadReply(
        authorDID: "did:plc:bot1",
        authorLabels: [active],
        postLabels: [],
        viewerDID: "did:plc:viewer",
        isAuthorFollowedByViewer: true,
        now: now
      )
    )
    #expect(
      !AutomatedFunnelLabelPolicy.shouldSinkThreadReply(
        authorDID: "did:plc:viewer",
        authorLabels: [active],
        postLabels: [],
        viewerDID: "did:plc:viewer",
        isAuthorFollowedByViewer: false,
        now: now
      )
    )
  }

  @Test("Profile bio callout predicate exempts followed accounts and viewer self")
  func profileCalloutExemptions() {
    let active = makeLabel()
    #expect(
      AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(
        profileDID: "did:plc:bot1",
        labels: [active],
        viewerDID: "did:plc:viewer",
        isCurrentUser: false,
        isFollowedByViewer: false,
        now: now
      )
    )
    #expect(
      !AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(
        profileDID: "did:plc:bot1",
        labels: [active],
        viewerDID: "did:plc:viewer",
        isCurrentUser: false,
        isFollowedByViewer: true,
        now: now
      )
    )
    #expect(
      !AutomatedFunnelLabelPolicy.shouldShowProfileBioCallout(
        profileDID: "did:plc:viewer",
        labels: [active],
        viewerDID: "did:plc:viewer",
        isCurrentUser: false,
        isFollowedByViewer: false,
        now: now
      )
    )
  }

  @Test("impostor-staff surfaces profile callouts at top priority without sinking thread replies")
  func impostorStaffPolicy() {
    let impostor = makeLabel(uri: "did:plc:impostor1", val: "impostor-staff", exp: now.addingTimeInterval(86_400))
    let followSpam = makeLabel(uri: "did:plc:impostor1", val: "follow-spam", exp: now.addingTimeInterval(86_400))

    #expect(AutomatedFunnelLabelPolicy.allCatbirdSpamLabelValues.contains("impostor-staff"))
    #expect(!AutomatedFunnelLabelPolicy.threadSunkSpamLabelValues.contains("impostor-staff"))

    let callouts = AutomatedFunnelLabelPolicy.activeProfileCalloutSpamLabels(
      profileDID: "did:plc:impostor1",
      labels: [followSpam, impostor],
      viewerDID: "did:plc:viewer",
      isCurrentUser: false,
      isFollowedByViewer: false,
      now: now
    )
    #expect(callouts == ["impostor-staff", "follow-spam"])

    #expect(
      !AutomatedFunnelLabelPolicy.shouldSinkThreadReply(
        authorDID: "did:plc:impostor1",
        authorLabels: [impostor],
        postLabels: [],
        viewerDID: "did:plc:viewer",
        isAuthorFollowedByViewer: false,
        now: now
      )
    )
  }
}
