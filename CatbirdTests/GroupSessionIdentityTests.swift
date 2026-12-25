import Foundation
import Petrel
import PetrelGroups
import Testing

@testable import Catbird

@Suite("Atmosphere Group Session Identity & Switcher Presentation")
@MainActor
struct GroupSessionIdentityTests {
  private let groupDID = "did:plc:group0000000000000000000"
  private let memberDID = "did:plc:member000000000000000000"
  private let personalDID = "did:plc:personal0000000000000000"

  @Test("Personal AccountInfo keeps backward-compatible nil member defaults")
  func personalAccountDefaultsAreUnchanged() {
    let account = AuthenticationManager.AccountInfo(
      did: personalDID,
      handle: "alice.bsky.social",
      isActive: true,
      cachedHandle: "alice.bsky.social",
      cachedDisplayName: "Alice"
    )

    #expect(account.approvingMemberDID == nil)
    #expect(account.approvingMemberHandle == nil)
    #expect(!account.isGroupSession)
    #expect(account.groupPresentation == nil)

    let labels = AccountMenuLabels(account: account)
    #expect(!labels.isGroupSession)
    #expect(labels.title == "Alice")
    #expect(labels.subtitle == "@alice.bsky.social")
  }

  @Test("Group session presentation formats Acting as @group via @member cleanly")
  func groupSessionPresentationFormatting() {
    let presentation = GroupSessionPresentation(
      groupDID: groupDID,
      groupHandle: "eng.groups.tidder.online",
      groupDisplayName: "Engineering",
      approvingMemberDID: memberDID,
      approvingMemberHandle: "alice.bsky.social"
    )

    #expect(presentation.viaLabel == "via @alice.bsky.social")
    #expect(
      presentation.actingAsDescription
        == "Acting as @eng.groups.tidder.online via @alice.bsky.social"
    )
    #expect(!presentation.actingAsDescription.contains("did:"))
  }

  @Test("Group session presentation never leaks raw DIDs when handles are missing")
  func groupSessionPresentationNeverLeaksRawDIDs() {
    let presentation = GroupSessionPresentation(
      groupDID: groupDID,
      groupHandle: groupDID,
      groupDisplayName: groupDID,
      approvingMemberDID: memberDID,
      approvingMemberHandle: memberDID
    )

    #expect(presentation.viaLabel == "via group member")
    #expect(presentation.actingAsDescription == "Acting as group via group member")
    #expect(!presentation.viaLabel.contains("did:"))
    #expect(!presentation.actingAsDescription.contains("did:"))
  }

  @Test("AccountMenuLabels includes member attribution for Atmosphere Group sessions")
  func accountMenuLabelsForGroupSession() {
    let namedGroup = AuthenticationManager.AccountInfo(
      did: groupDID,
      handle: "eng.groups.tidder.online",
      isActive: true,
      cachedHandle: "eng.groups.tidder.online",
      cachedDisplayName: "Engineering",
      approvingMemberDID: memberDID,
      approvingMemberHandle: "alice.bsky.social"
    )
    let namedLabels = AccountMenuLabels(account: namedGroup)
    #expect(namedLabels.isGroupSession)
    #expect(namedLabels.title == "Engineering")
    #expect(namedLabels.subtitle == "@eng.groups.tidder.online · via @alice.bsky.social")

    let handleOnlyGroup = AuthenticationManager.AccountInfo(
      did: groupDID,
      handle: "eng.groups.tidder.online",
      isActive: false,
      approvingMemberDID: memberDID,
      approvingMemberHandle: "alice.bsky.social"
    )
    let handleOnlyLabels = AccountMenuLabels(account: handleOnlyGroup)
    #expect(handleOnlyLabels.isGroupSession)
    #expect(handleOnlyLabels.title == "@eng.groups.tidder.online")
    #expect(handleOnlyLabels.subtitle == "via @alice.bsky.social")

    let didOnlyGroup = AuthenticationManager.AccountInfo(
      did: groupDID,
      handle: groupDID,
      isActive: false,
      approvingMemberDID: memberDID,
      approvingMemberHandle: memberDID
    )
    let didOnlyLabels = AccountMenuLabels(account: didOnlyGroup)
    #expect(didOnlyLabels.isGroupSession)
    #expect(didOnlyLabels.title == "Loading…")
    #expect(didOnlyLabels.subtitle == "via group member")
    #expect(!didOnlyLabels.title.contains("did:"))
    #expect(didOnlyLabels.subtitle?.contains("did:") != true)
  }

  @Test("AccountSwitcherView rows preserve and surface Atmosphere Group session attribution")
  func accountSwitcherRowsSurfaceGroupSessionAttribution() {
    let personal = AuthenticationManager.AccountInfo(
      did: personalDID,
      handle: "alice.bsky.social",
      isActive: false,
      cachedDisplayName: "Alice"
    )
    let group = AuthenticationManager.AccountInfo(
      did: groupDID,
      handle: "eng.groups.tidder.online",
      isActive: true,
      cachedHandle: "eng.groups.tidder.online",
      cachedDisplayName: "Engineering",
      approvingMemberDID: memberDID,
      approvingMemberHandle: "alice.bsky.social"
    )

    let rows = AccountSwitcherView.AccountViewModel.rows(
      from: [personal, group],
      activeDID: groupDID
    )

    #expect(rows.count == 2)
    #expect(!rows[0].isGroupSession)
    #expect(rows[0].groupAttributionText == nil)
    #expect(!rows[0].isActive)

    #expect(rows[1].isGroupSession)
    #expect(rows[1].isActive)
    #expect(rows[1].approvingMemberDID == memberDID)
    #expect(rows[1].approvingMemberHandle == "alice.bsky.social")
    #expect(
      rows[1].groupAttributionText
        == "Acting as @eng.groups.tidder.online via @alice.bsky.social"
    )
  }

  private func makeGroupAccount(
    memberDID: String? = nil,
    memberHandle: String? = "alice.bsky.social",
    isActive: Bool = true
  ) -> AuthenticationManager.AccountInfo {
    AuthenticationManager.AccountInfo(
      did: groupDID,
      handle: "eng.groups.tidder.online",
      isActive: isActive,
      cachedHandle: "eng.groups.tidder.online",
      cachedDisplayName: "Engineering",
      approvingMemberDID: memberDID ?? self.memberDID,
      approvingMemberHandle: memberHandle
    )
  }

  @Test("AccountSwitcherView rows preserve cached member handle when approving member is unchanged")
  func accountSwitcherRowsPreserveCachedMemberHandleForSameMember() {
    let initialRows = AccountSwitcherView.AccountViewModel.rows(
      from: [makeGroupAccount()],
      activeDID: groupDID
    )
    let rows = AccountSwitcherView.AccountViewModel.rows(
      from: [makeGroupAccount(memberHandle: nil)],
      activeDID: groupDID,
      previous: initialRows
    )
    #expect(rows.count == 1)
    #expect(rows[0].approvingMemberDID == memberDID)
    #expect(rows[0].approvingMemberHandle == "alice.bsky.social")
    #expect(
      rows[0].groupAttributionText
        == "Acting as @eng.groups.tidder.online via @alice.bsky.social"
    )
  }

  @Test("AccountSwitcherView rows drop stale member handle when approving member DID changes")
  func accountSwitcherRowsDropStaleMemberHandleOnApprovingMemberChange() {
    let otherMemberDID = "did:plc:member200000000000000000"
    let initialRows = AccountSwitcherView.AccountViewModel.rows(
      from: [makeGroupAccount()],
      activeDID: groupDID
    )
    let rotatedRows = AccountSwitcherView.AccountViewModel.rows(
      from: [makeGroupAccount(memberDID: otherMemberDID, memberHandle: nil)],
      activeDID: groupDID,
      previous: initialRows
    )
    #expect(rotatedRows[0].approvingMemberDID == otherMemberDID)
    #expect(rotatedRows[0].approvingMemberHandle == nil)
    #expect(
      rotatedRows[0].groupAttributionText
        == "Acting as @eng.groups.tidder.online via group member"
    )

    let resolvedRows = AccountSwitcherView.AccountViewModel.rows(
      from: [makeGroupAccount(memberDID: otherMemberDID, memberHandle: "bob.bsky.social")],
      activeDID: groupDID,
      previous: rotatedRows
    )
    #expect(resolvedRows[0].approvingMemberHandle == "bob.bsky.social")
    #expect(
      resolvedRows[0].groupAttributionText
        == "Acting as @eng.groups.tidder.online via @bob.bsky.social"
    )
  }

  @Test("Petrel Session.member decodes backward-compatibly and preserves approving member DID")
  func petrelSessionMemberClaimRoundTrip() throws {
    let legacyJSON = Data(
      """
      {
        "accessToken": "tok-legacy",
        "refreshToken": "ref-legacy",
        "createdAt": 1735000000,
        "expiresIn": 3600,
        "tokenType": "dpop",
        "did": "\(personalDID)"
      }
      """.utf8)
    let legacySession = try JSONDecoder().decode(Session.self, from: legacyJSON)
    #expect(legacySession.member == nil)
    #expect(legacySession.approvingMemberDID == nil)

    let groupJSON = Data(
      """
      {
        "accessToken": "tok-group",
        "refreshToken": "ref-group",
        "createdAt": 1735000000,
        "expiresIn": 3600,
        "tokenType": "dpop",
        "did": "\(groupDID)",
        "member": "\(memberDID)"
      }
      """.utf8)
    let groupSession = try JSONDecoder().decode(Session.self, from: groupJSON)
    #expect(groupSession.member == memberDID)
    #expect(groupSession.approvingMemberDID == memberDID)
  }

  @Test("PetrelGroups links cleanly and constructs GroupHostConfiguration without mutating Circles")
  func petrelGroupsLinkAndHostConfigSmoke() throws {
    let config = try GroupHostConfiguration(origin: URL(string: "https://groups.tidder.online")!)
    #expect(config.serviceDID == "did:web:groups.tidder.online")
    #expect(config.proxyHeaderValue == "did:web:groups.tidder.online#atgrp")
    #expect(config.handleDomain == ".groups.tidder.online")

    let policy = try OrgAtgrpPolicy.builder()
      .publicRead(false)
      .grant(role: "admin", read: true, write: true)
      .build()
    #expect(policy.publicRead == false)
    #expect(policy.grants.count == 1)
  }
}
