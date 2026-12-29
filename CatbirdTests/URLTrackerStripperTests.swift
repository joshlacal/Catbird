//
//  URLTrackerStripperTests.swift
//  CatbirdTests
//

import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("URL Tracker Parameter Stripper")
struct URLTrackerStripperTests {
  @Test("Preserves YouTube functional params v, t, list while stripping si and utm_source")
  func preservesYouTubeFunctionalParams() {
    let original =
      "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=90s&list=PL123&si=shareToken99&utm_source=twitter&utm_medium=social"
    let (cleaned, stripped) = URLTrackerStripper.stripTrackingParameters(from: original)

    #expect(cleaned == "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=90s&list=PL123")
    #expect(stripped == ["si", "utm_source", "utm_medium"])
  }

  @Test("Strips s and t on X/Twitter share domains while preserving them on non-Twitter hosts")
  func stripsSAndTOnlyOnXTwitterDomains() {
    let xCases = [
      "https://x.com/alice/status/123456?s=20&t=abcXYZ",
      "https://twitter.com/alice/status/123456?s=46&t=def123",
      "https://mobile.twitter.com/alice/status/123456?s=21&t=ghi456&utm_campaign=share",
      "https://vxtwitter.com/alice/status/123456?s=19&t=jkl789",
      "https://fxtwitter.com/alice/status/123456?s=20&t=mno012"
    ]
    for url in xCases {
      let (cleaned, stripped) = URLTrackerStripper.stripTrackingParameters(from: url)
      #expect(!cleaned.contains("?"), "Empty query delimiter should be removed for \(url)")
      #expect(stripped.contains("s"))
      #expect(stripped.contains("t"))
    }

    let nonTwitter = "https://example.com/search?s=catbird&t=90&page=2&fbclid=fb123"
    let (cleanedOther, strippedOther) = URLTrackerStripper.stripTrackingParameters(from: nonTwitter)
    #expect(cleanedOther == "https://example.com/search?s=catbird&t=90&page=2")
    #expect(strippedOther == ["fbclid"])
  }

  @Test("Preserves GitHub line anchors, pagination keys, and removes dangling question mark")
  func preservesFragmentsAndCleansEmptyQuery() {
    let github =
      "https://github.com/catbird/app/blob/main/Sources/App.swift?utm_source=ios&utm_id=42#L10-L24"
    let (cleanedGH, strippedGH) = URLTrackerStripper.stripTrackingParameters(from: github)
    #expect(cleanedGH == "https://github.com/catbird/app/blob/main/Sources/App.swift#L10-L24")
    #expect(!cleanedGH.contains("?"))
    #expect(strippedGH == ["utm_source", "utm_id"])

    let allTrackers =
      "https://news.example.org/story?utm_source=a&utm_medium=b&utm_campaign=c&utm_term=d&utm_content=e&utm_id=f&si=g&fbclid=h&gclid=i&dclid=j&igshid=k&mc_cid=l&mc_eid=m&yclid=n&_hsenc=o&_hsmi=p&mkt_tok=q"
    let (cleanedAll, strippedAll) = URLTrackerStripper.stripTrackingParameters(from: allTrackers)
    #expect(cleanedAll == "https://news.example.org/story")
    #expect(strippedAll.count == 17)
  }

  @Test("Multi-byte emoji prefix produces byte-exact Petrel UTF-8 facets and Undo restores originals")
  func utf8ByteSliceFacetsAndUndoRestoration() throws {
    let prefix = "🚀✨🔥 Watch: "
    let originalURL = "https://www.youtube.com/watch?v=abc123&t=90s&si=tracker99&utm_source=share"
    let cleanedURL = "https://www.youtube.com/watch?v=abc123&t=90s"

    let pasteApplication = URLTrackerStripper.applyPaste(
      originalPastedText: originalURL,
      into: prefix,
      replacingUTF16Range: NSRange(location: (prefix as NSString).length, length: 0)
    )

    #expect(pasteApplication.cleanedPostText == prefix + cleanedURL)
    let undoState = try #require(pasteApplication.undoState)
    #expect(undoState.strippedParameters == ["si", "utm_source"])
    #expect(undoState.cleanedURLCount == 1)

    let expectedByteStart = prefix.utf8.count
    try Self.assertLinkFacet(
      in: pasteApplication.facets,
      byteStart: expectedByteStart,
      byteEnd: (prefix + cleanedURL).utf8.count,
      expectedURI: cleanedURL
    )

    let restored = URLTrackerStripper.undo(
      undoState,
      currentText: pasteApplication.cleanedPostText,
      currentLinkFacets: pasteApplication.updatedLinkFacets
    )
    #expect(restored.restoredPostText == prefix + originalURL)
    try Self.assertLinkFacet(
      in: restored.facets,
      byteStart: expectedByteStart,
      byteEnd: (prefix + originalURL).utf8.count,
      expectedURI: originalURL
    )
  }

  @Test("PostComposerViewModel records cleaned paste and restores original text on Undo")
  @MainActor
  func composerViewModelCleanAndUndo() async throws {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://127.0.0.1")))
    let appState = AppState(userDID: "did:plc:strippertest", client: client)
    defer { appState.cleanup() }

    let viewModel = PostComposerViewModel(appState: appState)
    let prefix = "🎧 "
    let pasted = "https://x.com/catbird/status/999?s=20&t=abc"
    let stripResult = URLTrackerStripper.stripTrackingParameters(in: pasted)
    #expect(stripResult.didStrip)

    let facets = viewModel.recordCleanedTrackingLinkPaste(
      stripResult,
      previousText: prefix,
      previousSelection: NSRange(location: (prefix as NSString).length, length: 0),
      previousLinkFacets: []
    )

    #expect(viewModel.postText == "🎧 https://x.com/catbird/status/999")
    #expect(viewModel.cleanedTrackingLinkUndo != nil)
    try Self.assertLinkFacet(
      in: facets,
      byteStart: prefix.utf8.count,
      byteEnd: viewModel.postText.utf8.count,
      expectedURI: "https://x.com/catbird/status/999"
    )

    let restoredRange = viewModel.undoCleanedTrackingLink()
    #expect(restoredRange != nil)
    #expect(viewModel.postText == prefix + pasted)
    #expect(viewModel.cleanedTrackingLinkUndo == nil)
  }

  private static func assertLinkFacet(
    in facets: [AppBskyRichtextFacet],
    byteStart: Int,
    byteEnd: Int,
    expectedURI: String
  ) throws {
    let facet = try #require(
      facets.first { candidate in
        candidate.features.contains {
          if case .appBskyRichtextFacetLink = $0 { return true }
          return false
        }
      }
    )
    #expect(facet.index.byteStart == byteStart)
    #expect(facet.index.byteEnd == byteEnd)
    if case .appBskyRichtextFacetLink(let linkFeature) = facet.features.first {
      #expect(linkFeature.uri.uriString() == expectedURI)
    } else {
      Issue.record("Expected link facet feature")
    }
  }
}
