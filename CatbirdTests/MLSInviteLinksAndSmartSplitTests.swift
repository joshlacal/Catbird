import CatbirdMLSCore
import CryptoKit
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("MLS Invite Links, Smart Split, Upgrade & Card State Tests")
struct MLSInviteLinksAndSmartSplitTests {

  // MARK: - Golden Vectors (`docs/generated-artifacts/chat-invite-link-v1/manifest.json`)

  private static let goldenDidWebFragment =
    "pGFpUBEREREiIkMzhERVVVVVVVVha1ggAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9hc3gZZGlkOndlYjpjaGF0LmNhdGJpcmQuYmx1ZWF2AQ"
  private static let goldenDidPlcFragment =
    "pGFpUGZmZmZ3d0iImZmqqqqqqqpha1gg8OHSw7Sllod4aVpLPC0eDwESIzRFVmd4iZqrvM3e7_Bhc3ggZGlkOnBsYzp6NzJpN2hkeW5tazZyMjJ6MjdoNnR2dXJhdgE"

  @Test("Golden fragment vectors decode identically to manifest.json")
  func goldenFragmentsDecode() throws {
    let web = try MLSInviteLinkPreviewCodec.decodeFragment(
      "https://catbird.blue/join#\(Self.goldenDidWebFragment)"
    )
    #expect(web.inviteLinkId == "11111111-2222-4333-8444-555555555555")
    #expect(web.sequencerDid == "did:web:chat.catbird.blue")
    #expect(web.version == 1)
    #expect(web.inviteSecret == Data(hexString: "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"))

    let plc = try MLSInviteLinkPreviewCodec.decodeFragment(Self.goldenDidPlcFragment)
    #expect(plc.inviteLinkId == "66666666-7777-4888-9999-aaaaaaaaaaaa")
    #expect(plc.sequencerDid == "did:plc:z72i7hdynmk6r22z27h6tvur")
    #expect(plc.version == 1)
  }

  @Test("Golden AES-256-GCM preview vectors (full and minimal) decrypt byte-for-byte")
  func goldenPreviewVectorsDecrypt() throws {
    // Vector 1: preview-full
    let secret1 = try #require(Data(hexString: "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"))
    let linkId1 = try #require(Data(hexString: "11111111222243338444555555555555"))
    let nonce1 = try #require(Data(hexString: "a1a2a3a4a5a6a7a8a9aaabac"))
    let ct1 = try #require(Data(base64Encoded: "0cb+yUYhACb8jQ+wT/6we9+9ddzkD79+K/v2seZFWLeVu9uZ5st4mS38SpdFPqXqfJX4po/SqAeGzejyhnDA/5jroK9DNlySP9VtFX4Tx6TEBDy7HUem5JP/6aKTK++CB9xh6VNCsocvPsmpoAEtr/ubqAX1OMrOyccEACw/ejc3xYI8e+HTM/oFg8A8YNWCBP2UsqzDMYBS03yw15T8K91W0GqnpJ8NtVuc+20KSxI1PnCAaFgQi0Mm8OVi3LDbXsk0UDxn87fPFX1Cf9jq3HGhdrr4am9Fit1ctg=="))

    let derivedKey1 = MLSInviteLinkPreviewCodec.derivePreviewKey(inviteSecret: secret1)
    let key1Bytes = derivedKey1.withUnsafeBytes { Data($0) }
    #expect(key1Bytes == Data(hexString: "7ff11c2329453c661fb8bc8488d72412d532ca805d2382c87346446362cfcdd7"))

    let aad1 = MLSInviteLinkPreviewCodec.buildPreviewAAD(
      inviteLinkIdBytes: linkId1,
      sequencerDid: "did:web:chat.catbird.blue"
    )
    #expect(aad1 == Data(hexString: "434154424952442d434841542d494e564954452d5052455649455700a26c696e766974654c696e6b496450111111112222433384445555555555556c73657175656e63657244696478196469643a7765623a636861742e636174626972642e626c7565"))

    let full = try MLSInviteLinkPreviewCodec.decryptPreview(
      inviteSecret: secret1,
      inviteLinkIdBytes: linkId1,
      sequencerDid: "did:web:chat.catbird.blue",
      nonce: nonce1,
      ciphertextWithTag: ct1
    )
    #expect(full.conversationId == "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
    #expect(full.title == "Weekend Trip 🏔️")
    #expect(full.description == "Planning our cabin weekend and carpool details.")
    #expect(full.inviterHandle == "alice.bsky.social")

    // Vector 2: preview-minimal
    let secret2 = try #require(Data(hexString: "f0e1d2c3b4a5968778695a4b3c2d1e0f0112233445566778899aabbccddeeff0"))
    let linkId2 = try #require(Data(hexString: "66666666777748889999aaaaaaaaaaaa"))
    let nonce2 = try #require(Data(hexString: "0102030405060708090a0b0c"))
    let ct2 = try #require(Data(base64Encoded: "WiaKdvFSAZUU8oupB+QOEgErKAu12R1Lxnf4pUnqjsLCdNAVXUMqP5NVMhfOdildEaLzG9LF0gFh/Z7ImSZtVjstGpO5lbxO4wPbupuASFKGm4m861RLM4l++yj61pmY07iHfyVxfxZr5wTZGKpJ3rU7Y4E="))

    let minimal = try MLSInviteLinkPreviewCodec.decryptPreview(
      inviteSecret: secret2,
      inviteLinkIdBytes: linkId2,
      sequencerDid: "did:plc:z72i7hdynmk6r22z27h6tvur",
      nonce: nonce2,
      ciphertextWithTag: ct2
    )
    #expect(minimal.conversationId == "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
    #expect(minimal.title == "New Group")
    #expect(minimal.description == nil)
    #expect(minimal.inviterHandle == nil)
  }

  @Test("Fragment rejection vectors fail closed")
  func fragmentRejectionVectorsFailClosed() {
    let invalidFragments = [
      // wrong-version-v2
      "pGFpUBEREREiIkMzhERVVVVVVVVha1ggAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9hc3gZZGlkOndlYjpjaGF0LmNhdGJpcmQuYmx1ZWF2Ag",
      // extra-unknown-key
      "pWFpUBEREREiIkMzhERVVVVVVVVha1ggAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9hc3gZZGlkOndlYjpjaGF0LmNhdGJpcmQuYmx1ZWF2AWF4AA",
      // missing-required-key-s
      "o2FpUBEREREiIkMzhERVVVVVVVVha1ggAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9hdgE",
      // noncanonical-map-key-order
      "pGF2AWFpUBEREREiIkMzhERVVVVVVVVha1ggAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9hc3gZZGlkOndlYjpjaGF0LmNhdGJpcmQuYmx1ZQ",
    ]
    for bad in invalidFragments {
      #expect(throws: Error.self) {
        _ = try MLSInviteLinkPreviewCodec.decodeFragment(bad)
      }
    }
  }

  // MARK: - Viewer-Aware Smart Split (`2a`)

  @Test("Smart Split classifies contacts into all 4 deterministic buckets")
  func smartSplitFourBuckets() {
    let viewer = "did:plc:viewer"
    let ordered = [
      "did:plc:direct-all",
      "did:plc:direct-following",
      "did:plc:scoped-not-followed",
      "did:plc:scoped-incapable",
      "did:plc:scoped-unknown",
      "did:plc:excluded-none",
      "did:plc:excluded-blocked",
      viewer, // self should be ignored
      "did:plc:direct-all", // duplicate should be ignored
    ]

    let capabilities: [String: MLSChatCapabilityInfo] = [
      "did:plc:direct-all": .init(capability: .capable, allowIncoming: .all),
      "did:plc:direct-following": .init(capability: .capable, allowIncoming: .following),
      "did:plc:scoped-not-followed": .init(capability: .capable, allowIncoming: .following),
      "did:plc:scoped-incapable": .init(capability: .incapable(.missingDeclaration), allowIncoming: nil),
      "did:plc:scoped-unknown": .init(capability: .unknown(.network), allowIncoming: nil),
      "did:plc:excluded-none": .init(capability: .capable, allowIncoming: .some(.none)),
      "did:plc:excluded-blocked": .init(capability: .capable, allowIncoming: .all),
    ]

    let relationships: [String: MLSContactRelationshipSnapshot] = [
      "did:plc:direct-all": .init(targetFollowsViewer: false, isBlocked: false),
      "did:plc:direct-following": .init(targetFollowsViewer: true, isBlocked: false),
      "did:plc:scoped-not-followed": .init(targetFollowsViewer: false, isBlocked: false),
      "did:plc:scoped-incapable": .init(targetFollowsViewer: true, isBlocked: false),
      "did:plc:excluded-none": .init(targetFollowsViewer: true, isBlocked: false),
      "did:plc:excluded-blocked": .init(targetFollowsViewer: true, isBlocked: true),
    ]

    let result = MLSGroupSmartSplit.classify(
      orderedDIDs: ordered,
      viewerDID: viewer,
      capabilities: capabilities,
      relationships: relationships
    )

    #expect(result.directNativeInvite == ["did:plc:direct-all", "did:plc:direct-following"])
    #expect(result.scopedInviteLink == ["did:plc:scoped-not-followed", "did:plc:scoped-incapable", "did:plc:scoped-unknown"])
    #expect(result.excludedAllowIncomingNone == ["did:plc:excluded-none"])
    #expect(result.excludedBlocked == ["did:plc:excluded-blocked"])
    #expect(result.totalEligibleCount == 5)
    #expect(result.hasScopedLinks)
    #expect(result.hasExcluded)
  }

  @Test(
    "Smart Split excludes a declared opt-out even if device capability is unavailable",
    arguments: [MLSChatCapability.unknown(.incompleteDeviceListing), .incapable(.noDevices)]
  )
  func smartSplitRespectsKnownOptOutWithoutCapability(_ capability: MLSChatCapability) {
    let did = "did:plc:declared-opt-out"
    let info = MLSChatCapabilityInfo(capability: capability, allowIncoming: .some(.none))

    let result = MLSGroupSmartSplit.classify(
      orderedDIDs: [did],
      capabilities: [did: info],
      relationships: [did: .init(targetFollowsViewer: true, isBlocked: false)]
    )

    #expect(result.excludedAllowIncomingNone == [did])
    #expect(result.scopedInviteLink.isEmpty)
    #expect(result.directNativeInvite.isEmpty)
  }

  // MARK: - Auto-Title & 99-Member Prefill Cap

  @Test("Auto-title generates clean defaults for 0, 1, 2, and 3+ members")
  func autoTitleGeneration() {
    let p1 = MLSParticipantViewModel(id: "did:plc:1", handle: "alice.bsky.social", displayName: "Alice", avatarURL: nil)
    let p2 = MLSParticipantViewModel(id: "did:plc:2", handle: "bob.bsky.social", displayName: "Bob", avatarURL: nil)
    let p3 = MLSParticipantViewModel(id: "did:plc:3", handle: "carol.bsky.social", displayName: nil, avatarURL: nil)
    let p4 = MLSParticipantViewModel(id: "did:plc:4", handle: "dan.bsky.social", displayName: "Dan", avatarURL: nil)

    #expect(MLSGroupTitleHelper.effectiveTitle(customTitle: "  Custom Name  ", participants: [p1]) == "Custom Name")
    #expect(MLSGroupTitleHelper.effectiveTitle(customTitle: "", participants: []) == "New Group")
    #expect(MLSGroupTitleHelper.effectiveTitle(customTitle: "   ", participants: [p1]) == "Alice")
    #expect(MLSGroupTitleHelper.effectiveTitle(customTitle: nil, participants: [p1, p2]) == "Alice & Bob")
    #expect(MLSGroupTitleHelper.effectiveTitle(customTitle: nil, participants: [p1, p2, p3, p4]) == "Alice, Bob & 2 others")
  }

  @Test("EncryptedGroupPrefill caps members at 99 and reports overflow count")
  func prefillCapsAt99() {
    let members = (1 ... 105).map { idx in
      MLSParticipantViewModel(id: "did:plc:user\(idx)", handle: "user\(idx).test", displayName: "User \(idx)", avatarURL: nil)
    }
    let prefill = EncryptedGroupPrefill(initialTitle: "Big List", participants: members)
    #expect(prefill.participants.count == 99)
    #expect(prefill.truncatedCount == 6)

    let smallPrefill = EncryptedGroupPrefill(initialTitle: "Small", participants: Array(members.prefix(5)))
    #expect(smallPrefill.participants.count == 5)
    #expect(smallPrefill.truncatedCount == 0)
  }

  // MARK: - Invite Routing Planner & Link Facets

  @Test("Invite routing retains the actual expiry, mode, and allowlist on the link being shared")
  func inviteRoutingUsesLinkRestrictions() throws {
    var link = InviteLinkInfo(
      inviteLinkId: "invite",
      conversationId: "conversation",
      sequencerDid: "did:web:chat.catbird.blue",
      generation: 0,
      createdSeq: 1,
      createdByDid: "did:plc:member",
      createdByDeviceId: "device",
      inviteKeyId: "key",
      mode: .open,
      allowedDids: nil,
      maxUses: nil,
      useCount: 0,
      expiresAt: nil,
      status: "active",
      createdAt: "2026-12-02T00:00:00Z",
      revokedAt: nil,
      revokedByDid: nil,
      replacedByInviteLinkId: nil,
      inviteUrl: "https://catbird.blue/join#fixture"
    )
    let open = try #require(MLSInviteRoutingLink(link))
    #expect(!open.restrictedByAllowlist)
    #expect(open.expiresAt == nil)
    #expect(open.mode == .open)

    link.allowedDids = ["did:plc:recipient"]
    link.expiresAt = "2026-12-09T00:00:00Z"
    link.mode = .approvalRequired
    let restricted = try #require(MLSInviteRoutingLink(link))
    #expect(restricted.restrictedByAllowlist)
    #expect(restricted.expiresAt == link.expiresAt)
    #expect(restricted.mode == .approvalRequired)
    #expect(restricted.urlString == link.inviteUrl)

    link.inviteUrl = nil
    #expect(MLSInviteRoutingLink(link) == nil)
  }

  @Test("Invite routing planner selects group DM for >=2 messageable, per-contact for 1, fallback for 0")
  func inviteRoutingPlannerModes() {
    let planGroup = MLSInviteRoutingPlan.make(
      scopedDIDs: ["did:plc:a", "did:plc:b", "did:plc:c"],
      canMessageByDID: ["did:plc:a": true, "did:plc:b": true, "did:plc:c": false]
    )
    #expect(planGroup == .blueskyGroupDM(messageableDIDs: ["did:plc:a", "did:plc:b"], fallbackDIDs: ["did:plc:c"]))
    #expect(planGroup.supportsBlueskyGroupDM)

    let planSingle = MLSInviteRoutingPlan.make(
      scopedDIDs: ["did:plc:a", "did:plc:b"],
      canMessageByDID: ["did:plc:a": true, "did:plc:b": false]
    )
    #expect(planSingle == .perContactDM(messageableDIDs: ["did:plc:a"], fallbackDIDs: ["did:plc:b"]))
    #expect(!planSingle.supportsBlueskyGroupDM)

    let planManual = MLSInviteRoutingPlan.make(
      scopedDIDs: ["did:plc:a"],
      canMessageByDID: ["did:plc:a": false]
    )
    #expect(planManual == .manualShareOnly(fallbackDIDs: ["did:plc:a"]))
  }

  @Test("Explicit link facets preserve UTF-8 byte offsets and full #fragment")
  func linkFacetsPreserveUtf8AndFragment() {
    let url = "https://catbird.blue/join#\(Self.goldenDidWebFragment)"
    let text = "Join our encrypted group ‘Weekend 🏔️’ on Catbird: \(url)"
    let facets = MLSInviteLinkDefaults.linkFacets(in: text)
    #expect(facets.count == 1)

    let facet = facets[0]
    let utf8 = Array(text.utf8)
    let sliced = String(bytes: utf8[facet.index.byteStart ..< facet.index.byteEnd], encoding: .utf8)
    #expect(sliced == url)
    if case .appBskyRichtextFacetLink(let link) = facet.features.first {
      #expect(link.uri.uriString() == url)
    } else {
      Issue.record("Expected appBskyRichtextFacetLink feature")
    }
  }

  // MARK: - Bluesky Upgrade Planner

  @Test("Upgrade planner computes sorted allowedDids and exact maxUses for scoped members")
  func upgradePlannerComputesScopedLinkParams() {
    let m1 = MLSParticipantViewModel(id: "did:plc:zeta", handle: "zeta.test", displayName: "Zeta", avatarURL: nil)
    let m2 = MLSParticipantViewModel(id: "did:plc:alpha", handle: "alpha.test", displayName: "Alpha", avatarURL: nil)
    let m3 = MLSParticipantViewModel(id: "did:plc:direct", handle: "direct.test", displayName: "Direct", avatarURL: nil)

    let split = MLSGroupSmartSplitResult(
      directNativeInvite: [m3.id],
      scopedInviteLink: [m1.id, m2.id],
      excludedAllowIncomingNone: ["did:plc:none"],
      excludedBlocked: ["did:plc:blocked"],
      bucketByDID: [:]
    )

    let plan = MLSBlueskyUpgradePlanner.makePlan(
      sourceConvoId: "convo-123",
      isSourceGroup: true,
      sourceGroupName: "Cabin Crew",
      members: [m1, m2, m3],
      viewerDID: "did:plc:me",
      smartSplit: split
    )

    #expect(plan.defaultTitle == "Cabin Crew")
    #expect(plan.needsScopedInviteLink)
    #expect(plan.scopedLinkMaxUses == 2)
    #expect(plan.sortedScopedAllowedDIDs == ["did:plc:alpha", "did:plc:zeta"])
    #expect(plan.directNativeDIDs == ["did:plc:direct"])
  }

  // MARK: - Bluesky Chat Native Invite Card Detector & State

  @Test("Invite link detector finds valid links from facets and text, rejects untrusted/invalid links")
  func inviteLinkDetectorValidation() {
    let validURL = "https://catbird.blue/join#\(Self.goldenDidWebFragment)"
    let catmosURL = "https://catmos.catbird.blue/join#\(Self.goldenDidWebFragment)"
    let facets = MLSInviteLinkDefaults.linkFacets(in: "Come join: \(validURL)")

    #expect(MLSGroupInviteLinkDetector.extractInviteLinkURL(facets: facets, text: "Come join: \(validURL)") == validURL)
    #expect(MLSGroupInviteLinkDetector.extractInviteLinkURL(facets: nil, text: "Try \(catmosURL)") == validURL)
    #expect(MLSGroupInviteLinkDetector.extractInviteLinkURL(facets: nil, text: "Phish https://evil.catbird.blue/join#\(Self.goldenDidWebFragment)") == nil)
    #expect(MLSGroupInviteLinkDetector.extractInviteLinkURL(facets: nil, text: "Bad https://catbird.blue/join#notvalidcbor") == nil)
  }

  @Test("Invite card state resolves alreadyMember, requestPending, joinable, and expired")
  func inviteCardStateResolution() {
    let activePreview = InviteLinkPreviewInfo(
      inviteLinkId: "11111111-2222-4333-8444-555555555555",
      sequencerDid: "did:web:chat.catbird.blue",
      active: true,
      inactiveReason: nil,
      mode: .approvalRequired,
      conversationId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      title: "Weekend Trip",
      description: "Cabin planning",
      inviterHandle: "alice.bsky.social",
      memberCount: 4,
      expiresAt: nil,
      restrictedByAllowlist: false
    )

    let already = MLSGroupInviteCardState.resolve(
      preview: activePreview,
      localConversationIDs: ["aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"],
      ownJoinRequests: []
    )
    #expect(already == .alreadyMember(conversationId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee", title: "Weekend Trip", memberCount: 4))

    let pendingReq = OwnJoinRequestInfo(
      joinRequestId: "req-1",
      conversationId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      sequencerDid: "did:web:chat.catbird.blue",
      inviteLinkId: "11111111-2222-4333-8444-555555555555",
      status: "pending",
      requestedAt: "2026-12-02T12:00:00Z",
      resolvedAt: nil
    )
    let pending = MLSGroupInviteCardState.resolve(
      preview: activePreview,
      localConversationIDs: [],
      ownJoinRequests: [pendingReq]
    )
    #expect(pending == .requestPending(request: pendingReq, title: "Weekend Trip", memberCount: 4))

    let joinable = MLSGroupInviteCardState.resolve(
      preview: activePreview,
      localConversationIDs: [],
      ownJoinRequests: []
    )
    #expect(joinable == .joinable(preview: activePreview))

    let expiredPreview = InviteLinkPreviewInfo(
      inviteLinkId: "11111111-2222-4333-8444-555555555555",
      sequencerDid: "did:web:chat.catbird.blue",
      active: false,
      inactiveReason: "expired",
      mode: nil,
      conversationId: nil,
      title: nil,
      description: nil,
      inviterHandle: nil,
      memberCount: nil,
      expiresAt: nil,
      restrictedByAllowlist: false
    )
    #expect(
      MLSGroupInviteCardState.resolve(preview: expiredPreview, localConversationIDs: [], ownJoinRequests: [])
        == .expired(reason: "expired")
    )
  }

  // MARK: - Preview Cache TTL & QR Generation

  @Test("Preview cache honors 60-second TTL and explicit invalidation")
  func previewCacheTTLAndInvalidation() async {
    var currentDate = Date(timeIntervalSince1970: 1_700_000_000)
    let cache = MLSInviteLinkPreviewCache(ttl: 60, now: { currentDate })
    let url = "https://catbird.blue/join#\(Self.goldenDidWebFragment)"
    let preview = InviteLinkPreviewInfo(
      inviteLinkId: "11111111-2222-4333-8444-555555555555",
      sequencerDid: "did:web:chat.catbird.blue",
      active: true,
      inactiveReason: nil,
      mode: .open,
      conversationId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      title: "Cached Group",
      description: nil,
      inviterHandle: nil,
      memberCount: 2,
      expiresAt: nil,
      restrictedByAllowlist: false
    )

    await cache.store(preview, for: url)
    #expect(await cache.cachedPreview(for: url) == preview)

    currentDate = currentDate.addingTimeInterval(59)
    #expect(await cache.cachedPreview(for: url) == preview)

    currentDate = currentDate.addingTimeInterval(2)
    #expect(await cache.cachedPreview(for: url) == nil)

    await cache.store(preview, for: url)
    await cache.invalidate(conversationId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
    #expect(await cache.cachedPreview(for: url) == nil)
  }

  @Test("QR code generator renders valid CGImage for canonical invite URL")
  func qrCodeGeneratorProducesImage() {
    let url = "https://catbird.blue/join#\(Self.goldenDidWebFragment)"
    let image = MLSInviteQRCodeSheet.generateQRCode(from: url)
    #expect(image != nil)
    if let image {
      #expect(image.width >= 200)
      #expect(image.height >= 200)
    }
  }

  @Test("DM check status separates unknown network failures from confirmed closed DMs")
  func dmCheckStatusUnknownVsClosed() {
    #expect(MLSInviteDMCheckStatus(canMessageResult: true) == .available)
    #expect(MLSInviteDMCheckStatus(canMessageResult: false) == .closed)
    #expect(MLSInviteDMCheckStatus(canMessageResult: nil) == .unknown)

    #expect(MLSInviteDMCheckStatus.available.allowsDirectSendAttempt == true)
    #expect(MLSInviteDMCheckStatus.unknown.allowsDirectSendAttempt == true)
    #expect(MLSInviteDMCheckStatus.closed.allowsDirectSendAttempt == false)
    #expect(MLSInviteDMCheckStatus.checking.allowsDirectSendAttempt == false)

    let plan = MLSInviteRoutingPlan.make(
      scopedDIDs: ["did:plc:a", "did:plc:b", "did:plc:c"],
      dmStatusByDID: [
        "did:plc:a": .available,
        "did:plc:b": .unknown,
        "did:plc:c": .closed,
      ]
    )
    #expect(plan == .perContactDM(messageableDIDs: ["did:plc:a"], fallbackDIDs: ["did:plc:b", "did:plc:c"]))
  }

  @Test("Solo group invite banner store honors explicit dismissal and restores on fresh link")
  @MainActor
  func soloGroupInviteBannerStoreDismissalLifecycle() {
    let store = MLSSoloGroupInviteBannerStore()
    let convoID = "test-solo-convo-\(UUID().uuidString)"
    let link = InviteLinkInfo(
      inviteLinkId: "invite-1",
      conversationId: convoID,
      sequencerDid: "did:web:chat.catbird.blue",
      generation: 0,
      createdSeq: 1,
      createdByDid: "did:plc:owner",
      createdByDeviceId: "dev-1",
      inviteKeyId: "key-1",
      mode: .open,
      allowedDids: nil,
      maxUses: nil,
      useCount: 0,
      expiresAt: nil,
      status: "active",
      createdAt: "2026-12-09T00:00:00Z",
      revokedAt: nil,
      revokedByDid: nil,
      replacedByInviteLinkId: nil,
      inviteUrl: "https://catbird.blue/join#\(Self.goldenDidWebFragment)"
    )

    store.restoreIfNotDismissed(link, for: convoID)
    #expect(store.link(for: convoID)?.inviteUrl == link.inviteUrl)
    #expect(store.isDismissed(convoID) == false)

    store.dismiss(for: convoID)
    #expect(store.link(for: convoID) == nil)
    #expect(store.isDismissed(convoID) == true)

    // Refreshing metadata must not resurrect a banner the user explicitly dismissed.
    store.restoreIfNotDismissed(link, for: convoID)
    #expect(store.link(for: convoID) == nil)

    // Storing a newly minted link clears dismissal and displays the banner again.
    store.store(link, for: convoID)
    #expect(store.link(for: convoID)?.inviteUrl == link.inviteUrl)
    #expect(store.isDismissed(convoID) == false)
  }
}

private extension Data {
  init?(hexString: String) {
    let clean = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard clean.count.isMultiple(of: 2) else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(clean.count / 2)
    var index = clean.startIndex
    while index < clean.endIndex {
      let next = clean.index(index, offsetBy: 2)
      guard let byte = UInt8(clean[index ..< next], radix: 16) else { return nil }
      bytes.append(byte)
      index = next
    }
    self.init(bytes)
  }
}
