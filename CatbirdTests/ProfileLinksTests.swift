import Foundation
import Petrel
import Testing

@testable import Catbird

struct ProfileLinksTests {
  private let owner = "did:web:writer.test"

  private func draft(_ key: String) throws -> ProfileLinkDraft {
    let url = "https://example.com/\(key)"
    let record = AppBskyActorLink(
      url: URI(uriString: url), title: key,
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_730_000_000))
    )
    let ref = ComAtprotoRepoStrongRef(
      uri: try ATProtocolURI(uriString: "at://\(owner)/app.bsky.actor.link/\(key)"),
      cid: CIDString(CID.fromDAGCBOR(try record.encodedDAGCBOR()))
    )
    return ProfileLinkDraft(url: url, title: key, reference: ref, stored: record)
  }

  @Test func onlyDirectHTTPSLinks() throws {
    #expect(ProfileLinkPolicy.destination(" Example.COM:443 ")?.absoluteString == "https://example.com/")
    for value in [
      "http://example.com", "javascript:alert(1)", "https://user@example.com", "https://bad..test",
      "https://example.com/abc def", "bit.ly/s", "https://go.TINYURL.com/path", "https://t.co./path"
    ] {
      #expect(ProfileLinkPolicy.destination(value) == nil)
    }
    let url = try #require(ProfileLinkPolicy.destination("https://example.com/?a=x+y&b=z#value"))
    let check = try #require(ProfileLinkPolicy.checkURL(for: url))
    #expect(check.host == "go.bsky.app")
    #expect(check.absoluteString.contains("%2B"))
    #expect(
      URLComponents(url: check, resolvingAgainstBaseURL: false)?.queryItems == [
        URLQueryItem(name: "u", value: url.absoluteString)
      ])
  }

  @Test func recognizesSupportPagesWithoutTrustingLookalikes() throws {
    for raw in ["ko-fi.com/birds", "birds.itch.io", "github.com/sponsors/birds", "paypal.com/paypalme/birds"] {
      let url = try #require(ProfileLinkPolicy.destination(raw))
      #expect(ProfileLinkPolicy.isSupportPage(url))
    }
    for raw in ["ko-fi.com", "www.itch.io", "ko-fi.com.example.net/birds", "github.com/birds", "github.com/sponsors/"] {
      let url = try #require(ProfileLinkPolicy.destination(raw))
      #expect(!ProfileLinkPolicy.isSupportPage(url))
    }
  }

  @Test func validatesLimitsAndCanonicalDuplicates() {
    var changes = ProfileLinkChanges(owner: owner, original: [])
    changes.items = [.init(url: "example.com"), .init(url: "https://EXAMPLE.com/")]
    #expect(!changes.isValid)
    changes.items = [.init(url: "example.com", title: String(repeating: "🐈", count: 30))]
    #expect(changes.isValid)
    changes.items[0].title += "!"
    #expect(!changes.isValid)
    changes.items = (1...11).map { ProfileLinkDraft(url: "example.com/\($0)") }
    #expect(!changes.isValid)
  }

  @Test func onlyShowsConfirmedModeratedOwnedLinks() throws {
    let policy = ModerationPolicy(
      accountDID: "did:web:viewer.test", serverAdultContentEnabled: false, contentLabelPrefs: [],
      labelerDIDs: [ModerationFixtures.labelerDID], labelerDefinitions: [:], isConfirmed: true
    )
    let first = try #require(try draft("3jzfcijpj2z2a").reference)
    let second = try #require(try draft("3jzfcijpj2z2b").reference)
    let hidden = try ModerationFixtures.label("!hide", uri: second.uri.uriString())
    let records: [AppBskyActorDefs.ProfileLinkView] = [
      .init(uri: first.uri, cid: first.cid, url: URI(uriString: "https://ok.test")),
      .init(uri: second.uri, cid: second.cid, url: URI(uriString: "https://hidden.test"), labels: [hidden])
    ]
    #expect(ProfileLinkPolicy.visible(records, owner: owner, policy: .failClosed).isEmpty)
    #expect(ProfileLinkPolicy.visible(records, owner: "did:web:imposter.test", policy: policy).isEmpty)
    #expect(
      ProfileLinkPolicy.visible(records + records, owner: owner, policy: policy).map(\.id) == [first.uri.uriString()])
    let wrongType = try ATProtocolURI(uriString: "at://\(owner)/app.bsky.actor.profile/self")
    #expect(ProfileLinkPolicy.ownedKey(wrongType, by: owner) == nil)
  }

  @Test func reorderOnlyChangesTheProfile() async throws {
    let original = try [draft("3jzfcijpj2z2a"), draft("3jzfcijpj2z2b")]
    var changes = ProfileLinkChanges(owner: owner, original: original)
    #expect(!changes.hasChanges)
    changes.items.reverse()
    let batch = try await changes.writes()
    #expect(changes.hasChanges)
    #expect(batch.writes.isEmpty)
    #expect(batch.refs == changes.items.compactMap(\.reference))
  }

  @Test func createUpdateDeleteShareReferencesWithProfile() async throws {
    let original = try [draft("3jzfcijpj2z2a"), draft("3jzfcijpj2z2b")]
    var changes = ProfileLinkChanges(owner: owner, original: original)
    changes.items[0].title = " Edited "
    changes.items[1] = .init(url: "new.example.com")
    let batch = try await changes.writes()
    try #require(batch.refs.count == 2 && batch.writes.count == 3)
    guard case .comAtprotoRepoApplyWritesUpdate(let update) = batch.writes[0],
      case .comAtprotoRepoApplyWritesCreate(let create) = batch.writes[1],
      case .comAtprotoRepoApplyWritesDelete(let delete) = batch.writes[2]
    else {
      Issue.record("Expected link update, create and delete")
      return
    }
    #expect(batch.refs[0].uri == original[0].reference?.uri)
    #expect(batch.refs[0].cid != original[0].reference?.cid)
    #expect(delete.rkey == original[1].reference?.uri.rkey)
    #expect(create.rkey == batch.refs[1].uri.rkey)
    let edited = try #require(update.value.decoded(AppBskyActorLink.self))
    #expect(edited.title == "Edited")
    #expect(edited.createdAt == original[0].stored?.createdAt)
    let created = try #require(create.value.decoded(AppBskyActorLink.self))
    #expect(created.url.uriString() == "https://new.example.com/")
    let wireCID = CIDString(CID.fromDAGCBOR(try created.encodedDAGCBOR()))
    #expect(batch.refs[1].cid == wireCID)
  }
}
