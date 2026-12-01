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
  /// The name for the tile (app name or title)
  let name: String

  /// Short overview of the content
  let description: String?

  /// Tags categorizing the tile
  let categories: [String]?

  /// Background color for the tile
  let backgroundColor: String?

  /// Icons for the tile
  let icons: [TileIcon]?

  /// Screenshots for card/banner images
  let screenshots: [TileScreenshot]?

  /// Requested sizing for the content
  let sizing: TileSizing?

  /// Resource map: path -> TileResource
  let resources: [String: TileResource]

  /// Short name fallback
  let shortName: String?

  /// Theme color
  let themeColor: String?

  /// CID link to the previous version of this tile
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

// MARK: - TileIcon

struct TileIcon: Codable, Hashable, Sendable {
  /// Path to icon resource (must be in resources map)
  let src: String
  /// Icon sizes (e.g., "192x192")
  let sizes: String?
  /// Icon purpose (e.g., "maskable")
  let purpose: String?

  init(src: String, sizes: String? = nil, purpose: String? = nil) {
    self.src = src
    self.sizes = sizes
    self.purpose = purpose
  }
}

// MARK: - TileScreenshot

struct TileScreenshot: Codable, Hashable, Sendable {
  /// Path to screenshot resource
  let src: String
  /// Screenshot dimensions
  let sizes: String?
  /// Accessibility label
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
  /// The blob source (contains CID reference)
  let src: TileResourceSource
  /// HTTP content-type for this resource, if declared in the manifest
  let contentType: String?
  /// Additional lowercased HTTP response headers declared on the resource entry
  let headers: [String: String]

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
  /// falling back to path-extension inference when the manifest omits `content-type`.
  func resolvedContentType(for path: String) -> String {
    if let declared = contentType?.trimmingCharacters(in: .whitespacesAndNewlines),
       !declared.isEmpty {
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
    switch ext {
    case "html", "htm": return "text/html"
    case "css": return "text/css"
    case "js", "mjs": return "text/javascript"
    case "json", "map": return "application/json"
    case "wasm": return "application/wasm"
    case "png": return "image/png"
    case "jpg", "jpeg": return "image/jpeg"
    case "gif": return "image/gif"
    case "svg": return "image/svg+xml"
    case "webp": return "image/webp"
    case "avif": return "image/avif"
    case "ico": return "image/x-icon"
    case "woff": return "font/woff"
    case "woff2": return "font/woff2"
    case "ttf": return "font/ttf"
    case "otf": return "font/otf"
    case "mp4": return "video/mp4"
    case "webm": return "video/webm"
    case "mp3": return "audio/mpeg"
    case "ogg": return "audio/ogg"
    case "wav": return "audio/wav"
    case "txt": return "text/plain"
    case "xml": return "application/xml"
    default: return "application/octet-stream"
    }
  }
}

// MARK: - TileResourceSource

/// Source reference for a tile resource (AT Protocol blob or direct CID link)
struct TileResourceSource: Codable, Hashable, Sendable {
  /// Blob type identifier (e.g. "blob")
  let type: String?
  /// Nested CID link reference (standard AT Protocol blob)
  let ref: TileResourceRef?
  /// Size in bytes
  let size: Int?
  /// MIME type (often application/octet-stream for PDS compatibility)
  let mimeType: String?
  /// Direct `$link` CID when a manifest uses a bare CID link instead of a blob envelope
  private let directLink: String?

  /// Canonical CID string extracted from either `ref.$link` or direct `$link`.
  var cidString: String? {
    if let link = ref?.link, !link.isEmpty {
      return link
    }
    if let directLink, !directLink.isEmpty {
      return directLink
    }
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

// MARK: - TileResourceRef

struct TileResourceRef: Codable, Hashable, Sendable {
  /// The CID link
  let link: String

  enum CodingKeys: String, CodingKey {
    case link = "$link"
  }

  init(link: String) {
    self.link = link
  }
}
