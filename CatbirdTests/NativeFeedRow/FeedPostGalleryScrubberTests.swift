#if os(iOS)
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  // MARK: - Gallery Scrubber Tests

  @Suite("Feed post gallery scrubber")
  @MainActor
  struct FeedPostGalleryScrubberTests {
    private static let frame = CGRect(x: 0, y: 0, width: 320, height: 200)

    private static func images(_ count: Int) -> [AppBskyEmbedImages.ViewImage] {
      (0..<count).map { index in
        let uri = URI(uriString: "https://cdn.bsky.app/img/scrub-\(index).jpg")
        return AppBskyEmbedImages.ViewImage(
          thumb: uri, fullsize: uri, alt: "Image \(index)",
          aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 1200, height: 900))
      }
    }

    private static func show(
      _ count: Int, in carousel: FeedPostGalleryCarouselView, contentSize: UIContentSizeCategory = .large
    ) {
      carousel.configure(
        images: images(count), height: frame.height,
        typography: NativeFeedRowTestFactory.typography(contentSize: contentSize), colors: .fallback)
      carousel.layoutIfNeeded()
    }

    /// A carousel outside a window jumps to photos without an animation.
    private static func carousel(photos count: Int) -> FeedPostGalleryCarouselView {
      let carousel = FeedPostGalleryCarouselView(frame: frame)
      show(count, in: carousel)
      return carousel
    }

    @Test("It shows the position in the bottom corner over a full touch target")
    func positionAndTouchTarget() throws {
      let carousel = Self.carousel(photos: 7)
      let scrubber = try #require(carousel.scrubberForTesting)
      scrubber.layoutIfNeeded()
      #expect(!scrubber.isHidden)
      #expect(scrubber.positionTextForTesting == "1 / 7")
      #expect(min(scrubber.bounds.width, scrubber.bounds.height) >= ControlHeight.minHitTarget)
      #expect(scrubber.bounds.contains(scrubber.capsuleFrameForTesting))
      #expect(carousel.bounds.contains(scrubber.frame))
      #expect(scrubber.frame.midX > carousel.bounds.midX && scrubber.frame.midY > carousel.bounds.midY)
      let center = CGPoint(x: scrubber.frame.midX, y: scrubber.frame.midY)
      #expect(carousel.hitTest(center, with: nil)?.isDescendant(of: scrubber) == true)
    }

    @Test("It stays inside the carousel at the largest text size")
    func largestTextSize() throws {
      let carousel = FeedPostGalleryCarouselView(frame: Self.frame)
      Self.show(12, in: carousel, contentSize: .accessibilityExtraExtraExtraLarge)
      let scrubber = try #require(carousel.scrubberForTesting)
      #expect(carousel.bounds.contains(scrubber.frame))
    }

    @Test("Each activation goes to the next photo, and from the last to the first")
    func activationWraps() throws {
      let carousel = Self.carousel(photos: 4)
      let scrubber = try #require(carousel.scrubberForTesting)
      var offsets = [carousel.scrollViewForTesting.contentOffset.x]
      for expected in ["2 / 4", "3 / 4", "4 / 4"] {
        #expect(scrubber.accessibilityActivate())
        #expect(scrubber.positionTextForTesting == expected)
        offsets.append(carousel.scrollViewForTesting.contentOffset.x)
      }
      #expect(offsets == offsets.sorted() && offsets[1] > offsets[0])
      #expect(scrubber.accessibilityActivate())
      #expect(scrubber.positionTextForTesting == "1 / 4")
      #expect(carousel.scrollViewForTesting.contentOffset.x == 0)
    }

    @Test("A sideways drag steps through the photos and stops at the ends; a vertical one is the feed's")
    func dragSteps() throws {
      let carousel = Self.carousel(photos: 5)
      let scrubber = try #require(carousel.scrubberForTesting)
      #expect(!scrubber.beginDrag(movement: CGPoint(x: 4, y: 30)))
      #expect(scrubber.positionTextForTesting == "1 / 5")

      #expect(scrubber.beginDrag(movement: CGPoint(x: 30, y: 4)))
      scrubber.continueDrag(translationX: GalleryScrubberDrag.pointsPerStep * 2)
      #expect(scrubber.positionTextForTesting == "3 / 5")
      scrubber.continueDrag(translationX: GalleryScrubberDrag.pointsPerStep * 40)
      #expect(scrubber.positionTextForTesting == "5 / 5")
      scrubber.continueDrag(translationX: -GalleryScrubberDrag.pointsPerStep * 40)
      #expect(scrubber.positionTextForTesting == "1 / 5")
    }

    @Test("Swiping the photos moves the position too, past a photo the scrubber chose")
    func followsSwipes() throws {
      let carousel = Self.carousel(photos: 6)
      let scrubber = try #require(carousel.scrubberForTesting)
      let scrollView = carousel.scrollViewForTesting
      let second = try #require(carousel.tileViewForTesting(at: 2))
      #expect(scrubber.accessibilityActivate())
      scrollView.setContentOffset(CGPoint(x: second.frame.minX, y: 0), animated: false)
      #expect(scrubber.positionTextForTesting == "3 / 6")
      scrollView.setContentOffset(
        CGPoint(x: scrollView.contentSize.width - scrollView.bounds.width, y: 0), animated: false)
      #expect(scrubber.positionTextForTesting == "6 / 6")
    }

    @Test("VoiceOver adjusts it a photo at a time and hears the position")
    func accessibility() throws {
      let carousel = Self.carousel(photos: 3)
      let scrubber = try #require(carousel.scrubberForTesting)
      #expect(scrubber.accessibilityTraits.contains(.adjustable))
      #expect(scrubber.accessibilityValue == "Image 1 of 3")
      scrubber.accessibilityDecrement()
      #expect(scrubber.accessibilityValue == "Image 1 of 3")
      scrubber.accessibilityIncrement()
      scrubber.accessibilityIncrement()
      scrubber.accessibilityIncrement()
      #expect(scrubber.accessibilityValue == "Image 3 of 3")
      let elements = try #require(carousel.accessibilityElements as? [UIView])
      #expect(elements.count == 4 && elements.last === scrubber)
    }

    @Test("A single photo has none, and a reused row starts at its first photo")
    func reuse() throws {
      let carousel = Self.carousel(photos: 5)
      let scrubber = try #require(carousel.scrubberForTesting)
      #expect(scrubber.accessibilityActivate())

      carousel.prepareForReuse()
      Self.show(1, in: carousel)
      #expect(scrubber.isHidden)
      #expect(carousel.accessibilityElements?.count == 1)

      carousel.prepareForReuse()
      Self.show(8, in: carousel)
      #expect(!scrubber.isHidden)
      #expect(scrubber.positionTextForTesting == "1 / 8")
      #expect(carousel.scrollViewForTesting.contentOffset.x == 0)
      #expect(Self.carousel(photos: 1).scrubberForTesting == nil)
    }

    @Test("With Reduce Motion on, it jumps to the photo")
    func reducedMotionJumps() throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let controller = UIViewController()
      window.rootViewController = controller
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }
      let carousel = Self.carousel(photos: 5)
      controller.view.addSubview(carousel)
      carousel.reducesMotion = true
      let scrubber = try #require(carousel.scrubberForTesting)
      let second = try #require(carousel.tileViewForTesting(at: 1))
      #expect(scrubber.accessibilityActivate())
      #expect(abs(carousel.scrollViewForTesting.contentOffset.x - second.frame.minX) < 1)
    }
  }
#endif
