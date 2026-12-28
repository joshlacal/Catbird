import Foundation
import Testing
@testable import Catbird

@Suite("GIF Light-Table")
struct GifLightTableTests {
  private func makeMediaItem(
    url: String = "https://example.com/clip.mp4",
    dims: [Int] = [320, 240],
    duration: Double? = nil
  ) -> TenorMediaItem {
    TenorMediaItem(
      url: url,
      dims: dims,
      duration: duration,
      preview: "",
      size: nil
    )
  }

  private func makeGif(
    id: String = "gif-123",
    description: String = "Orange tabby cat bobbing head",
    mp4Duration: Double? = 2.4,
    tinyMP4Duration: Double? = 2.4
  ) -> TenorGif {
    TenorGif(
      id: id,
      title: "Happy Cat",
      content_description: description,
      itemurl: "https://klipy.com/gifs/happy-cat",
      url: "https://klipy.com/gifs/happy-cat",
      tags: ["cat", "happy"],
      media_formats: TenorMediaFormats(
        gif: nil,
        mediumgif: nil,
        tinygif: nil,
        nanogif: nil,
        mp4: mp4Duration.map { makeMediaItem(duration: $0) },
        loopedmp4: nil,
        tinymp4: tinyMP4Duration.map { makeMediaItem(duration: $0) },
        nanomp4: nil,
        webm: nil,
        tinywebm: nil,
        nanowebm: nil,
        webp: nil,
        gifpreview: nil,
        tinygifpreview: nil,
        nanogifpreview: nil
      ),
      created: 1_700_000_000,
      flags: [],
      hasaudio: false,
      content_description_source: "klipy"
    )
  }

  @Test("Playback policy blocks autoplay when Reduce Motion is enabled or tile is offscreen")
  func playbackPolicyRespectsReduceMotionAndVisibility() {
    #expect(
      GifPlaybackPolicy.shouldAutoplay(
        isVisible: true,
        isSceneActive: true,
        reduceMotion: false
      )
    )
    #expect(
      !GifPlaybackPolicy.shouldAutoplay(
        isVisible: true,
        isSceneActive: true,
        reduceMotion: true
      )
    )
    #expect(
      GifPlaybackPolicy.shouldAutoplay(
        isVisible: true,
        isSceneActive: true,
        reduceMotion: true,
        allowsPlaybackUnderReduceMotion: true
      )
    )
    #expect(
      !GifPlaybackPolicy.shouldAutoplay(
        isVisible: false,
        isSceneActive: true,
        reduceMotion: false
      )
    )
    #expect(
      !GifPlaybackPolicy.shouldAutoplay(
        isVisible: true,
        isSceneActive: false,
        reduceMotion: false
      )
    )
  }

  @Test("Scrubber formatter formats tabular loop timestamps and clamps invalid inputs")
  func scrubberFormatterFormatsAndClamps() {
    #expect(GifScrubberFormatter.format(currentSeconds: 1.2, totalSeconds: 2.4) == "1.2s / 2.4s")
    #expect(GifScrubberFormatter.format(currentSeconds: 5.0, totalSeconds: 2.4) == "2.4s / 2.4s")
    #expect(GifScrubberFormatter.format(currentSeconds: 0.8, totalSeconds: 0) == "0.8s")
    #expect(GifScrubberFormatter.format(currentSeconds: -1.0, totalSeconds: 2.4) == "0.0s / 2.4s")
    #expect(GifScrubberFormatter.format(currentSeconds: .nan, totalSeconds: .infinity) == "0.0s")

    #expect(GifScrubberFormatter.clampedFraction(-0.25) == 0)
    #expect(GifScrubberFormatter.clampedFraction(0.5) == 0.5)
    #expect(GifScrubberFormatter.clampedFraction(1.75) == 1)
    #expect(GifScrubberFormatter.clampedFraction(.nan) == 0)
  }

  @Test("TenorGif updates content_description and resolves estimatedLoopDuration")
  func tenorGifAltTextAndDurationHelpers() {
    let original = makeGif(description: "Original description", mp4Duration: 2.4)
    let updated = original.withContentDescription("Edited alt text")

    #expect(updated.id == original.id)
    #expect(updated.url == original.url)
    #expect(updated.content_description == "Edited alt text")
    #expect(updated.estimatedLoopDuration == 2.4)

    let fallbackOnly = makeGif(mp4Duration: nil, tinyMP4Duration: 1.6)
    #expect(fallbackOnly.estimatedLoopDuration == 1.6)

    let unknownDuration = makeGif(mp4Duration: nil, tinyMP4Duration: nil)
    #expect(unknownDuration.estimatedLoopDuration == 0)
  }
}

extension GifLightTableTests {
  @Test("Stale pagination after searching for a new query does not append or overwrite state")
  func stalePaginationAfterNewSearchIsIgnored() {
    var state = GifSearchPaginationState()
    let gifA1 = makeGif(id: "a-1")
    let gifA2 = makeGif(id: "a-2")
    let gifB1 = makeGif(id: "b-1")
    let gifB2 = makeGif(id: "b-2")

    guard let searchA = state.beginSearch(query: "cats") else {
      Issue.record("Expected search token for query A")
      return
    }
    let appliedSearchA = state.applySearchSuccess(searchA, results: [gifA1], nextCursor: "cursor-a-1")
    #expect(appliedSearchA)

    guard let pageA = state.beginPagination() else {
      Issue.record("Expected pagination token for query A")
      return
    }
    #expect(state.isLoadingMore)

    guard let searchB = state.beginSearch(query: "dogs") else {
      Issue.record("Expected search token for query B")
      return
    }
    let appliedSearchB = state.applySearchSuccess(searchB, results: [gifB1], nextCursor: "cursor-b-1")
    #expect(appliedSearchB)

    guard let pageB = state.beginPagination() else {
      Issue.record("Expected pagination token for query B")
      return
    }
    #expect(state.isLoadingMore)

    let appliedStalePageA = state.applyPaginationSuccess(pageA, results: [gifA2], nextCursor: "cursor-a-2")
    #expect(!appliedStalePageA)
    #expect(state.gifs.map(\.id) == ["b-1"])
    #expect(state.nextCursor == "cursor-b-1")
    #expect(state.isLoadingMore)

    let appliedStaleFailureA = state.applyPaginationFailure(pageA)
    #expect(!appliedStaleFailureA)
    #expect(state.isLoadingMore)

    let appliedPageB = state.applyPaginationSuccess(pageB, results: [gifB1, gifB2], nextCursor: "cursor-b-2")
    #expect(appliedPageB)
    #expect(state.gifs.map(\.id) == ["b-1", "b-2"])
    #expect(state.nextCursor == "cursor-b-2")
    #expect(!state.isLoadingMore)
  }

  @Test("Stale pagination after Clear is ignored for both success and failure")
  func stalePaginationAfterClearIsIgnored() {
    var state = GifSearchPaginationState()
    let gifA1 = makeGif(id: "a-1")
    let gifA2 = makeGif(id: "a-2")

    guard let searchA = state.beginSearch(query: "cats") else {
      Issue.record("Expected search token for query A")
      return
    }
    let appliedSearchA = state.applySearchSuccess(searchA, results: [gifA1], nextCursor: "cursor-a-1")
    #expect(appliedSearchA)

    guard let pageA = state.beginPagination() else {
      Issue.record("Expected pagination token for query A")
      return
    }

    state.clear()
    #expect(state.gifs.isEmpty)
    #expect(state.nextCursor == nil)
    #expect(state.currentQuery == nil)
    #expect(!state.showingSearch)
    #expect(!state.isLoadingMore)

    let appliedStalePageA = state.applyPaginationSuccess(pageA, results: [gifA2], nextCursor: "cursor-a-2")
    let appliedStaleFailureA = state.applyPaginationFailure(pageA)
    #expect(!appliedStalePageA)
    #expect(!appliedStaleFailureA)
    #expect(state.gifs.isEmpty)
    #expect(state.nextCursor == nil)
    #expect(!state.showingSearch)
    #expect(!state.isLoadingMore)
  }

  @Test("New search with identical text rejects stale search and pagination responses")
  func sameTextNewSearchRejectsStaleResponses() {
    var state = GifSearchPaginationState()
    let staleGif = makeGif(id: "stale-cat")
    let freshGif = makeGif(id: "fresh-cat")

    guard let firstSearch = state.beginSearch(query: "cats") else {
      Issue.record("Expected first search token")
      return
    }
    let appliedFirstSearch = state.applySearchSuccess(firstSearch, results: [staleGif], nextCursor: "cursor-1")
    #expect(appliedFirstSearch)

    guard let stalePage = state.beginPagination() else {
      Issue.record("Expected first pagination token")
      return
    }

    guard let secondSearch = state.beginSearch(query: "cats") else {
      Issue.record("Expected second search token with same text")
      return
    }

    let appliedStaleSearchFailure = state.applySearchFailure(firstSearch)
    #expect(!appliedStaleSearchFailure)
    #expect(!state.searchFailed)
    #expect(state.isLoading)

    let appliedSecondSearch = state.applySearchSuccess(secondSearch, results: [freshGif], nextCursor: "cursor-1")
    #expect(appliedSecondSearch)
    guard let freshPage = state.beginPagination() else {
      Issue.record("Expected second pagination token")
      return
    }

    let appliedStalePageSuccess = state.applyPaginationSuccess(
      stalePage,
      results: [staleGif],
      nextCursor: "stale-next"
    )
    let appliedStalePageFailure = state.applyPaginationFailure(stalePage)
    #expect(!appliedStalePageSuccess)
    #expect(!appliedStalePageFailure)
    #expect(state.gifs.map(\.id) == ["fresh-cat"])
    #expect(state.nextCursor == "cursor-1")
    #expect(state.isLoadingMore)

    let appliedFreshPageFailure = state.applyPaginationFailure(freshPage)
    #expect(appliedFreshPageFailure)
    #expect(!state.isLoadingMore)
    #expect(state.nextCursor == "cursor-1")
  }

  @Test("First tap after paused hold-scrub plays immediately with synced accessibility label")
  func firstPlayAfterPausedHoldScrub() {
    var playback = GifLightTablePlaybackState()

    let initial = playback.configureInitialPlayback(
      hasInitialExternalScrub: false,
      reduceMotion: false
    )
    #expect(initial == .play)
    #expect(playback.isPlaying)
    #expect(playback.toggleAccessibilityLabel == "Pause GIF preview")

    let scrubbed = playback.applyExternalScrub()
    #expect(scrubbed == .pause)
    #expect(!playback.isPlaying)
    #expect(playback.toggleAccessibilityLabel == "Play GIF preview")

    let resumed = playback.togglePlayback()
    #expect(resumed == .play)
    #expect(playback.isPlaying)
    #expect(playback.toggleAccessibilityLabel == "Pause GIF preview")
  }

  @Test("Playback state and accessibility label stay synced when Reduce Motion prevents resuming")
  func reduceMotionTrackScrubKeepsStateAndLabelSynced() {
    var playback = GifLightTablePlaybackState()

    let initial = playback.configureInitialPlayback(
      hasInitialExternalScrub: false,
      reduceMotion: true
    )
    #expect(initial == .pause)
    #expect(!playback.isPlaying)
    #expect(playback.toggleAccessibilityLabel == "Play GIF preview")

    let started = playback.togglePlayback()
    #expect(started == .play)
    #expect(playback.isPlaying)
    #expect(playback.toggleAccessibilityLabel == "Pause GIF preview")

    let pausedForScrub = playback.beginTrackScrub()
    #expect(pausedForScrub == .pause)
    #expect(!playback.isPlaying)
    #expect(playback.toggleAccessibilityLabel == "Play GIF preview")

    let stayedPaused = playback.endTrackScrub(reduceMotion: true)
    #expect(stayedPaused == .pause)
    #expect(!playback.isPlaying)
    #expect(playback.toggleAccessibilityLabel == "Play GIF preview")

    let resumedManually = playback.togglePlayback()
    #expect(resumedManually == .play)
    #expect(playback.isPlaying)
    #expect(playback.toggleAccessibilityLabel == "Pause GIF preview")

    let pausedAgain = playback.beginTrackScrub()
    let resumedAfterScrub = playback.endTrackScrub(reduceMotion: false)
    #expect(pausedAgain == .pause)
    #expect(resumedAfterScrub == .play)
    #expect(playback.isPlaying)
    #expect(playback.toggleAccessibilityLabel == "Pause GIF preview")
  }
}
