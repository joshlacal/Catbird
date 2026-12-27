import CoreGraphics
import Foundation
import ImageIO
import Petrel
import UniformTypeIdentifiers

// MARK: - Sprite Sheet Facing Rows

enum AtmochiFacingRow: Int, CaseIterable, Sendable {
  case facingDown = 0
  case facingLeft = 1
  case facingRight = 2
  case facingUp = 3
}

// MARK: - Decoded 3×4 24px Sprite Sheet

struct AtmochiDecodedSprite: Sendable, Equatable {
  let cid: String
  let pngData: Data
  let sheetImage: CGImage
  /// Indexed as `[row][column]` (`4` rows × `3` columns, each `24×24` px).
  let frames: [[CGImage]]

  static func == (lhs: AtmochiDecodedSprite, rhs: AtmochiDecodedSprite) -> Bool {
    lhs.cid == rhs.cid && lhs.pngData == rhs.pngData
  }

  func frame(
    row: AtmochiFacingRow = .facingDown,
    column: Int = AtmochiConstants.idleColumn
  ) -> CGImage {
    let safeRow = min(max(row.rawValue, 0), frames.count - 1)
    let rowFrames = frames[safeRow]
    let safeCol = min(max(column, 0), rowFrames.count - 1)
    return rowFrames[safeCol]
  }
}

// MARK: - Strict PNG & Frame Geometry Validator

enum AtmochiSpriteValidator {
  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  private static let ihdrChunkType: [UInt8] = [0x49, 0x48, 0x44, 0x52]
  private static let iendChunkBytes: [UInt8] = [
    0x00, 0x00, 0x00, 0x00,
    0x49, 0x45, 0x4E, 0x44,
    0xAE, 0x42, 0x60, 0x82
  ]

  static func validateAndDecode(
    pngData: Data,
    descriptor: AtmochiSpriteSheetDescriptor,
    limits: AtmochiValidationLimits = .init()
  ) throws -> AtmochiDecodedSprite {
    try verifyByteBoundsAndGeometry(pngData: pngData, descriptor: descriptor, limits: limits)
    try verifyCIDIntegrity(pngData: pngData, expectedCID: descriptor.blobCID)

    let (ihdrWidth, ihdrHeight) = try inspectPNGHeaderAndTrailer(pngData)
    guard ihdrWidth == AtmochiConstants.expectedSheetWidth,
      ihdrHeight == AtmochiConstants.expectedSheetHeight
    else {
      throw AtmochiValidationError.pngDimensionsMismatch(width: ihdrWidth, height: ihdrHeight)
    }

    let decoded = try decodeCompletePNGImage(pngData)
    let normalizedSheet = try rasterizeNormalizedSheet(decoded)
    let slicedFrames = try sliceFrames(from: normalizedSheet)

    return AtmochiDecodedSprite(
      cid: descriptor.blobCID,
      pngData: pngData,
      sheetImage: normalizedSheet,
      frames: slicedFrames
    )
  }

  private static func verifyByteBoundsAndGeometry(
    pngData: Data,
    descriptor: AtmochiSpriteSheetDescriptor,
    limits: AtmochiValidationLimits
  ) throws {
    let maxBytes = min(limits.maxSpritePNGBytes, AtmochiConstants.lexiconMaxBlobBytes)
    guard !pngData.isEmpty else {
      throw AtmochiValidationError.corruptPNGData
    }
    guard pngData.count <= maxBytes else {
      throw AtmochiValidationError.oversizedSpriteBlob(size: pngData.count, limit: maxBytes)
    }
    let validGrid =
      descriptor.width == AtmochiConstants.expectedSheetWidth
      && descriptor.height == AtmochiConstants.expectedSheetHeight
      && descriptor.columns == AtmochiConstants.expectedColumns
      && descriptor.rows == AtmochiConstants.expectedRows
      && descriptor.frames == AtmochiConstants.expectedFrames
      && descriptor.frameWidth == AtmochiConstants.expectedFrameWidth
      && descriptor.frameHeight == AtmochiConstants.expectedFrameHeight
    guard validGrid else {
      throw AtmochiValidationError.invalidSpriteGeometry
    }
    guard pngData.count == descriptor.declaredSize else {
      throw AtmochiValidationError.spriteCIDMismatch
    }
  }

  private static func decodeCompletePNGImage(_ pngData: Data) throws -> CGImage {
    let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let source = CGImageSourceCreateWithData(pngData as CFData, sourceOptions as CFDictionary),
      CGImageSourceGetType(source) as String? == UTType.png.identifier,
      CGImageSourceGetCount(source) == 1,
      CGImageSourceGetStatus(source) == .statusComplete
    else {
      throw AtmochiValidationError.corruptPNGData
    }

    let decodeOptions: [CFString: Any] = [
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceShouldAllowFloat: false
    ]
    guard let decoded = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else {
      throw AtmochiValidationError.corruptPNGData
    }
    guard decoded.width == AtmochiConstants.expectedSheetWidth,
      decoded.height == AtmochiConstants.expectedSheetHeight
    else {
      throw AtmochiValidationError.pngDimensionsMismatch(width: decoded.width, height: decoded.height)
    }
    return decoded
  }

  private static func verifyCIDIntegrity(pngData: Data, expectedCID: String) throws {
    guard let parsed = try? CID.parse(expectedCID),
      parsed.multihash.algorithm == Multihash.sha256Code,
      parsed.multihash.length == Multihash.sha256Length,
      parsed.multihash.digest.count == Int(Multihash.sha256Length)
    else {
      throw AtmochiValidationError.invalidSpriteCID
    }

    let actual = CID.fromBlob(pngData)
    switch parsed.codec {
    case .raw:
      guard actual == parsed else { throw AtmochiValidationError.spriteCIDMismatch }
    case .dagCBOR, .dagPB:
      guard actual.multihash.digest == parsed.multihash.digest else {
        throw AtmochiValidationError.spriteCIDMismatch
      }
    default:
      throw AtmochiValidationError.invalidSpriteCID
    }
  }

  /// Inspects PNG signature, IHDR dimensions BEFORE allocating any ImageIO decode buffer,
  /// and confirms the stream ends with a valid IEND trailer.
  private static func inspectPNGHeaderAndTrailer(_ data: Data) throws -> (width: Int, height: Int) {
    guard data.count >= 45 else {
      if data.count >= 8 && !data.prefix(8).elementsEqual(pngSignature) {
        throw AtmochiValidationError.invalidPNGSignature
      }
      throw AtmochiValidationError.corruptPNGData
    }

    let headerBytes = [UInt8](data.prefix(24))
    guard Array(headerBytes[0..<8]) == pngSignature else {
      throw AtmochiValidationError.invalidPNGSignature
    }
    let ihdrLength = readBigEndianUInt32(headerBytes, offset: 8)
    guard ihdrLength == 13, Array(headerBytes[12..<16]) == ihdrChunkType else {
      throw AtmochiValidationError.corruptPNGData
    }

    let width = readBigEndianUInt32(headerBytes, offset: 16)
    let height = readBigEndianUInt32(headerBytes, offset: 20)
    guard width > 0, height > 0, width <= 65_536, height <= 65_536 else {
      throw AtmochiValidationError.corruptPNGData
    }

    let trailer = [UInt8](data.suffix(iendChunkBytes.count))
    guard trailer == iendChunkBytes else {
      throw AtmochiValidationError.corruptPNGData
    }

    return (Int(width), Int(height))
  }

  private static func readBigEndianUInt32(_ bytes: [UInt8], offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
  }

  private static func rasterizeNormalizedSheet(_ source: CGImage) throws -> CGImage {
    let width = AtmochiConstants.expectedSheetWidth
    let height = AtmochiConstants.expectedSheetHeight
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else {
      throw AtmochiValidationError.corruptPNGData
    }
    context.interpolationQuality = .none
    context.setShouldAntialias(false)
    context.clear(CGRect(x: 0, y: 0, width: width, height: height))
    context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage(),
      image.width == width,
      image.height == height
    else {
      throw AtmochiValidationError.corruptPNGData
    }
    return image
  }

  private static func sliceFrames(from sheet: CGImage) throws -> [[CGImage]] {
    let frameWidth = AtmochiConstants.expectedFrameWidth
    let frameHeight = AtmochiConstants.expectedFrameHeight
    var rowsResult: [[CGImage]] = []
    rowsResult.reserveCapacity(AtmochiConstants.expectedRows)

    for row in 0..<AtmochiConstants.expectedRows {
      var colResult: [CGImage] = []
      colResult.reserveCapacity(AtmochiConstants.expectedColumns)
      for col in 0..<AtmochiConstants.expectedColumns {
        let cropRect = CGRect(
          x: col * frameWidth,
          y: row * frameHeight,
          width: frameWidth,
          height: frameHeight
        )
        guard let cropped = sheet.cropping(to: cropRect),
          cropped.width == frameWidth,
          cropped.height == frameHeight
        else {
          throw AtmochiValidationError.corruptPNGData
        }
        colResult.append(cropped)
      }
      rowsResult.append(colResult)
    }
    return rowsResult
  }
}
