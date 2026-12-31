//
//  ComposerAccountSwitchThumbnailTests.swift
//  CatbirdTests
//

import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Composer Account Switch Thumbnail Cache")
struct ComposerAccountSwitchThumbnailTests {
  @Test("Alternate-account link-card pre-upload ignores primary thumbnailBlob and uploads via alt client")
  @MainActor
  func alternateAccountLinkCardPreUploadIgnoresPrimaryBlob() async throws {
    let primaryDID = "did:plc:primarycard1"
    let altDID = "did:plc:altcard2"
    let harness = try await ComposerAccountSwitchHarness.make(primaryDID: primaryDID)
    defer { harness.appState.cleanup() }

    let viewModel = harness.viewModel
    let cardURL = "https://example.com/shared-article"
    let primaryBlob = Blob(
      type: "blob",
      ref: ATProtoLink(cid: CID.fromDAGCBOR(Data("primary-stale-blob".utf8))),
      mimeType: "image/jpeg",
      size: harness.thumbJPEG.count
    )
    let primaryKey = ThumbnailCacheKey(accountDID: primaryDID, resolvedURL: cardURL)
    let altKey = ThumbnailCacheKey(accountDID: altDID, resolvedURL: cardURL)
    viewModel.thumbnailCache[primaryKey] = primaryBlob

    let cardWithPrimaryBlob = URLCardResponse(
      error: "", likelyType: "html", url: cardURL, title: "Shared Article",
      description: "Summary", image: "https://example.com/thumb.jpg",
      sourceURL: cardURL, thumbnailBlob: primaryBlob
    )
    viewModel.urlCards[cardURL] = cardWithPrimaryBlob
    viewModel.selectedEmbedURL = cardURL
    #expect(viewModel.thumbnailUploadTasks.isEmpty)

    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(altAccount)
    #expect(viewModel.urlCards[cardURL]?.thumbnailBlob == nil)

    let altTask = try #require(viewModel.thumbnailUploadTasks[altKey])
    let preUploadedBlob = await altTask.value
    let embed = await viewModel.createExternalEmbedWithThumbnail(cardWithPrimaryBlob)
    let uploads = await harness.recorder.entries

    #expect(uploads.map(\.clientLabel) == ["alt"])
    #expect(preUploadedBlob?.ref?.cid.string == uploads.first?.cid)
    #expect(viewModel.thumbnailCache[primaryKey]?.ref?.cid.string == primaryBlob.ref?.cid.string)
    #expect(viewModel.thumbnailCache[altKey]?.ref?.cid.string == uploads.first?.cid)
    if case .appBskyEmbedExternal(let externalEmbed) = embed {
      #expect(externalEmbed.external.thumb?.ref?.cid.string == uploads.first?.cid)
      #expect(externalEmbed.external.thumb?.ref?.cid.string != primaryBlob.ref?.cid.string)
    } else {
      Issue.record("Expected external embed for link card")
    }
  }

  @Test("Mid-flight account switch cancels previous thumbnail task and blocks stale cache write")
  @MainActor
  func midFlightAccountSwitchCancelsPreviousThumbnailTask() async throws {
    let primaryDID = "did:plc:primarymid1"
    let altDID = "did:plc:altmid2"
    let primaryDownloadGate = DownloadGate(gatedCallIndex: 1)
    let harness = try await ComposerAccountSwitchHarness.make(
      primaryDID: primaryDID,
      downloadGate: primaryDownloadGate
    )
    defer { harness.appState.cleanup() }

    let viewModel = harness.viewModel
    let cardURL = "https://example.com/midflight"
    let primaryKey = ThumbnailCacheKey(accountDID: primaryDID, resolvedURL: cardURL)
    let altKey = ThumbnailCacheKey(accountDID: altDID, resolvedURL: cardURL)
    viewModel.urlCards[cardURL] = URLCardResponse(
      error: "", likelyType: "html", url: cardURL, title: "Midflight Card",
      description: "", image: "https://example.com/midflight.jpg", sourceURL: cardURL
    )
    viewModel.selectedEmbedURL = cardURL

    let primaryTask = try #require(viewModel.thumbnailUploadTasks[primaryKey])
    await primaryDownloadGate.waitUntilStarted()

    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(altAccount)
    #expect(primaryTask.isCancelled)
    #expect(viewModel.thumbnailUploadTasks[primaryKey] == nil)

    let altTask = try #require(viewModel.thumbnailUploadTasks[altKey])
    await primaryDownloadGate.release()
    let primaryResult = await primaryTask.value
    let altResult = await altTask.value
    let uploads = await harness.recorder.entries

    #expect(primaryResult == nil)
    #expect(altResult != nil)
    #expect(uploads.map(\.clientLabel) == ["alt"])
    #expect(viewModel.thumbnailCache[primaryKey] == nil)
    #expect(viewModel.thumbnailCache[altKey]?.ref?.cid.string == uploads.first?.cid)
    #expect(viewModel.urlCards[cardURL]?.thumbnailBlob?.ref?.cid.string == uploads.first?.cid)
  }

  @Test("Switching Primary -> Alternate -> Primary cancels alt upload and reuses primary cached blob")
  @MainActor
  func rapidAccountToggleReusesPrimaryCachedBlob() async throws {
    let primaryDID = "did:plc:primarytoggle1"
    let altDID = "did:plc:alttoggle2"
    let altDownloadGate = DownloadGate(gatedCallIndex: 2)
    let harness = try await ComposerAccountSwitchHarness.make(
      primaryDID: primaryDID,
      downloadGate: altDownloadGate
    )
    defer { harness.appState.cleanup() }

    let viewModel = harness.viewModel
    let cardURL = "https://example.com/toggle-card"
    let primaryKey = ThumbnailCacheKey(accountDID: primaryDID, resolvedURL: cardURL)
    let altKey = ThumbnailCacheKey(accountDID: altDID, resolvedURL: cardURL)
    let card = URLCardResponse(
      error: "", likelyType: "html", url: cardURL, title: "Toggle Card",
      description: "", image: "https://example.com/toggle.jpg", sourceURL: cardURL
    )
    viewModel.urlCards[cardURL] = card
    viewModel.selectedEmbedURL = cardURL

    let primaryTask = try #require(viewModel.thumbnailUploadTasks[primaryKey])
    let primaryBlob = try #require(await primaryTask.value)
    #expect((await harness.recorder.entries).map(\.clientLabel) == ["primary"])

    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(altAccount)
    let altTask = try #require(viewModel.thumbnailUploadTasks[altKey])
    await altDownloadGate.waitUntilStarted()

    let primaryAccount = ComposerPostingAccount(
      did: primaryDID, handle: "primary.bsky.social", displayName: "Primary", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(primaryAccount)
    #expect(altTask.isCancelled)
    #expect(viewModel.thumbnailUploadTasks.isEmpty)

    await altDownloadGate.release()
    #expect(await altTask.value == nil)

    let embed = await viewModel.createExternalEmbedWithThumbnail(card)
    #expect((await harness.recorder.entries).map(\.clientLabel) == ["primary"])
    #expect(viewModel.thumbnailCache[altKey] == nil)
    if case .appBskyEmbedExternal(let externalEmbed) = embed {
      #expect(externalEmbed.external.thumb?.ref?.cid.string == primaryBlob.ref?.cid.string)
    } else {
      Issue.record("Expected external embed reusing primary blob")
    }
  }
}
