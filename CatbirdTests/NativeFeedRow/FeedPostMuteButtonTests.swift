#if os(iOS)
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("Native feed row mute button")
  struct FeedPostMuteButtonTests {
    @Test("True Black and Reduce Transparency draw an opaque circle")
    func opaqueSurface() {
      #expect(FeedPostMuteButton.surface(isTrueBlack: true, reduceTransparency: false) == .opaque)
      #expect(FeedPostMuteButton.surface(isTrueBlack: false, reduceTransparency: true) == .opaque)
    }

    @Test("Everything else draws glass, or a blur before iOS 26")
    func translucentSurface() {
      let surface = FeedPostMuteButton.surface(isTrueBlack: false, reduceTransparency: false)
      if #available(iOS 26.0, *) {
        #expect(surface == .glass)
      } else {
        #expect(surface == .blur)
      }
    }

    @Test("The glyph follows the mute state and stays dark-themed")
    func glyphFollowsMuteState() throws {
      let button = FeedPostMuteButton()
      #expect(button.overrideUserInterfaceStyle == .dark)
      button.apply(isMuted: true, colors: .fallback)
      let muted = try #require(button.configuration?.image)
      button.apply(isMuted: false, colors: .fallback)
      let unmuted = try #require(button.configuration?.image)
      #expect(muted != unmuted)
      button.apply(isMuted: true, colors: .fallback)
      #expect(button.configuration?.image == muted)
    }

    @Test("The glyph is drawn at the size the SwiftUI button uses")
    func glyphSize() throws {
      let button = FeedPostMuteButton()
      button.apply(isMuted: true, colors: .fallback)
      button.frame = CGRect(x: 0, y: 0, width: button.diameter, height: button.diameter)
      button.layoutIfNeeded()
      let expected = try #require(
        UIImage(
          systemName: "speaker.slash.fill",
          withConfiguration: UIImage.SymbolConfiguration(
            pointSize: CatbirdButtonSize.sm.iconGlyphSize * button.diameter / ControlHeight.sm,
            weight: .semibold,
            scale: .medium)))
      let drawn = try #require(button.imageView)
      #expect(abs(drawn.bounds.width - expected.size.width) <= 1)
      #expect(abs(drawn.bounds.height - expected.size.height) <= 1)
    }

    @Test("Touches count across a 44pt square around the 32pt circle")
    func hitTarget() {
      let button = FeedPostMuteButton()
      button.frame = CGRect(x: 0, y: 0, width: ControlHeight.sm, height: ControlHeight.sm)
      #expect(button.point(inside: CGPoint(x: -5, y: -5), with: nil))
      #expect(button.point(inside: CGPoint(x: 37, y: 37), with: nil))
      #expect(!button.point(inside: CGPoint(x: -7, y: 16), with: nil))
    }

    @Test("The circle sits in the video's bottom trailing corner and stays inside it")
    func placement() {
      let button = FeedPostMuteButton()
      let video = CGRect(x: 0, y: 0, width: 320, height: 180)
      let frame = button.frame(inVideo: video)
      #expect(frame.width == button.diameter)
      #expect(frame.height == button.diameter)
      #expect(video.maxX - frame.maxX == video.maxY - frame.maxY)
      let hitOutset = max(0, (ControlHeight.minHitTarget - frame.width) / 2)
      #expect(video.contains(frame.insetBy(dx: -hitOutset, dy: -hitOutset)))
    }
  }
#endif
