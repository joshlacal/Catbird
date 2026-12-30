import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Moderation services hub")
struct ModerationServicesHubTests {
  @Test("Active service count accounts for Bluesky Moderation, Catbird Anti-Spam, and deduplication")
  func activeServiceCountAccounting() {
    #expect(
      ModerationServicesHub.activeServiceCount(subscribedDIDs: [], catbirdAntiSpamEnabled: false) == 1
    )
    #expect(
      ModerationServicesHub.activeServiceCount(subscribedDIDs: [], catbirdAntiSpamEnabled: true) == 2
    )
    // Explicitly subscribing to Catbird Anti-Spam while filterSuspectedSpam is on must not double-count.
    #expect(
      ModerationServicesHub.activeServiceCount(
        subscribedDIDs: [AutomatedFunnelLabelPolicy.primaryLabelerDID],
        catbirdAntiSpamEnabled: true
      ) == 2
    )
    let nineteen = (0..<19).map { "did:plc:hubtestlabeler\($0)" }
    #expect(
      ModerationServicesHub.activeServiceCount(subscribedDIDs: nineteen, catbirdAntiSpamEnabled: false) == 20
    )
    #expect(
      ModerationServicesHub.activeServiceCount(subscribedDIDs: nineteen, catbirdAntiSpamEnabled: true) == 20
    )
  }

  @Test("20-service cap guards enabling Catbird Anti-Spam and subscribing to third-party services")
  func capGuardsProtectExistingSubscriptions() {
    let eighteen = (0..<18).map { "did:plc:capguardlabeler\($0)" }
    let nineteen = (0..<19).map { "did:plc:capguardlabeler\($0)" }

    #expect(
      ModerationServicesHub.canEnableCatbirdAntiSpam(subscribedDIDs: eighteen, currentlyEnabled: false)
    )
    #expect(
      !ModerationServicesHub.canEnableCatbirdAntiSpam(subscribedDIDs: nineteen, currentlyEnabled: false)
    )
    #expect(
      ModerationServicesHub.canEnableCatbirdAntiSpam(subscribedDIDs: nineteen, currentlyEnabled: true)
    )

    // With Catbird Anti-Spam active and 18 custom labelers, all 20 slots are occupied.
    #expect(
      !ModerationServicesHub.canSubscribe(
        to: "did:plc:capguardnewlabeler",
        subscribedDIDs: eighteen,
        catbirdAntiSpamEnabled: true
      )
    )
    // With Catbird Anti-Spam off and 18 custom labelers, 1 slot remains.
    #expect(
      ModerationServicesHub.canSubscribe(
        to: "did:plc:capguardnewlabeler",
        subscribedDIDs: eighteen,
        catbirdAntiSpamEnabled: false
      )
    )
    // Already-subscribed DIDs remain allowed (idempotent).
    #expect(
      ModerationServicesHub.canSubscribe(
        to: "did:plc:capguardlabeler0",
        subscribedDIDs: nineteen,
        catbirdAntiSpamEnabled: true
      )
    )
  }

  @Test("Direct lookup classifies valid DIDs and domain handles while ignoring partial names")
  func directLookupClassification() {
    #expect(
      ModerationServicesHub.directLookupKind(for: "did:plc:e4elbtctnfqocyfcml6h2lf7")
        == .did("did:plc:e4elbtctnfqocyfcml6h2lf7")
    )
    #expect(
      ModerationServicesHub.directLookupKind(for: "  did:web:intel.catbird.blue  ")
        == .did("did:web:intel.catbird.blue")
    )
    #expect(
      ModerationServicesHub.directLookupKind(for: "@Aimod.Social")
        == .handle("aimod.social")
    )
    #expect(
      ModerationServicesHub.directLookupKind(for: "skywatch.blue")
        == .handle("skywatch.blue")
    )
    #expect(ModerationServicesHub.directLookupKind(for: "ai art") == nil)
    #expect(ModerationServicesHub.directLookupKind(for: "skywatch") == nil)
    #expect(ModerationServicesHub.directLookupKind(for: "   ") == nil)
  }

  @Test("Typeahead actor filter retains only accounts with associated.labeler == true")
  func filterLabelerActorsRetainsOnlyLabelers() throws {
    let regular = try decodeProfile(did: "did:plc:regularaccount1", handle: "user.bsky.social", isLabeler: false)
    let nilAssoc = try decodeProfile(did: "did:plc:regularaccount2", handle: "other.bsky.social", isLabeler: nil)
    let labeler = try decodeProfile(did: "did:plc:labeleraccount1", handle: "mod.bsky.social", isLabeler: true)

    let filtered = ModerationServicesHub.filterLabelerActors([regular, nilAssoc, labeler])
    #expect(filtered.map { $0.did.didString() } == ["did:plc:labeleraccount1"])
  }

  @Test("Suggested services preserve starter order and hide already-subscribed services")
  func visibleSuggestionsExcludeSubscribedAndPreserveOrder() throws {
    let firstDID = try #require(ModerationServicesHub.starterLabelerDIDs.first)
    let secondDID = try #require(ModerationServicesHub.starterLabelerDIDs.dropFirst().first)
    let firstView = try decodeLabelerView(did: firstDID, handle: "first.test")
    let secondView = try decodeLabelerView(did: secondDID, handle: "second.test")
    let blueskyView = try decodeLabelerView(did: ModerationPrefs.blueskyModerationDID, handle: "moderation.bsky.app")
    let catbirdView = try decodeLabelerView(
      did: AutomatedFunnelLabelPolicy.primaryLabelerDID, handle: "intel.catbird.blue"
    )

    let allVisible = ModerationServicesHub.visibleSuggestions(
      from: [secondView, blueskyView, catbirdView, firstView],
      excluding: []
    )
    #expect(allVisible.map { $0.creator.did.didString() } == [firstDID, secondDID])

    let filtered = ModerationServicesHub.visibleSuggestions(
      from: [secondView, firstView],
      excluding: [firstDID]
    )
    #expect(filtered.map { $0.creator.did.didString() } == [secondDID])
  }

  @Test("PickerSearch.reset cancels in-flight search and returns to idle")
  @MainActor
  func pickerSearchResetCancelsAndClearsState() async {
    let search = PickerSearch<String>(pause: .seconds(5))
    search.update("ai") { _ in ["result"] }
    #expect(!search.isIdle)
    #expect(search.query == "ai")

    search.reset()
    #expect(search.isIdle)
    #expect(search.query.isEmpty)
    #expect(search.task == nil)
  }

  @Test("LabelerLabelRowView preserves PR #731 outcome and isSavingRow parameters")
  @MainActor
  func labelerLabelRowViewAcceptsOutcomeAndIsSavingRow() {
    let row = LabelerLabelRow(
      identifier: "spoiler",
      name: "Spoiler",
      description: "Spoils a story.",
      isBuiltin: false,
      control: .selectable(.warn, canWarn: true, source: .service)
    )
    let view = LabelerLabelRowView(
      row: row,
      pending: .hide,
      isSaving: true,
      accessibilityID: "profile.labeler.setting.spoiler",
      outcome: .removedFromFeeds(canRevealMedia: false),
      isSavingRow: true,
      onSelect: { _ in },
      onReset: {}
    )
    #expect(view.outcome == .removedFromFeeds(canRevealMedia: false))
    #expect(view.isSavingRow)
  }

  // MARK: - Helpers

  private func decodeProfile(
    did: String,
    handle: String,
    isLabeler: Bool?
  ) throws -> AppBskyActorDefs.ProfileViewBasic {
    var payload: [String: Any] = ["did": did, "handle": handle]
    if let isLabeler {
      payload["associated"] = ["labeler": isLabeler]
    }
    let data = try JSONSerialization.data(withJSONObject: payload)
    return try JSONDecoder().decode(AppBskyActorDefs.ProfileViewBasic.self, from: data)
  }

  private func decodeLabelerView(
    did: String,
    handle: String
  ) throws -> AppBskyLabelerDefs.LabelerViewDetailed {
    let cid = CID.fromDAGCBOR(Data("hub-test-\(did)".utf8)).string
    let payload: [String: Any] = [
      "$type": "app.bsky.labeler.defs#labelerViewDetailed",
      "uri": "at://\(did)/app.bsky.labeler.service/self",
      "cid": cid,
      "creator": ["did": did, "handle": handle, "displayName": handle],
      "policies": ["labelValues": []],
      "indexedAt": "2026-01-01T00:00:00.000Z"
    ]
    let data = try JSONSerialization.data(withJSONObject: payload)
    return try JSONDecoder().decode(AppBskyLabelerDefs.LabelerViewDetailed.self, from: data)
  }
}
