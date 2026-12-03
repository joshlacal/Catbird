import Foundation
import Petrel
import Testing

@testable import Catbird

/// Regression: toggling the automation label rewrites the whole profile record, so it must carry
/// over every field the screen does not edit (notably `links` and unknown `extraFields`).
@MainActor
struct AutomationLabelProfilePreservationTests {
  private func makeProfile(labels: AppBskyActorProfile.AppBskyActorProfileLabelsUnion? = nil) throws
    -> AppBskyActorProfile {
    let link = ComAtprotoRepoStrongRef(
      uri: try ATProtocolURI(uriString: "at://did:plc:example/app.bsky.feed.post/link1"),
      cid: CIDString(CID.fromDAGCBOR(Data("link-cid".utf8)))
    )
    let pinned = ComAtprotoRepoStrongRef(
      uri: try ATProtocolURI(uriString: "at://did:plc:example/app.bsky.feed.post/pinned"),
      cid: CIDString(CID.fromDAGCBOR(Data("pinned-cid".utf8)))
    )
    return AppBskyActorProfile(
      displayName: "Example",
      description: "Bio",
      pronouns: "they/them",
      website: nil,
      avatar: nil,
      banner: nil,
      labels: labels,
      joinedViaStarterPack: nil,
      pinnedPost: pinned,
      links: [link],
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)),
      extraFields: ["futureField": .string("keep me")]
    )
  }

  @Test func applyingBotLabelKeepsLinksAndExtraFields() throws {
    let original = try makeProfile()
    let updated = try AutomationLabelSettingsView.profile(byApplyingBotLabel: true, to: original)

    #expect(updated.links?.count == 1)
    #expect(updated.links?.first?.uri == original.links?.first?.uri)
    #expect(updated.links?.first?.cid == original.links?.first?.cid)
    #expect(updated.extraFields.keys.contains("futureField"))
    #expect(updated.displayName == "Example")
    #expect(updated.description == "Bio")
    #expect(updated.pronouns == "they/them")
    #expect(updated.pinnedPost?.uri == original.pinnedPost?.uri)
    #expect(updated.createdAt == original.createdAt)

    guard case .comAtprotoLabelDefsSelfLabels(let selfLabels)? = updated.labels else {
      Issue.record("Expected self labels after enabling the automation label")
      return
    }
    #expect(selfLabels.values.contains { $0.val == AutomationBotSelfLabels.botLabel })
  }

  @Test func removingBotLabelKeepsLinksAndExtraFields() throws {
    let labeled = try AutomationLabelSettingsView.profile(byApplyingBotLabel: true, to: try makeProfile())
    let cleared = try AutomationLabelSettingsView.profile(byApplyingBotLabel: false, to: labeled)

    #expect(cleared.links?.count == 1)
    #expect(cleared.extraFields.keys.contains("futureField"))
    if case .comAtprotoLabelDefsSelfLabels(let selfLabels)? = cleared.labels {
      #expect(!selfLabels.values.contains { $0.val == AutomationBotSelfLabels.botLabel })
    }
  }
}
