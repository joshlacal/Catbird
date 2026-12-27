import CoreGraphics
import Foundation
import ImageIO
import Petrel
import UniformTypeIdentifiers

@testable import Catbird

enum AtmochiTestFixtures {
  static let aliceDID = "did:plc:aliceatmochitest00000001"
  static let bobDID = "did:plc:bobatmochitest0000000002"
  static let imposterDID = "did:plc:imposteratmochitest00003"
  static let pdsHost = "pds.atmochi-fixture.example"
  static let cdnHost = "cdn.atmochi-fixture.example"
  static let pdsURL = URL(string: "https://\(pdsHost)")!

  struct RGBA: Equatable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let alpha: UInt8
  }

  /// Distinct marker colors placed at `(11, 22)` (feet row) for columns 0, 1, 2.
  static func columnFootColor(_ column: Int) -> RGBA {
    switch column {
    case 0: return RGBA(red: 238, green: 78, blue: 96, alpha: 255)
    case 1: return RGBA(red: 112, green: 85, blue: 191, alpha: 255)
    default: return RGBA(red: 2, green: 149, blue: 168, alpha: 255)
    }
  }

  static func makeValidSpriteSheetPNG(
    width: Int = 72,
    height: Int = 96,
    bodyTint: RGBA = RGBA(red: 198, green: 180, blue: 252, alpha: 255)
  ) throws -> (data: Data, cid: String) {
    var canvas = AtmochiPixelCanvas(width: width, height: height)
    if width == 72 && height == 96 {
      for row in 0..<4 {
        for col in 0..<3 {
          AtmochiPixelArtDrawer.drawPetFrame(into: &canvas, row: row, col: col, bodyTint: bodyTint)
        }
      }
    } else {
      fillSolid(&canvas.pixels, color: bodyTint)
    }
    let pngData = try encodeRGBA8PNG(pixels: canvas.pixels, width: width, height: height)
    return (pngData, CID.fromBlob(pngData).string)
  }

  private static func fillSolid(_ pixels: inout [UInt8], color: RGBA) {
    for idx in stride(from: 0, to: pixels.count, by: 4) {
      pixels[idx] = color.red
      pixels[idx + 1] = color.green
      pixels[idx + 2] = color.blue
      pixels[idx + 3] = color.alpha
    }
  }

  static func encodeRGBA8PNG(pixels: [UInt8], width: Int, height: Int) throws -> Data {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: Data(pixels) as CFData),
      let cgImage = CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
      )
    else {
      throw AtmochiValidationError.corruptPNGData
    }

    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output,
        UTType.png.identifier as CFString,
        1,
        nil
      )
    else {
      throw AtmochiValidationError.corruptPNGData
    }
    CGImageDestinationAddImage(destination, cgImage, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw AtmochiValidationError.corruptPNGData
    }
    return output as Data
  }

  static func samplePixel(in image: CGImage, posX: Int, posY: Int) -> RGBA? {
    guard posX >= 0, posX < image.width, posY >= 0, posY < image.height,
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
    else {
      return nil
    }
    var pixel = [UInt8](repeating: 0, count: 4)
    guard
      let context = CGContext(
        data: &pixel,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else {
      return nil
    }
    context.interpolationQuality = .none
    context.setShouldAntialias(false)
    context.translateBy(x: CGFloat(-posX), y: CGFloat(posY - image.height + 1))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return RGBA(red: pixel[0], green: pixel[1], blue: pixel[2], alpha: pixel[3])
  }

  static func makeProfile(
    did: String = aliceDID,
    handle: String = "alice.bsky.social",
    displayName: String = "Alice",
    description: String? = "Building cute things on ATProto.",
    viewer: AppBskyActorDefs.ViewerState? = nil,
    labels: [ComAtprotoLabelDefs.Label]? = nil
  ) throws -> AppBskyActorDefs.ProfileViewDetailed {
    try AppBskyActorDefs.ProfileViewDetailed(
      did: DID(didString: did),
      handle: Handle(handleString: handle),
      displayName: displayName,
      description: description,
      pronouns: "she/her",
      website: nil,
      avatar: nil,
      banner: nil,
      followersCount: 128,
      followsCount: 64,
      postsCount: 42,
      associated: nil,
      joinedViaStarterPack: nil,
      indexedAt: nil,
      createdAt: nil,
      viewer: viewer,
      labels: labels,
      pinnedPost: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
  }
}

// MARK: - Pixel Art Pet Frame Drawer & Record Builder

struct AtmochiPixelCanvas {
  var pixels: [UInt8]
  let width: Int
  let height: Int

  init(width: Int, height: Int) {
    self.width = width
    self.height = height
    self.pixels = [UInt8](repeating: 0, count: width * height * 4)
  }

  mutating func put(posX: Int, posY: Int, color: AtmochiTestFixtures.RGBA) {
    guard posX >= 0, posX < width, posY >= 0, posY < height else { return }
    let idx = (posY * width + posX) * 4
    pixels[idx] = color.red
    pixels[idx + 1] = color.green
    pixels[idx + 2] = color.blue
    pixels[idx + 3] = color.alpha
  }
}

enum AtmochiPixelArtDrawer {
  static func drawPetFrame(
    into canvas: inout AtmochiPixelCanvas,
    row: Int,
    col: Int,
    bodyTint: AtmochiTestFixtures.RGBA
  ) {
    let originX = col * 24
    let originY = row * 24
    let hopY = (col == 1) ? 0 : -1
    let outline = AtmochiTestFixtures.RGBA(red: 52, green: 40, blue: 92, alpha: 255)
    let highlight = AtmochiTestFixtures.RGBA(red: 238, green: 232, blue: 255, alpha: 255)
    let crown = AtmochiTestFixtures.RGBA(red: 248, green: 196, blue: 76, alpha: 255)

    for deltaX in [9, 11, 13] {
      canvas.put(posX: originX + deltaX, posY: originY + 5 + hopY, color: crown)
    }
    for deltaX in 8...14 {
      canvas.put(posX: originX + deltaX, posY: originY + 6 + hopY, color: crown)
    }
    drawBody(&canvas, originX: originX, originY: originY + hopY, outline: outline, fill: bodyTint)
    for pixelX in 8...13 {
      canvas.put(posX: originX + pixelX, posY: originY + 10 + hopY, color: highlight)
    }
    if row != 3 {
      drawFace(&canvas, originX: originX, originY: originY + hopY, row: row)
    }
    let foot = AtmochiTestFixtures.columnFootColor(col)
    for footX in [8 + col, 11, 12, 15 - col] {
      canvas.put(posX: originX + footX, posY: originY + 22, color: foot)
    }
  }

  private static func drawBody(
    _ canvas: inout AtmochiPixelCanvas,
    originX: Int,
    originY: Int,
    outline: AtmochiTestFixtures.RGBA,
    fill: AtmochiTestFixtures.RGBA
  ) {
    for pixelY in 8...21 {
      for pixelX in 5...18 where !isBodyCorner(pixelX: pixelX, pixelY: pixelY) {
        let border = isBodyBorder(pixelX: pixelX, pixelY: pixelY)
        canvas.put(posX: originX + pixelX, posY: originY + pixelY, color: border ? outline : fill)
      }
    }
  }

  private static func isBodyCorner(pixelX: Int, pixelY: Int) -> Bool {
    (pixelY == 8 && (pixelX <= 7 || pixelX >= 16))
      || (pixelY == 9 && (pixelX == 5 || pixelX == 18))
      || (pixelY == 21 && (pixelX <= 6 || pixelX >= 17))
  }

  private static func isBodyBorder(pixelX: Int, pixelY: Int) -> Bool {
    pixelY == 8 || pixelY == 21 || pixelX == 5 || pixelX == 18
      || (pixelY == 9 && (pixelX <= 7 || pixelX >= 16))
      || (pixelY == 20 && (pixelX == 6 || pixelX == 17))
  }

  private static func drawFace(
    _ canvas: inout AtmochiPixelCanvas,
    originX: Int,
    originY: Int,
    row: Int
  ) {
    let cheek = AtmochiTestFixtures.RGBA(red: 255, green: 148, blue: 182, alpha: 255)
    let eye = AtmochiTestFixtures.RGBA(red: 32, green: 24, blue: 56, alpha: 255)
    let shift = (row == 1) ? -1 : ((row == 2) ? 1 : 0)
    for eyeX in [9, 14] {
      canvas.put(posX: originX + eyeX + shift, posY: originY + 14, color: eye)
      canvas.put(posX: originX + eyeX + shift, posY: originY + 15, color: eye)
    }
    canvas.put(posX: originX + 7 + shift, posY: originY + 16, color: cheek)
    canvas.put(posX: originX + 16 + shift, posY: originY + 16, color: cheek)
    canvas.put(posX: originX + 11 + shift, posY: originY + 16, color: eye)
    canvas.put(posX: originX + 12 + shift, posY: originY + 16, color: eye)
  }
}

struct AtmochiRecordFixtureSpec {
  var ownerDID: String = AtmochiTestFixtures.aliceDID
  var uriOverride: String?
  var recordCID: String?
  var recordType: String? = AtmochiConstants.collectionNSID
  var name: String = "Mochi"
  var form: String = "partypuff"
  var color: String? = "lavender"
  var spriteBlobCID: String?
  var spriteBlobSize: Int?
  var spriteMIMEType: String = "image/png"
  var width: Int = 72
  var height: Int = 96
  var columns: Int = 3
  var rows: Int = 4
  var frames: Int = 12
  var frameWidth: Int = 24
  var frameHeight: Int = 24
  var animationSpeed: Int? = 200
  var updatedAt: String? = "2026-12-26T14:00:00.000Z"
  var extraFields: [String: Any] = [:]

  func encode() throws -> (data: Data, cid: String) {
    var value: [String: Any] = [
      "name": name,
      "form": form,
      "diet": ["hunger": 500, "curiosity": 800],
      "dietAt": "2026-12-26T14:00:00.000Z",
      "happiness": 9200,
      "happinessAt": "2026-12-26T14:00:00.000Z",
      "fedThrough": "2026-12-26T14:00:00.000Z",
      "hatchedAt": "2026-12-01T10:00:00.000Z"
    ]
    if let recordType { value["$type"] = recordType }
    if let color { value["color"] = color }
    for (fieldKey, fieldVal) in extraFields { value[fieldKey] = fieldVal }
    if let spriteBlobCID, let spriteBlobSize {
      var sheet: [String: Any] = [
        "spriteSheet": [
          "$type": "blob", "ref": ["$link": spriteBlobCID],
          "mimeType": spriteMIMEType, "size": spriteBlobSize
        ],
        "width": width, "height": height, "columns": columns, "rows": rows,
        "frames": frames, "frameWidth": frameWidth, "frameHeight": frameHeight,
        "look": "\(form)|\(color ?? "none")|crown"
      ]
      if let updatedAt { sheet["updatedAt"] = updatedAt }
      if let animationSpeed { sheet["animationSpeed"] = animationSpeed }
      value["spriteSheet"] = sheet
    }
    let rawValueData = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    let computedCID = recordCID ?? CID.fromBlob(rawValueData).string
    let defaultURI = "at://\(ownerDID)/\(AtmochiConstants.collectionNSID)/\(AtmochiConstants.recordKey)"
    let envelope: [String: Any] = ["uri": uriOverride ?? defaultURI, "cid": computedCID, "value": value]
    return (try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]), computedCID)
  }
}
