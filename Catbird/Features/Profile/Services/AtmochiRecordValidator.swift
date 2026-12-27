import Foundation
import Petrel

// MARK: - Strict Pet Record Validator

enum AtmochiRecordValidator {
  private struct EnvelopeHeader {
    let rawURI: String
    let recordCID: String?
    let value: [String: Any]
  }

  static func validate(
    data: Data,
    expectedOwnerDID: String,
    limits: AtmochiValidationLimits = .init()
  ) throws -> VerifiedAtmochiRecord {
    guard (try? DID(didString: expectedOwnerDID)) != nil else {
      throw AtmochiValidationError.invalidOwnerDID
    }
    guard data.count <= limits.maxRecordBytes else {
      throw AtmochiValidationError.oversizedRecord(limit: limits.maxRecordBytes)
    }

    let header = try parseEnvelopeHeader(data: data, expectedOwnerDID: expectedOwnerDID)
    try validateRecordType(in: header.value)

    let cleanName = try parsePetName(in: header.value, limits: limits)
    let form = try parsePetForm(in: header.value, limits: limits)
    let parsedColor = try parseOptionalColor(in: header.value, limits: limits)
    let spriteDescriptor = try AtmochiSpriteDescriptorParser.parseOptionalSprite(
      in: header.value,
      limits: limits
    )

    return VerifiedAtmochiRecord(
      ownerDID: expectedOwnerDID,
      uri: header.rawURI,
      recordCID: header.recordCID,
      name: cleanName,
      form: form,
      color: parsedColor,
      spriteDescriptor: spriteDescriptor
    )
  }

  private static func parseEnvelopeHeader(
    data: Data,
    expectedOwnerDID: String
  ) throws -> EnvelopeHeader {
    guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let rawURI = envelope["uri"] as? String,
      let value = envelope["value"] as? [String: Any]
    else {
      throw AtmochiValidationError.malformedRecordJSON
    }

    guard let parsedURI = try? ATProtocolURI(uriString: rawURI, grammar: .restricted),
      !parsedURI.isSpace,
      parsedURI.authority == expectedOwnerDID
    else {
      throw AtmochiValidationError.mismatchedRecordURI
    }
    guard parsedURI.collection == AtmochiConstants.collectionNSID else {
      throw AtmochiValidationError.mismatchedCollection
    }
    guard parsedURI.recordKey == AtmochiConstants.recordKey else {
      throw AtmochiValidationError.mismatchedRecordKey
    }

    let recordCID = try parseOptionalRecordCID(envelope["cid"])
    return EnvelopeHeader(rawURI: rawURI, recordCID: recordCID, value: value)
  }

  private static func parseOptionalRecordCID(_ rawCID: Any?) throws -> String? {
    guard let rawCID, !(rawCID is NSNull) else { return nil }
    guard let cidString = rawCID as? String,
      !cidString.isEmpty,
      (try? CID.parse(cidString)) != nil
    else {
      throw AtmochiValidationError.invalidRecordCID
    }
    return cidString
  }

  private static func validateRecordType(in value: [String: Any]) throws {
    guard let rawType = value["$type"], !(rawType is NSNull) else { return }
    guard let recordType = rawType as? String,
      recordType == AtmochiConstants.collectionNSID
    else {
      throw AtmochiValidationError.mismatchedCollection
    }
  }

  private static func parsePetName(
    in value: [String: Any],
    limits: AtmochiValidationLimits
  ) throws -> String {
    guard let rawName = value["name"] as? String,
      let cleanName = AtmochiTextSanitizer.cleanDisplayName(
        rawName,
        maxUTF8Bytes: limits.maxNameUTF8Bytes,
        maxGraphemes: limits.maxNameGraphemes
      )
    else {
      throw AtmochiValidationError.invalidPetName
    }
    return cleanName
  }

  private static func parsePetForm(
    in value: [String: Any],
    limits: AtmochiValidationLimits
  ) throws -> AtmochiForm {
    guard let rawForm = value["form"] as? String,
      let form = AtmochiForm(rawForm: rawForm, maxUTF8Bytes: limits.maxFormUTF8Bytes)
    else {
      throw AtmochiValidationError.invalidPetForm
    }
    return form
  }

  private static func parseOptionalColor(
    in value: [String: Any],
    limits: AtmochiValidationLimits
  ) throws -> AtmochiColor? {
    guard let rawColorValue = value["color"], !(rawColorValue is NSNull) else { return nil }
    guard let rawColor = rawColorValue as? String,
      let color = AtmochiColor(rawColor: rawColor, maxUTF8Bytes: limits.maxColorUTF8Bytes)
    else {
      throw AtmochiValidationError.invalidPetColor
    }
    return color
  }
}

// MARK: - Sprite Sheet Descriptor Parser

private enum AtmochiSpriteDescriptorParser {
  private struct BlobReference {
    let cid: String
    let mimeType: String
    let size: Int
  }

  private struct ExactGeometry {
    let width: Int
    let height: Int
    let columns: Int
    let rows: Int
    let frames: Int
    let frameWidth: Int
    let frameHeight: Int
  }

  static func parseOptionalSprite(
    in value: [String: Any],
    limits: AtmochiValidationLimits
  ) throws -> AtmochiSpriteSheetDescriptor? {
    guard let rawSprite = value["spriteSheet"], !(rawSprite is NSNull) else { return nil }
    guard let spriteObject = rawSprite as? [String: Any] else {
      throw AtmochiValidationError.malformedRecordJSON
    }
    return try parseSpriteSheet(spriteObject, limits: limits)
  }

  private static func parseSpriteSheet(
    _ object: [String: Any],
    limits: AtmochiValidationLimits
  ) throws -> AtmochiSpriteSheetDescriptor {
    let blob = try parseBlobReference(object["spriteSheet"], limits: limits)
    let geometry = try parseExactGridGeometry(object)
    let animationSpeedMs = try parseAnimationSpeed(object["animationSpeed"])
    let updatedAt = try parseOptionalUpdatedAt(object["updatedAt"])

    return AtmochiSpriteSheetDescriptor(
      blobCID: blob.cid,
      mimeType: blob.mimeType,
      declaredSize: blob.size,
      width: geometry.width,
      height: geometry.height,
      columns: geometry.columns,
      rows: geometry.rows,
      frames: geometry.frames,
      frameWidth: geometry.frameWidth,
      frameHeight: geometry.frameHeight,
      animationSpeedMs: animationSpeedMs,
      updatedAt: updatedAt
    )
  }

  private static func parseOptionalUpdatedAt(_ rawUpdatedAt: Any?) throws -> String? {
    guard let rawUpdatedAt, !(rawUpdatedAt is NSNull) else { return nil }
    guard let updatedAt = rawUpdatedAt as? String else {
      throw AtmochiValidationError.malformedRecordJSON
    }
    let trimmed = updatedAt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 128 else {
      throw AtmochiValidationError.malformedRecordJSON
    }
    return trimmed
  }

  private static func parseBlobReference(
    _ rawBlob: Any?,
    limits: AtmochiValidationLimits
  ) throws -> BlobReference {
    guard let blobObject = rawBlob as? [String: Any] else {
      throw AtmochiValidationError.malformedRecordJSON
    }
    if let rawBlobType = blobObject["$type"], !(rawBlobType is NSNull) {
      guard let blobType = rawBlobType as? String, blobType == "blob" else {
        throw AtmochiValidationError.malformedRecordJSON
      }
    }
    guard let rawMIME = blobObject["mimeType"] as? String else {
      throw AtmochiValidationError.malformedRecordJSON
    }
    let normalizedMIME = rawMIME.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard normalizedMIME == "image/png" else {
      throw AtmochiValidationError.unsupportedSpriteMIMEType(rawMIME)
    }

    let blobCID = try extractValidatedSHA256CID(from: blobObject)
    guard let declaredSize = integerValue(blobObject["size"]), declaredSize > 0 else {
      throw AtmochiValidationError.malformedRecordJSON
    }
    let maxBytes = min(limits.maxSpritePNGBytes, AtmochiConstants.lexiconMaxBlobBytes)
    guard declaredSize <= maxBytes else {
      throw AtmochiValidationError.oversizedSpriteBlob(size: declaredSize, limit: maxBytes)
    }
    return BlobReference(cid: blobCID, mimeType: normalizedMIME, size: declaredSize)
  }

  private static func extractValidatedSHA256CID(from blobObject: [String: Any]) throws -> String {
    let cidLink: String?
    if let refObject = blobObject["ref"] as? [String: Any],
      let link = refObject["$link"] as? String
    {
      cidLink = link
    } else {
      cidLink = blobObject["cid"] as? String
    }

    guard let blobCID = cidLink,
      let parsedCID = try? CID.parse(blobCID),
      parsedCID.multihash.algorithm == Multihash.sha256Code,
      parsedCID.multihash.length == Multihash.sha256Length,
      parsedCID.multihash.digest.count == Int(Multihash.sha256Length)
    else {
      throw AtmochiValidationError.invalidSpriteCID
    }
    return blobCID
  }

  private static func parseExactGridGeometry(_ object: [String: Any]) throws -> ExactGeometry {
    guard let width = integerValue(object["width"]),
      let height = integerValue(object["height"]),
      let columns = integerValue(object["columns"]),
      let rows = integerValue(object["rows"]),
      let frames = integerValue(object["frames"]),
      let frameWidth = integerValue(object["frameWidth"]),
      let frameHeight = integerValue(object["frameHeight"])
    else {
      throw AtmochiValidationError.malformedRecordJSON
    }

    let matchesExpected =
      width == AtmochiConstants.expectedSheetWidth
      && height == AtmochiConstants.expectedSheetHeight
      && columns == AtmochiConstants.expectedColumns
      && rows == AtmochiConstants.expectedRows
      && frames == AtmochiConstants.expectedFrames
      && frameWidth == AtmochiConstants.expectedFrameWidth
      && frameHeight == AtmochiConstants.expectedFrameHeight
    guard matchesExpected else {
      throw AtmochiValidationError.invalidSpriteGeometry
    }
    return ExactGeometry(
      width: width,
      height: height,
      columns: columns,
      rows: rows,
      frames: frames,
      frameWidth: frameWidth,
      frameHeight: frameHeight
    )
  }

  private static func parseAnimationSpeed(_ rawSpeed: Any?) throws -> Int {
    guard let rawSpeed, !(rawSpeed is NSNull) else {
      return AtmochiConstants.defaultAnimationSpeedMs
    }
    guard let parsedSpeed = integerValue(rawSpeed) else {
      throw AtmochiValidationError.malformedRecordJSON
    }
    guard AtmochiConstants.animationSpeedRangeMs.contains(parsedSpeed) else {
      throw AtmochiValidationError.invalidAnimationSpeed(parsedSpeed)
    }
    return parsedSpeed
  }

  private static func integerValue(_ raw: Any?) -> Int? {
    if let intValue = raw as? Int {
      return intValue
    }
    guard let number = raw as? NSNumber else { return nil }
    let objCType = String(cString: number.objCType)
    guard objCType != "c", objCType != "B" else { return nil }
    let doubleVal = number.doubleValue
    guard doubleVal.isFinite, doubleVal.rounded(.towardZero) == doubleVal,
      doubleVal >= Double(Int.min), doubleVal <= Double(Int.max)
    else {
      return nil
    }
    return number.intValue
  }
}

// MARK: - Text Sanitization

enum AtmochiTextSanitizer {
  private static let bidiOverrides: Set<Unicode.Scalar> = [
    "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
    "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}"
  ]

  static func cleanDisplayName(_ raw: String, maxUTF8Bytes: Int, maxGraphemes: Int) -> String? {
    guard raw.utf8.count <= maxUTF8Bytes, raw.count <= maxGraphemes else {
      return nil
    }
    var scalars = String.UnicodeScalarView()
    for scalar in raw.unicodeScalars {
      if bidiOverrides.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
        if scalar == " " { scalars.append(scalar) }
        continue
      }
      scalars.append(scalar)
    }
    let trimmed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= maxUTF8Bytes, trimmed.count <= maxGraphemes else {
      return nil
    }
    return trimmed
  }

  static func cleanToken(_ raw: String, maxUTF8Bytes: Int) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= maxUTF8Bytes else {
      return nil
    }
    for scalar in trimmed.unicodeScalars {
      if CharacterSet.controlCharacters.contains(scalar) || bidiOverrides.contains(scalar) {
        return nil
      }
    }
    return trimmed
  }
}
