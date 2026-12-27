import Foundation
import Petrel

// MARK: - Official Atmochi Constants

enum AtmochiConstants {
  static let collectionNSID = "dev.arigonzalez.atmochi.pet"
  static let recordKey = "self"
  static let attributionDomain = "atmochi.pet"

  static let expectedColumns = 3
  static let expectedRows = 4
  static let expectedFrames = 12
  static let expectedFrameWidth = 24
  static let expectedFrameHeight = 24
  static let expectedSheetWidth = 72
  static let expectedSheetHeight = 96

  /// Column 1 is the standing-still frame per official `atmochi.md`.
  static let idleColumn = 1
  /// Walk cycle columns per official `atmochi.md`.
  static let walkCycleColumns = [0, 1, 2, 1]

  static let defaultAnimationSpeedMs = 200
  static let animationSpeedRangeMs = 50...2000
  static let lexiconMaxBlobBytes = 1_000_000

  /// Builds the official room URL `https://atmochi.pet/@{handle}` (falling back to owner DID if handle is invalid).
  static func roomURL(handle: String, ownerDID: String) -> URL? {
    let trimmedHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
    let targetActor: String
    if !trimmedHandle.isEmpty,
      trimmedHandle.lowercased() != Handle.invalid.lowercased(),
      (try? Handle(handleString: trimmedHandle)) != nil
    {
      targetActor = trimmedHandle.lowercased()
    } else if (try? DID(didString: ownerDID)) != nil {
      targetActor = ownerDID
    } else {
      return nil
    }

    var components = URLComponents()
    components.scheme = "https"
    components.host = attributionDomain
    components.path = "/@\(targetActor)"
    guard let url = components.url,
      url.scheme?.lowercased() == "https",
      url.host?.lowercased() == attributionDomain,
      url.user == nil,
      url.password == nil
    else {
      return nil
    }
    return url
  }
}

// MARK: - Open Lexicon Values (`form` & `color`)

enum AtmochiForm: Equatable, Hashable, Sendable {
  case blob
  case trillo
  case bytebot
  case partypuff
  case inkling
  case prism
  case doodle
  case joypip
  case unknown(String)

  init?(rawForm: String, maxUTF8Bytes: Int = 64) {
    guard let cleaned = AtmochiTextSanitizer.cleanToken(rawForm, maxUTF8Bytes: maxUTF8Bytes) else {
      return nil
    }
    switch cleaned.lowercased() {
    case "blob": self = .blob
    case "trillo": self = .trillo
    case "bytebot": self = .bytebot
    case "partypuff": self = .partypuff
    case "inkling": self = .inkling
    case "prism": self = .prism
    case "doodle": self = .doodle
    case "joypip": self = .joypip
    default: self = .unknown(cleaned)
    }
  }

  var rawValue: String {
    switch self {
    case .blob: return "blob"
    case .trillo: return "trillo"
    case .bytebot: return "bytebot"
    case .partypuff: return "partypuff"
    case .inkling: return "inkling"
    case .prism: return "prism"
    case .doodle: return "doodle"
    case .joypip: return "joypip"
    case .unknown(let value): return value
    }
  }

  var displayTitle: String {
    switch self {
    case .blob: return "Blob"
    case .trillo: return "Trillo"
    case .bytebot: return "Bytebot"
    case .partypuff: return "Partypuff"
    case .inkling: return "Inkling"
    case .prism: return "Prism"
    case .doodle: return "Doodle"
    case .joypip: return "Joypip"
    case .unknown(let raw):
      guard let first = raw.first else { return "Atmochi" }
      return String(first).uppercased() + raw.dropFirst()
    }
  }
}

enum AtmochiColor: Equatable, Hashable, Sendable {
  case lavender
  case mint
  case peach
  case sky
  case butter
  case rose
  case ink
  case unknown(String)

  init?(rawColor: String, maxUTF8Bytes: Int = 64) {
    guard let cleaned = AtmochiTextSanitizer.cleanToken(rawColor, maxUTF8Bytes: maxUTF8Bytes) else {
      return nil
    }
    switch cleaned.lowercased() {
    case "lavender": self = .lavender
    case "mint": self = .mint
    case "peach": self = .peach
    case "sky": self = .sky
    case "butter": self = .butter
    case "rose": self = .rose
    case "ink": self = .ink
    default: self = .unknown(cleaned)
    }
  }

  var rawValue: String {
    switch self {
    case .lavender: return "lavender"
    case .mint: return "mint"
    case .peach: return "peach"
    case .sky: return "sky"
    case .butter: return "butter"
    case .rose: return "rose"
    case .ink: return "ink"
    case .unknown(let value): return value
    }
  }
}

// MARK: - Validation Limits & Errors

struct AtmochiValidationLimits: Equatable, Sendable {
  var maxRecordBytes: Int
  var maxSpritePNGBytes: Int
  var maxNameUTF8Bytes: Int
  var maxNameGraphemes: Int
  var maxFormUTF8Bytes: Int
  var maxColorUTF8Bytes: Int

  init(
    maxRecordBytes: Int = 512 * 1024,
    maxSpritePNGBytes: Int = 256 * 1024,
    maxNameUTF8Bytes: Int = 320,
    maxNameGraphemes: Int = 32,
    maxFormUTF8Bytes: Int = 64,
    maxColorUTF8Bytes: Int = 64
  ) {
    self.maxRecordBytes = maxRecordBytes
    self.maxSpritePNGBytes = min(maxSpritePNGBytes, AtmochiConstants.lexiconMaxBlobBytes)
    self.maxNameUTF8Bytes = maxNameUTF8Bytes
    self.maxNameGraphemes = maxNameGraphemes
    self.maxFormUTF8Bytes = maxFormUTF8Bytes
    self.maxColorUTF8Bytes = maxColorUTF8Bytes
  }
}

enum AtmochiValidationError: Error, Equatable, Sendable {
  case invalidOwnerDID
  case unsafePDSURL
  case oversizedRecord(limit: Int)
  case malformedRecordJSON
  case mismatchedRecordURI
  case mismatchedCollection
  case mismatchedRecordKey
  case invalidRecordCID
  case invalidPetName
  case invalidPetForm
  case invalidPetColor
  case unsupportedSpriteMIMEType(String)
  case invalidSpriteCID
  case oversizedSpriteBlob(size: Int, limit: Int)
  case invalidSpriteGeometry
  case invalidAnimationSpeed(Int)
  case invalidPNGSignature
  case pngDimensionsMismatch(width: Int, height: Int)
  case corruptPNGData
  case spriteCIDMismatch
}

// MARK: - Validated Record Descriptors

struct AtmochiSpriteSheetDescriptor: Equatable, Sendable {
  let blobCID: String
  let mimeType: String
  let declaredSize: Int
  let width: Int
  let height: Int
  let columns: Int
  let rows: Int
  let frames: Int
  let frameWidth: Int
  let frameHeight: Int
  let animationSpeedMs: Int
  let updatedAt: String?
}

struct VerifiedAtmochiRecord: Equatable, Sendable {
  let ownerDID: String
  let uri: String
  let recordCID: String?
  let name: String
  let form: AtmochiForm
  let color: AtmochiColor?
  let spriteDescriptor: AtmochiSpriteSheetDescriptor?
}
