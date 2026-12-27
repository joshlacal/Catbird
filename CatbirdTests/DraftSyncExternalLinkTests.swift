import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("External links in synced drafts")
struct DraftSyncExternalLinkTests {
  private func post(_ text: String, address: String) -> AppBskyDraftDefs.DraftPost {
    .init(text: text, embedExternals: [.init(uri: URI(uriString: address))])
  }

  @Test("A hidden address survives local storage and sync without changing the caption")
  func hiddenAddress() throws {
    let address = "https://example.org/article?tag=a%2Bb&lang=en#details"
    let remote = AppBskyDraftDefs.Draft(posts: [post("", address: address)])
    let draft = DraftSyncTranslator.localDraft(from: remote, includeLocalMedia: false)
    let data = try JSONEncoder().encode(draft)
    let restored = try JSONDecoder().decode(PostComposerDraft.self, from: data)
    let entry = try #require(restored.threadEntries.first)
    #expect(restored.postText.isEmpty)
    #expect(entry.text.isEmpty)
    #expect(entry.detectedURLs.isEmpty)
    #expect(entry.selectedEmbedURL == address)
    #expect(entry.urlsKeptForEmbed == [address])
    let card = try #require(entry.urlCards[address])
    #expect(card.isSyncedDraftPlaceholder)
    #expect(card.resolvedURL == address)
    #expect(card.title == address)
    #expect(card.description.isEmpty && card.image.isEmpty)
    #expect(card.externalView == nil && card.associatedRefs == nil && card.thumbnailBlob == nil)

    let pushed = DraftSyncTranslator.remoteDraft(from: restored, deviceId: nil, deviceName: nil)
    #expect(pushed.posts.first?.text == "")
    #expect(pushed.posts.first?.embedExternals?.first?.uri.uriString() == address)
  }

  @Test("A thread distinguishes a visible link from a hidden prefix of a different link")
  func perEntryVisibility() throws {
    let address = "https://example.org/article"
    let longer = address + "-two"
    let remote = AppBskyDraftDefs.Draft(posts: [
      post("Read \(address)", address: address),
      post("Also \(longer)", address: address),
      .init(text: "No link")
    ])
    let draft = DraftSyncTranslator.localDraft(from: remote, includeLocalMedia: true)
    try #require(draft.threadEntries.count == 3)
    let visible = draft.threadEntries[0]
    #expect(visible.text == "Read \(address)")
    #expect(visible.selectedEmbedURL == address)
    #expect(visible.detectedURLs == [address])
    #expect(visible.urlsKeptForEmbed.isEmpty && visible.urlCards.isEmpty)
    let hidden = draft.threadEntries[1]
    #expect(hidden.text == "Also \(longer)")
    #expect(hidden.detectedURLs == [longer])
    #expect(hidden.urlsKeptForEmbed == [address])
    #expect(hidden.urlCards[address]?.isSyncedDraftPlaceholder == true)
    #expect(draft.threadEntries[2].selectedEmbedURL == nil)
    #expect(draft.threadEntries[2].urlCards.isEmpty)
  }

  @Test(
    "Ineligible addresses never become preview cards or caption text",
    arguments: ["file:///private/example", "mailto:test@example.org", "https://catbird.blue/join#private"]
  )
  func ineligibleAddress(_ address: String) throws {
    let remote = AppBskyDraftDefs.Draft(posts: [post("Unchanged", address: address)])
    let draft = DraftSyncTranslator.localDraft(from: remote, includeLocalMedia: false)
    let entry = try #require(draft.threadEntries.first)
    #expect(entry.text == "Unchanged")
    #expect(entry.detectedURLs.isEmpty)
    #expect(entry.urlCards.isEmpty && entry.urlsKeptForEmbed.isEmpty)
  }
}
