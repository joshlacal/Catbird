import Foundation

// MARK: - TilePresentationMode

/// Determines how an interactive Web Tile opens when the user taps its card.
enum TilePresentationMode: Hashable, Sendable {
  /// Runs inline inside the feed/thread card (with vertical scroll locked) plus an Expand-to-Sheet button.
  case inlineWithSheetExpand
  /// Opens directly in an expanded sheet (used for constrained/nested surfaces like compact quotes and chat bubbles).
  case sheetOnly
}

// MARK: - TileEmbedData

/// Embed data for rendering a tile in feed or chat contexts
struct TileEmbedData: Hashable, Sendable {
  /// AT Protocol URI for the tile record
  let uri: String
  /// CID of the tile record
  let recordCID: String
  /// The tile's content CID (from the record)
  let tileCID: String
  /// Tile name
  let name: String
  /// Tile description
  let tileDescription: String?
  /// URL to the first icon resource (resolved)
  let iconURL: URL?
  /// URL to the first screenshot resource (resolved for card banner)
  let screenshotURL: URL?
  /// Requested sizing
  let sizing: TileSizing?
  /// The full manifest (needed for live rendering)
  let manifest: TileManifest?
  /// Resolved author DID, if already known
  let authorDID: String?
  /// Resolved author PDS endpoint URL, if already known
  let pdsURL: URL?
  /// Original web URL if discovered via an external link (e.g. appmosphe.re)
  let sourceURL: URL?

  init(
    uri: String,
    recordCID: String,
    tileCID: String,
    name: String,
    tileDescription: String?,
    iconURL: URL?,
    screenshotURL: URL?,
    sizing: TileSizing?,
    manifest: TileManifest?,
    authorDID: String? = nil,
    pdsURL: URL? = nil,
    sourceURL: URL? = nil
  ) {
    self.uri = uri
    self.recordCID = recordCID
    self.tileCID = tileCID
    self.name = name
    self.tileDescription = tileDescription
    self.iconURL = iconURL
    self.screenshotURL = screenshotURL
    self.sizing = sizing
    self.manifest = manifest
    self.authorDID = authorDID
    self.pdsURL = pdsURL
    self.sourceURL = sourceURL
  }
}
