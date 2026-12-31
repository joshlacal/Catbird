//
//  ComposerAccountSwitchRoutingTests.swift
//  CatbirdTests
//

import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Composer Account Switch Active-Client Routing")
struct ComposerAccountSwitchRoutingTests {
  @Test("Alternate-account GIF embed uploads preview blob through resolveActivePostingClient()")
  @MainActor
  func alternateAccountGifEmbedRoutesThroughActivePostingClient() async throws {
    let primaryDID = "did:plc:primarygif1"
    let altDID = "did:plc:altgif2"
    let harness = try await ComposerAccountSwitchHarness.make(primaryDID: primaryDID)
    defer { harness.appState.cleanup() }

    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    harness.viewModel.selectPostingAccountInPlace(altAccount)

    let gif = ComposerAccountSwitchFixtures.makeTenorGif(
      previewURL: "https://media.tenor.test/preview.jpg"
    )
    let embed = try await harness.viewModel.createGifEmbed(gif)

    let uploads = await harness.recorder.entries
    let resolvedDIDs = await harness.recorder.resolvedAlternateDIDs
    #expect(resolvedDIDs == [altDID])
    #expect(uploads.map(\.clientLabel) == ["alt"])

    if case .appBskyEmbedExternal(let externalEmbed) = embed {
      #expect(externalEmbed.external.thumb?.ref?.cid.string == uploads.first?.cid)
    } else {
      Issue.record("Expected external embed for GIF")
    }
  }

  @Test("Thread entries isolate link-card thumbnails, GIFs, images, and mentions for alternate account")
  @MainActor
  func threadEntriesIsolateLinkCardsGifsImagesAndMentionsForAlternateAccount() async throws {
    let primaryDID = "did:plc:primarythread1"
    let altDID = "did:plc:altthread2"
    let harness = try await ComposerAccountSwitchHarness.make(primaryDID: primaryDID)
    defer { harness.appState.cleanup() }

    let viewModel = harness.viewModel
    let capture = MultiAccountThreadSubmitCapture()
    let primaryStaleBlob = Blob(
      type: "blob",
      ref: ATProtoLink(cid: CID.fromDAGCBOR(Data("primary-thread-stale".utf8))),
      mimeType: "image/jpeg",
      size: harness.thumbJPEG.count
    )
    configureThreadEntries(on: viewModel, staleBlob: primaryStaleBlob, capture: capture)

    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(altAccount)
    #expect(viewModel.urlCards["https://example.com/thread-0"]?.thumbnailBlob == nil)
    #expect(viewModel.threadEntries[0].urlCards["https://example.com/thread-0"]?.thumbnailBlob == nil)
    #expect(viewModel.threadEntries[1].urlCards["https://example.com/thread-1"]?.thumbnailBlob == nil)
    #expect(viewModel.threadEntries.count == 3)

    #expect(try await viewModel.createThread())
    try await verifyThreadUploads(
      recorder: harness.recorder,
      capture: capture,
      staleBlobCID: primaryStaleBlob.ref?.cid.string
    )

    let photoItem = try ComposerAccountSwitchFixtures.makeLoadedPhoto(altText: "Alt photo")
    let imagesEmbed = try await viewModel.createImagesEmbed(items: [photoItem])
    if case .appBskyEmbedImages(let images) = imagesEmbed {
      #expect(images.images.count == 1)
    } else {
      Issue.record("Expected images embed for alternate account")
    }
    let allUploads = await harness.recorder.entries
    #expect(allUploads.count == 4)
    #expect(allUploads.allSatisfy { $0.clientLabel == "alt" })
  }

  @MainActor
  private func configureThreadEntries(
    on viewModel: PostComposerViewModel,
    staleBlob: Blob,
    capture: MultiAccountThreadSubmitCapture
  ) {
    let cardURL0 = "https://example.com/thread-0"
    let cardURL1 = "https://example.com/thread-1"
    var entry0 = ThreadEntry(text: "Entry 0 @alice.test \(cardURL0)")
    entry0.urlCards = [
      cardURL0: URLCardResponse(
        error: "", likelyType: "html", url: cardURL0, title: "Thread Card 0",
        description: "", image: "https://example.com/t0.jpg",
        sourceURL: cardURL0, thumbnailBlob: staleBlob
      )
    ]
    entry0.selectedEmbedURL = cardURL0

    var entry1 = ThreadEntry(text: "Entry 1 \(cardURL1)")
    entry1.urlCards = [
      cardURL1: URLCardResponse(
        error: "", likelyType: "html", url: cardURL1, title: "Thread Card 1",
        description: "", image: "https://example.com/t1.jpg",
        sourceURL: cardURL1, thumbnailBlob: staleBlob
      )
    ]
    entry1.selectedEmbedURL = cardURL1

    var entry2 = ThreadEntry(text: "Entry 2 gif")
    entry2.selectedGif = ComposerAccountSwitchFixtures.makeTenorGif(
      previewURL: "https://media.tenor.test/thread-gif.jpg"
    )

    viewModel.isThreadMode = true
    viewModel.threadEntries = [entry0, entry1, entry2]
    viewModel.currentThreadIndex = 0
    viewModel.loadEntryState()
    viewModel.mentionSearchForTesting = { handle in
      guard handle == "alice.test" else { return nil }
      return AppBskyActorDefs.ProfileViewBasic(
        did: try DID(didString: "did:plc:alice000000000000000001"),
        handle: try Handle(handleString: "alice.test"),
        displayName: "Alice", pronouns: nil, avatar: nil, associated: nil,
        viewer: nil, labels: nil, createdAt: nil, verification: nil, status: nil, debug: nil
      )
    }
    viewModel.threadSubmitForTesting = { posts, facets, embeds in
      await capture.record(posts: posts, facets: facets, embeds: embeds)
    }
  }

  private func verifyThreadUploads(
    recorder: RecordedClientUploads,
    capture: MultiAccountThreadSubmitCapture,
    staleBlobCID: String?
  ) async throws {
    let uploads = await recorder.entries
    #expect(uploads.count == 3)
    #expect(uploads.allSatisfy { $0.clientLabel == "alt" })

    let submittedEmbeds = await capture.embeds
    let submittedFacets = await capture.facets
    #expect(submittedEmbeds.count == 3)
    #expect(submittedFacets[0].isEmpty == false)

    let altUploadCIDs = Set(uploads.map(\.cid))
    for (index, embed) in submittedEmbeds.enumerated() {
      if case .appBskyEmbedExternal(let external) = embed {
        let thumbCID = try #require(external.external.thumb?.ref?.cid.string)
        #expect(altUploadCIDs.contains(thumbCID), "Entry \(index) must attach an alt-PDS blob")
        #expect(thumbCID != staleBlobCID)
      } else {
        Issue.record("Entry \(index) expected external embed")
      }
    }
  }
}
