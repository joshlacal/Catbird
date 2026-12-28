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
    description: String = "Orange tabby cat bobbing head",
    mp4Duration: Double? = 2.4,
    tinyMP4Duration: Double? = 2.4
  ) -> TenorGif {
    TenorGif(
      id: "gif-123",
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
