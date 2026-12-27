import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Catbird

@Suite("Onboarding avatar JPEG preparation")
struct OnboardingAvatarPreparationTests {
  private typealias Fixtures = ComposerHEIFFixtures

  @Test(
    "HEIC photo converts to upright opaque JPEG under the avatar byte limit",
    .enabled(if: Fixtures.encodes(.heic), "HEIC encoder cannot finalize a fixture on this host")
  )
  func heicConvertsToUprightOpaqueJPEG() async throws {
    let heic = try #require(
      Fixtures.quadrantPhoto(
        .heic,
        orientation: 6,
        transparentTopLeft: true,
        transparentTopLeftAlpha: 0
      )
    )

    let prepared = try await ProfileImagePreparation.prepareAvatarData(from: heic)
    let source = try #require(CGImageSourceCreateWithData(prepared as CFData, nil))
    let typeIdentifier = try #require(CGImageSourceGetType(source) as String?)
    #expect(typeIdentifier == UTType.jpeg.identifier)
    #expect(prepared.count <= ProfileImagePreparation.maxImageBytes)

    let properties = Fixtures.properties(prepared)
    #expect(properties[kCGImagePropertyPixelWidth as String] as? Int == 64)
    #expect(properties[kCGImagePropertyPixelHeight as String] as? Int == 64)
    #expect(properties[kCGImagePropertyGPSDictionary as String] == nil)

    let actualColours = Fixtures.storedQuadrantColours(of: prepared)
    let expectedColours = Fixtures.expectedUprightColours(
      orientation: 6,
      transparentTopLeftAs: Fixtures.white
    )
    #expect(
      Fixtures.coloursMatch(actualColours, expectedColours),
      "Expected upright white-flattened quadrants, got \(String(describing: actualColours))"
    )
  }

  @Test(
    "Oversized rectangular photos center-crop to 1000x1000 JPEG",
    arguments: [(2400, 1600), (1600, 2400)]
  )
  func rectangularPhotoCenterCropsTo1000Square(width: Int, height: Int) async throws {
    let pngData = try Self.makeBorderedPNG(width: width, height: height)
    let prepared = try await ProfileImagePreparation.prepareAvatarData(from: pngData)

    let source = try #require(CGImageSourceCreateWithData(prepared as CFData, nil))
    #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    #expect(prepared.count <= ProfileImagePreparation.maxImageBytes)

    let properties = Fixtures.properties(prepared)
    #expect(properties[kCGImagePropertyPixelWidth as String] as? Int == 1000)
    #expect(properties[kCGImagePropertyPixelHeight as String] as? Int == 1000)

    let centerPixel = try Self.samplePixel(in: prepared, column: 500, row: 500)
    let expectedCenter = Fixtures.Colour(red: 0, green: 180, blue: 80)
    #expect(centerPixel.isClose(to: expectedCenter, tolerance: 24), "Center pixel was \(centerPixel)")
  }

  @Test("Noisy images compress under the byte limit and downscale when quality 0.3 is still too large")
  func noisyImageCompressesAndDownscalesWithinLimit() async throws {
    let noisyPNG = try Self.makeNoisyPNG(width: 1200, height: 1200)

    let standardPrepared = try await ProfileImagePreparation.prepareAvatarData(from: noisyPNG)
    #expect(standardPrepared.count <= ProfileImagePreparation.maxImageBytes)
    let standardSource = try #require(CGImageSourceCreateWithData(standardPrepared as CFData, nil))
    #expect(CGImageSourceGetType(standardSource) as String? == UTType.jpeg.identifier)

    let tightLimit = 25_000
    let tightPrepared = try await ProfileImagePreparation.prepareAvatarData(
      from: noisyPNG,
      maxBytes: tightLimit
    )
    #expect(tightPrepared.count <= tightLimit)
    let tightProperties = Fixtures.properties(tightPrepared)
    let tightWidth = try #require(tightProperties[kCGImagePropertyPixelWidth as String] as? Int)
    let tightHeight = try #require(tightProperties[kCGImagePropertyPixelHeight as String] as? Int)
    #expect(tightWidth == tightHeight)
    #expect(tightWidth < 1000)

    await #expect(throws: ProfileImagePreparation.PreparationError.encodingFailed) {
      _ = try await ProfileImagePreparation.prepareAvatarData(from: noisyPNG, maxBytes: 100)
    }
  }

  @Test("Small transparent PNG stays at its native size and flattens transparency onto white")
  func smallTransparentPNGFlattensOntoWhite() async throws {
    let smallPNG = try Self.makeTransparentCornerPNG(size: 200)
    let prepared = try await ProfileImagePreparation.prepareAvatarData(from: smallPNG)

    let source = try #require(CGImageSourceCreateWithData(prepared as CFData, nil))
    #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    #expect(prepared.count <= ProfileImagePreparation.maxImageBytes)

    let properties = Fixtures.properties(prepared)
    #expect(properties[kCGImagePropertyPixelWidth as String] as? Int == 200)
    #expect(properties[kCGImagePropertyPixelHeight as String] as? Int == 200)

    let cornerPixel = try Self.samplePixel(in: prepared, column: 10, row: 10)
    #expect(cornerPixel.isClose(to: Fixtures.white, tolerance: 16), "Corner pixel was \(cornerPixel)")
  }

  @Test("Invalid image data fails with unreadableImage", arguments: [Data(), Data("not-an-image".utf8)])
  func invalidDataThrowsUnreadableImage(rawData: Data) async {
    await #expect(throws: ProfileImagePreparation.PreparationError.unreadableImage) {
      _ = try await ProfileImagePreparation.prepareAvatarData(from: rawData)
    }
  }

  @Test("Local preparation errors hide Retry while network errors keep Retry")
  func onboardingErrorMappingDistinguishesRetryability() {
    let unreadableFailure = OnboardingAvatarUploadFailure(
      error: ProfileImagePreparation.PreparationError.unreadableImage
    )
    let encodingFailure = OnboardingAvatarUploadFailure(
      error: ProfileImagePreparation.PreparationError.encodingFailed
    )
    let networkFailure = OnboardingAvatarUploadFailure(
      error: URLError(.notConnectedToInternet)
    )

    #expect(!unreadableFailure.canRetry)
    #expect(!unreadableFailure.message.isEmpty)
    #expect(!encodingFailure.canRetry)
    #expect(!encodingFailure.message.isEmpty)

    #expect(networkFailure.canRetry)
    #expect(!networkFailure.message.isEmpty)
    #expect(unreadableFailure.message != networkFailure.message)
    #expect(encodingFailure.message != networkFailure.message)
  }

  // MARK: - Test Fixtures

  private static func encodePNG(_ image: CGImage) throws -> Data {
    let output = try #require(Fixtures.destination(.png))
    CGImageDestinationAddImage(output.destination, image, nil)
    try #require(CGImageDestinationFinalize(output.destination))
    return output.data as Data
  }

  private static func makeBorderedPNG(width: Int, height: Int) throws -> Data {
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
    )
    context.setFillColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let centerSide = min(width, height) / 2
    let centerOriginX = (width - centerSide) / 2
    let centerOriginY = (height - centerSide) / 2
    context.setFillColor(red: 0, green: 180.0 / 255.0, blue: 80.0 / 255.0, alpha: 1)
    context.fill(CGRect(x: centerOriginX, y: centerOriginY, width: centerSide, height: centerSide))

    let image = try #require(context.makeImage())
    return try encodePNG(image)
  }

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
    return try encodePNG(try #require(image))
  }

  private static func makeTransparentCornerPNG(size: Int) throws -> Data {
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    context.clear(CGRect(x: 0, y: 0, width: size, height: size))
    context.setFillColor(red: 0.1, green: 0.3, blue: 0.8, alpha: 1)
    let inset = size / 4
    context.fill(CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2))

    let image = try #require(context.makeImage())
    return try encodePNG(image)
  }

  private static func samplePixel(in data: Data, column: Int, row: Int) throws -> Fixtures.Colour {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress,
          width: width,
          height: height,
          bitsPerComponent: 8,
          bytesPerRow: width * 4,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else {
        return false
      }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    try #require(drawn)
    let offset = (row * width + column) * 4
    return Fixtures.Colour(
      red: pixels[offset],
      green: pixels[offset + 1],
      blue: pixels[offset + 2],
      alpha: pixels[offset + 3]
    )
  }
}
