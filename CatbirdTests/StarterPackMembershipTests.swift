import Foundation
import Petrel
import Testing

@testable import Catbird

struct StarterPackMembershipTests {
  private let owner = "did:web:creator.test"
  private let target = "did:web:reader.test"

  private func fixture(
    count: Int = 3, member: Bool = false, optedOut: Bool = false,
    listOwner: String? = nil, itemCollection: String = "app.bsky.graph.listitem",
    purpose: AppBskyGraphDefs.ListPurpose = .appbskygraphdefsreferencelist
  ) throws -> AppBskyGraphGetStarterPacksWithMembership.StarterPackWithMembership {
    let creator = try ModerationFixtures.profile("creator")
    let reader = try ModerationFixtures.profile("reader")
    let cid = CIDString(CID.fromDAGCBOR(Data("starter-pack".utf8)))
    let date = ATProtocolDate(date: Date())
    let list = try ATProtocolURI(uriString: "at://\(listOwner ?? owner)/app.bsky.graph.list/ref")
    let record = AppBskyGraphStarterpack(name: "Birds", list: list, createdAt: date)
    let item = AppBskyGraphDefs.ListItemView(
      uri: try ATProtocolURI(uriString: "at://\(owner)/\(itemCollection)/member"),
      subject: .init(did: reader.did, handle: reader.handle),
      subjectOptedOut: optedOut
    )
    let pack = AppBskyGraphDefs.StarterPackView(
      uri: try ATProtocolURI(uriString: "at://\(owner)/app.bsky.graph.starterpack/pack"),
      cid: cid, record: .record(record), creator: creator,
      list: .init(uri: list, cid: cid, name: "Birds", purpose: purpose, listItemCount: count),
      listItemsSample: optedOut ? [item] : nil,
      indexedAt: date
    )
    return .init(starterPack: pack, listItem: member ? item : nil)
  }

  @Test func keepsExactMembershipAndCount() throws {
    let result = try fixture(member: true)
    var row = try #require(StarterPackMembership(result, owner: owner, target: target))
    #expect(row.membership == result.listItem?.uri)
    #expect(row.name == "Birds")
    #expect(row.count == 3)
    row.didSave(nil)
    #expect(row.membership == nil)
    #expect(row.count == 2)
    row.didSave(result.listItem?.uri)
    #expect(row.count == 3)
  }

  @Test func permitsRemovalButNotReaddingAnOptedOutAccount() throws {
    let sample = try fixture(optedOut: true)
    var row = try #require(StarterPackMembership(sample, owner: owner, target: target))
    #expect(row.optedOut)
    #expect(row.canToggle)
    #expect(row.membership == sample.starterPack.listItemsSample?.first?.uri)
    row.didSave(nil)
    #expect(!row.canToggle)
  }

  @Test func rejectsSelfForeignOrUnrelatedRecords() throws {
    let item = try fixture(member: true)
    #expect(StarterPackMembership(item, owner: owner, target: owner) == nil)
    #expect(StarterPackMembership(item, owner: owner, target: "did:web:other.test") == nil)
    for invalid in try [
      fixture(listOwner: "did:web:other.test"),
      fixture(member: true, itemCollection: "app.bsky.actor.profile"),
      fixture(purpose: .appbskygraphdefsmodlist)
    ] {
      #expect(StarterPackMembership(invalid, owner: owner, target: target) == nil)
    }
  }

  @Test func respectsPackLimit() throws {
    let full = try fixture(count: StarterPackDraft.maxProfilesCount)
    let row = try #require(StarterPackMembership(full, owner: owner, target: target))
    #expect(!row.canToggle)
  }
}
