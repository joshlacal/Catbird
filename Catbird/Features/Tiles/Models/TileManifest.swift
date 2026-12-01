import Foundation

// MARK: - TileFitMode

/// Dimensions of a Web Tile that follow its rendered document content.
/// See: https://dasl.ing/tp-size.html
enum TileFitMode: String, Codable, Hashable, Sendable {
  case none
  case width
  case height
  case both
}

// MARK: - TileManifest

/// Represents a DASL Web Tile manifest (MASL metadata, Nov 2026 `ing.dasl.masl#masl`).
/// See: https://dasl.ing/tiles.html
struct TileManifest: Codable, Hashable, Sendable {
  let name: String
  let description: String?
  let categories: [String]?
  let backgroundColor: String?
  let icons: [TileIcon]?
  let screenshots: [TileScreenshot]?
  let sizing: TileSizing?
  let resources: [String: TileResource]
  let shortName: String?
  let themeColor: String?
  let prev: TileResourceRef?

  enum CodingKeys: String, CodingKey {
    case name, description, categories, icons, screenshots, sizing, resources
    case backgroundColor = "background_color"
    case shortName = "short_name"
    case themeColor = "theme_color"
    case prev
  }

  init(
    name: String,
    description: String? = nil,
    categories: [String]? = nil,
    backgroundColor: String? = nil,
    icons: [TileIcon]? = nil,
    screenshots: [TileScreenshot]? = nil,
    sizing: TileSizing? = nil,
    resources: [String: TileResource],
    shortName: String? = nil,
    themeColor: String? = nil,
    prev: TileResourceRef? = nil
  ) {
    self.name = name
    self.description = description
    self.categories = categories
    self.backgroundColor = backgroundColor
    self.icons = icons
    self.screenshots = screenshots
    self.sizing = sizing
    self.resources = resources
    self.shortName = shortName
    self.themeColor = themeColor
    self.prev = prev
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    name = try container.decode(String.self, forKey: .name)
    description = try container.decodeIfPresent(String.self, forKey: .description)
    categories = try container.decodeIfPresent([String].self, forKey: .categories)
    backgroundColor = try container.decodeIfPresent(String.self, forKey: .backgroundColor)
    icons = try container.decodeIfPresent([TileIcon].self, forKey: .icons)
    screenshots = try container.decodeIfPresent([TileScreenshot].self, forKey: .screenshots)
    sizing = try container.decodeIfPresent(TileSizing.self, forKey: .sizing)
    resources = try container.decode([String: TileResource].self, forKey: .resources)
    shortName = try container.decodeIfPresent(String.self, forKey: .shortName)
    themeColor = try container.decodeIfPresent(String.self, forKey: .themeColor)

    if let prevRef = try? container.decodeIfPresent(TileResourceRef.self, forKey: .prev) {
      prev = prevRef
    } else if let prevString = try container.decodeIfPresent(String.self, forKey: .prev),
              !prevString.isEmpty {
      prev = TileResourceRef(link: prevString)
    } else {
      prev = nil
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(name, forKey: .name)
    try container.encodeIfPresent(description, forKey: .description)
    try container.encodeIfPresent(categories, forKey: .categories)
    try container.encodeIfPresent(backgroundColor, forKey: .backgroundColor)
    try container.encodeIfPresent(icons, forKey: .icons)
    try container.encodeIfPresent(screenshots, forKey: .screenshots)
    try container.encodeIfPresent(sizing, forKey: .sizing)
    try container.encode(resources, forKey: .resources)
    try container.encodeIfPresent(shortName, forKey: .shortName)
    try container.encodeIfPresent(themeColor, forKey: .themeColor)
    try container.encodeIfPresent(prev, forKey: .prev)
  }
}

// MARK: - TileIcon & TileScreenshot

struct TileIcon: Codable, Hashable, Sendable {
  let src: String
  let sizes: String?
  let purpose: String?

  init(src: String, sizes: String? = nil, purpose: String? = nil) {
    self.src = src
    self.sizes = sizes
    self.purpose = purpose
  }
}

struct TileScreenshot: Codable, Hashable, Sendable {
  let src: String
  let sizes: String?
  let label: String?

  init(src: String, sizes: String? = nil, label: String? = nil) {
    self.src = src
    self.sizes = sizes
    self.label = label
  }
}

// MARK: - TileSizing

struct TileSizing: Codable, Hashable, Sendable {
  let width: Int?
  let height: Int?
  let minWidth: Int?
  let minHeight: Int?
  let maxWidth: Int?
  let maxHeight: Int?
  let fit: TileFitMode?

  enum CodingKeys: String, CodingKey {
    case width, height, minWidth, minHeight, maxWidth, maxHeight, fit
  }

  init(
    width: Int? = nil,
    height: Int? = nil,
    minWidth: Int? = nil,
    minHeight: Int? = nil,
    maxWidth: Int? = nil,
    maxHeight: Int? = nil,
    fit: TileFitMode? = nil
  ) {
    self.width = width
    self.height = height
    self.minWidth = minWidth
    self.minHeight = minHeight
    self.maxWidth = maxWidth
    self.maxHeight = maxHeight
    self.fit = fit
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    width = try container.decodeIfPresent(Int.self, forKey: .width)
    height = try container.decodeIfPresent(Int.self, forKey: .height)
    minWidth = try container.decodeIfPresent(Int.self, forKey: .minWidth)
    minHeight = try container.decodeIfPresent(Int.self, forKey: .minHeight)
    maxWidth = try container.decodeIfPresent(Int.self, forKey: .maxWidth)
    maxHeight = try container.decodeIfPresent(Int.self, forKey: .maxHeight)
    if let rawFit = try container.decodeIfPresent(String.self, forKey: .fit) {
      fit = TileFitMode(rawValue: rawFit)
    } else {
      fit = nil
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(width, forKey: .width)
    try container.encodeIfPresent(height, forKey: .height)
    try container.encodeIfPresent(minWidth, forKey: .minWidth)
    try container.encodeIfPresent(minHeight, forKey: .minHeight)
    try container.encodeIfPresent(maxWidth, forKey: .maxWidth)
    try container.encodeIfPresent(maxHeight, forKey: .maxHeight)
    try container.encodeIfPresent(fit?.rawValue, forKey: .fit)
  }
}

// MARK: - TileResource

/// A single resource in a tile's resource map
struct TileResource: Codable, Hashable, Sendable {
  let src: TileResourceSource
  let contentType: String?
  let headers: [String: String]

  private static let extensionMIMETypes: [String: String] = [
    "html": "text/html",
    "htm": "text/html",
    "css": "text/css",
    "js": "text/javascript",
    "mjs": "text/javascript",
    "json": "application/json",
    "map": "application/json",
    "wasm": "application/wasm",
    "png": "image/png",
    "jpg": "image/jpeg",
    "jpeg": "image/jpeg",
    "gif": "image/gif",
    "svg": "image/svg+xml",
    "webp": "image/webp",
    "avif": "image/avif",
    "ico": "image/x-icon",
    "woff": "font/woff",
    "woff2": "font/woff2",
    "ttf": "font/ttf",
    "otf": "font/otf",
    "mp4": "video/mp4",
    "webm": "video/webm",
    "mp3": "audio/mpeg",
    "ogg": "audio/ogg",
    "wav": "audio/wav",
    "txt": "text/plain",
    "xml": "application/xml"
  ]

  private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
      self.stringValue = stringValue
      self.intValue = nil
    }

    init?(intValue: Int) {
      self.stringValue = String(intValue)
      self.intValue = intValue
    }

    init(_ stringValue: String) {
      self.stringValue = stringValue
      self.intValue = nil
    }
  }

  init(
    src: TileResourceSource,
    contentType: String? = nil,
    headers: [String: String] = [:]
  ) {
    self.src = src
    self.contentType = contentType
    var normalized: [String: String] = [:]
    for (key, value) in headers {
      let lower = key.lowercased()
      guard lower != "src", lower != "content-type" else { continue }
      normalized[lower] = value
    }
    self.headers = normalized
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: DynamicCodingKey.self)
    src = try container.decode(TileResourceSource.self, forKey: DynamicCodingKey("src"))

    var parsedContentType: String?
    var parsedHeaders: [String: String] = [:]

    for key in container.allKeys {
      let lower = key.stringValue.lowercased()
      if lower == "src" { continue }
      guard let value = try? container.decode(String.self, forKey: key) else { continue }
      if lower == "content-type" {
        parsedContentType = value
      } else {
        parsedHeaders[lower] = value
      }
    }

    contentType = parsedContentType
    headers = parsedHeaders
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: DynamicCodingKey.self)
    try container.encode(src, forKey: DynamicCodingKey("src"))
    if let contentType {
      try container.encode(contentType, forKey: DynamicCodingKey("content-type"))
    }
    for (key, value) in headers {
      let lower = key.lowercased()
      guard lower != "src", lower != "content-type" else { continue }
      try container.encode(value, forKey: DynamicCodingKey(lower))
    }
  }

  /// Resolves the effective HTTP `Content-Type` for this resource at `path`,
  /// rejecting control characters (CRLF injection) and falling back to extension inference.
  func resolvedContentType(for path: String) -> String {
    if let declared = contentType?.trimmingCharacters(in: .whitespacesAndNewlines),
       !declared.isEmpty,
       !Self.containsControlChars(declared) {
      return declared
    }

    let cleanPath = path
      .split(separator: "?", maxSplits: 1).first
      .flatMap { $0.split(separator: "#", maxSplits: 1).first }
      .map(String.init) ?? path

    if cleanPath.isEmpty || cleanPath == "/" {
      return "text/html"
    }

    let ext = (cleanPath as NSString).pathExtension.lowercased()
    return Self.extensionMIMETypes[ext] ?? "application/octet-stream"
  }

  private static func containsControlChars(_ value: String) -> Bool {
    value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }
}

// MARK: - TileResourceSource & TileResourceRef

/// Source reference for a tile resource (AT Protocol blob or direct CID link)
struct TileResourceSource: Codable, Hashable, Sendable {
  let type: String?
  let ref: TileResourceRef?
  let size: Int?
  let mimeType: String?
  private let directLink: String?

  var cidString: String? {
    if let link = ref?.link, !link.isEmpty { return link }
    if let directLink, !directLink.isEmpty { return directLink }
    return nil
  }

  enum CodingKeys: String, CodingKey {
    case type = "$type"
    case ref
    case size, mimeType
    case directLink = "$link"
  }

  init(
    type: String? = nil,
    ref: TileResourceRef? = nil,
    size: Int? = nil,
    mimeType: String? = nil,
    directLink: String? = nil
  ) {
    self.type = type
    self.ref = ref
    self.size = size
    self.mimeType = mimeType
    self.directLink = directLink
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    type = try container.decodeIfPresent(String.self, forKey: .type)
    ref = try container.decodeIfPresent(TileResourceRef.self, forKey: .ref)
    size = try container.decodeIfPresent(Int.self, forKey: .size)
    mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
    directLink = try container.decodeIfPresent(String.self, forKey: .directLink)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(type, forKey: .type)
    try container.encodeIfPresent(ref, forKey: .ref)
    try container.encodeIfPresent(size, forKey: .size)
    try container.encodeIfPresent(mimeType, forKey: .mimeType)
    try container.encodeIfPresent(directLink, forKey: .directLink)
  }
}

struct TileResourceRef: Codable, Hashable, Sendable {
  let link: String

  enum CodingKeys: String, CodingKey {
    case link = "$link"
  }
}
