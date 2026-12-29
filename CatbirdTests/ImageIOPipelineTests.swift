import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Catbird

@Suite("ImageIO pipeline")
struct ImageIOPipelineTests {
  private typealias Fixtures = ComposerHEIFFixtures

  // MARK: - Shared Blob Limit

  @Test("Profile and composer upload paths share the same Bluesky blob byte ceiling")
  func sharedBlobByteLimit() {
    #expect(BlueskyBlobLimits.maxImageBytes == 976_560)
    #expect(ProfileImagePreparation.maxImageBytes == BlueskyBlobLimits.maxImageBytes)
    #expect(ComposerImagePreparation.uploadMaxBytes == BlueskyBlobLimits.maxImageBytes)
  }

  // MARK: - Source Creation & Primary Image Index

  @Test("Invalid or empty data returns nil source", arguments: [Data(), Data("not-an-image".utf8)])
  func invalidDataReturnsNilSource(rawData: Data) {
    #expect(ImageIOPipeline.makeImageSource(from: rawData) == nil)
    #expect(ImageIOPipeline.downsample(data: rawData, maxPixelSize: 128) == nil)
  }

  @Test(
    "Primary image index resolves non-zero HEIF primary item for HEIC and plain HEIF",
    .enabled(if: Fixtures.encodes(.heic), "HEIC encoder cannot finalize a fixture on this host"),
    arguments: [false, true]
  )
  func primaryImageIndexResolvesMultiImageHEIF(plainHEIF: Bool) throws {
    let heic = try #require(Fixtures.heicWithSecondImagePrimary())
    let data = try #require(plainHEIF ? Fixtures.rebrandedAsPlainHEIF(heic) : heic)
    let source = try #require(ImageIOPipeline.makeImageSource(from: data))

    #expect(CGImageSourceGetCount(source) == 2)
    #expect(ImageIOPipeline.primaryImageIndex(in: source) == 1)
    #expect(ImageIOPipeline.orientedPixelSize(of: source) == CGSize(width: 64, height: 96))

    let downsampled = try #require(ImageIOPipeline.downsample(source, maxPixelSize: 96))
    #expect(downsampled.width == 64)
    #expect(downsampled.height == 96)

    let encoded = try #require(ImageIOPipeline.encodeJPEG(downsampled, quality: 0.9))
    let actual = Fixtures.storedQuadrantColours(of: encoded)
    let expected = Fixtures.expectedUprightColours(orientation: 6)
    #expect(
      Fixtures.coloursMatch(actual, expected),
      "plain HEIF \(plainHEIF): got \(String(describing: actual))"
    )
  }

  // MARK: - EXIF Orientation

  @Test(
    "Oriented pixel size swaps width and height for EXIF orientations 5 through 8",
    arguments: [1, 2, 3, 4, 5, 6, 7, 8]
  )
  func orientedPixelSizeRespectsEXIFOrientation(orientation: Int) throws {
    let jpeg = try #require(Fixtures.quadrantPhoto(.jpeg, orientation: orientation))
    let source = try #require(ImageIOPipeline.makeImageSource(from: jpeg))
    let size = try #require(ImageIOPipeline.orientedPixelSize(of: source))

    let expected = (5...8).contains(orientation) ? CGSize(width: 64, height: 96) : CGSize(width: 96, height: 64)
    #expect(size == expected)

    let upright = try #require(ImageIOPipeline.downsample(source, maxPixelSize: 96))
    #expect(CGSize(width: upright.width, height: upright.height) == expected)
  }

  // MARK: - Alpha Flattening & Opaque-HEIC Fast Path

  @Test(
    "Opaque HEIC hits the zero-copy fast path in opaqueImageForJPEG",
    .enabled(if: Fixtures.encodes(.heic), "HEIC encoder cannot finalize a fixture on this host")
  )
  func opaqueHEICHitsFastPath() throws {
    let heic = try #require(Fixtures.quadrantPhoto(.heic, orientation: 6, transparentTopLeft: false))
    let source = try #require(ImageIOPipeline.makeImageSource(from: heic))
    let decoded = try #require(ImageIOPipeline.downsample(source, maxPixelSize: 96))

    let prepared = try #require(ImageIOPipeline.opaqueImageForJPEG(decoded, source: source))
    #expect(prepared === decoded)
  }

  @Test(
    "Transparent HEIC composites onto opaque white in opaqueImageForJPEG",
    .enabled(if: Fixtures.encodes(.heic), "HEIC encoder cannot finalize a fixture on this host")
  )
  func transparentHEICFlattensOntoWhite() throws {
    let heic = try #require(
      Fixtures.quadrantPhoto(
        .heic,
        orientation: 6,
        transparentTopLeft: true,
        transparentTopLeftAlpha: 0
      )
    )
    let source = try #require(ImageIOPipeline.makeImageSource(from: heic))
    let decoded = try #require(ImageIOPipeline.downsample(source, maxPixelSize: 96))

    let prepared = try #require(ImageIOPipeline.opaqueImageForJPEG(decoded, source: source))
    let encoded = try #require(ImageIOPipeline.encodeJPEG(prepared, quality: 0.9))
    let actual = Fixtures.storedQuadrantColours(of: encoded)
    let expected = Fixtures.expectedUprightColours(orientation: 6, transparentTopLeftAs: Fixtures.white)
    #expect(
      Fixtures.coloursMatch(actual, expected),
      "Expected transparent quadrant flattened to white, got \(String(describing: actual))"
    )
  }

  // MARK: - Metadata Stripping

  @Test("Bare-CGImage JPEG and PNG encoding strip GPS, EXIF, and TIFF metadata")
  func bareEncodingStripsMetadata() throws {
    let cameraJPEG = try #require(Fixtures.quadrantPhoto(.jpeg, orientation: 6))
    let inputProps = Fixtures.properties(cameraJPEG)
    #expect(inputProps[kCGImagePropertyGPSDictionary as String] != nil)

    let source = try #require(ImageIOPipeline.makeImageSource(from: cameraJPEG))
    let decoded = try #require(ImageIOPipeline.downsample(source, maxPixelSize: 96))

    let cleanJPEG = try #require(ImageIOPipeline.encodeJPEG(decoded, quality: 0.85))
    let cleanPNG = try #require(ImageIOPipeline.encodePNG(decoded))

    for clean in [cleanJPEG, cleanPNG] {
      let props = Fixtures.properties(clean)
      #expect(props[kCGImagePropertyGPSDictionary as String] == nil)
      let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
      #expect(tiff?[kCGImagePropertyTIFFModel as String] == nil)
    }
  }

  // MARK: - Binary-Search & Discrete Quality Convergence

  @Test("Binary search converges to the highest quality within maxBytes")
  func binarySearchConvergesToHighestFittingQuality() {
    var evaluatedQualities: [CGFloat] = []
    let result = ImageIOPipeline.encodeWithinLimit(
      maxBytes: 600,
      strategy: .binarySearch(initial: 0.85, minimum: 0.3, steps: 4)
    ) { quality in
      evaluatedQualities.append(quality)
      let simulatedBytes = Int((quality * 1000).rounded())
      return Data(repeating: 0xAA, count: simulatedBytes)
    }

    let data = result.data
    #expect(data != nil)
    #expect((data?.count ?? 0) <= 600)
    #expect((data?.count ?? 0) >= 550)
    // Initial probe + 4 binary-search steps = 5 probes.
    #expect(evaluatedQualities.count == 5)
  }

  @Test("Discrete quality schedule stops at the first quality that fits")
  func discreteQualityScheduleStopsAtFirstFit() {
    var evaluatedQualities: [CGFloat] = []
    let result = ImageIOPipeline.encodeWithinLimit(
      maxBytes: 650,
      strategy: .discrete([0.88, 0.78, 0.62, 0.45])
    ) { quality in
      evaluatedQualities.append(quality)
      return Data(repeating: 0xBB, count: Int((quality * 1000).rounded()))
    }

    #expect(result.data?.count == 620)
    #expect(evaluatedQualities == [0.88, 0.78, 0.62])
  }

  @Test("Byte-bounded JPEG encoding downscales noisy images and fails when budget is unreachable")
  func encodeJPEGWithinLimitDownscalesNoisyImage() throws {
    let noisyData = try Self.makeNoisyPNG(width: 800, height: 800)
    let source = try #require(ImageIOPipeline.makeImageSource(from: noisyData))

    let config = ImageIOPipeline.ByteBoundedJPEGConfiguration(
      maxBytes: 25_000,
      qualityStrategy: .binarySearch(),
      minimumDownscaleSide: 64
    )
    let encoded = try ImageIOPipeline.encodeJPEGWithinLimit(
      from: source,
      maxPixelSize: 800,
      configuration: config
    )
    #expect(encoded.data.count <= 25_000)
    #expect(max(encoded.pixelSize.width, encoded.pixelSize.height) < 800)
    #expect(min(encoded.pixelSize.width, encoded.pixelSize.height) >= 64)

    let impossibleConfig = ImageIOPipeline.ByteBoundedJPEGConfiguration(
      maxBytes: 100,
      qualityStrategy: .binarySearch(),
      minimumDownscaleSide: 64
    )
    #expect(throws: ImageIOPipeline.EncodeError.encodingFailed) {
      _ = try ImageIOPipeline.encodeJPEGWithinLimit(
        from: source,
        maxPixelSize: 800,
        configuration: impossibleConfig
      )
    }
  }

  // MARK: - Helpers

  private static func makeNoisyPNG(width: Int, height: Int) throws -> Data {
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    var state: UInt64 = 0x5EED_CAFE_1234_5678
    for index in stride(from: 0, to: pixels.count, by: 4) {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      pixels[index] = UInt8(truncatingIfNeeded: state >> 56)
      pixels[index + 1] = UInt8(truncatingIfNeeded: state >> 48)
      pixels[index + 2] = UInt8(truncatingIfNeeded: state >> 40)
      pixels[index + 3] = 255
    }
    let image: CGImage? = pixels.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress,
          width: width,
          height: height,
          bitsPerComponent: 8,
          bytesPerRow: width * 4,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
      else {
        return nil
      }
      return context.makeImage()
    }
    let cgImage = try #require(image)
    return try #require(ImageIOPipeline.encodePNG(cgImage))
  }
}
