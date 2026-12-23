//
//  TileQAGalleryView.swift
//  Catbird
//
//  DEBUG-only standalone Web Tiles QA harness (AppState-free, live network enabled).
//  Launch via:
//    simctl launch <udid> blue.catbird -CatbirdWebTilesQA 1
//  Optional theme arg:
//    -CatbirdTheme light|dim|black
//

#if DEBUG
import Petrel
import SwiftUI

struct TileQAGalleryView: View {
  enum ThemeOption: String, CaseIterable, Identifiable {
    case light, dim, black

    var id: String { rawValue }
    var label: String {
      switch self {
      case .light: return "Light"
      case .dim: return "Dim"
      case .black: return "True Black"
      }
    }
    var themeArg: String { self == .light ? "light" : "dark" }
    var darkModeArg: String { self == .black ? "black" : "dim" }
  }

  @State private var fontManager: FontManager
  @State private var themeManager: ThemeManager
  @State private var themeOption: ThemeOption
  @State private var activeTileCoordinator = ActiveTileCoordinator()
  @State private var quoteTapCount = 0

  private let localFixture = TileLocalQAFixture.make()

  init() {
    let defaults = UserDefaults.standard
    let rawTheme = defaults.string(forKey: "CatbirdTheme")?.lowercased() ?? "dim"
    let initialTheme = ThemeOption(rawValue: rawTheme) ?? .dim
    let fontMgr = FontManager()
    fontMgr.applyFontSettings(
      fontStyle: defaults.string(forKey: "CatbirdFont") ?? "system",
      fontSize: defaults.string(forKey: "CatbirdFontSize") ?? "default",
      lineSpacing: "normal",
      letterSpacing: "normal",
      dynamicTypeEnabled: true,
        maxDynamicTypeSize: "accessibility3",
        effectiveBoldText: false
    )
    let themeMgr = ThemeManager(fontManager: fontMgr)
    themeMgr.applyTheme(
      theme: initialTheme.themeArg,
      darkThemeMode: initialTheme.darkModeArg,
      accentColor: "default"
    )
    _fontManager = State(initialValue: fontMgr)
    _themeManager = State(initialValue: themeMgr)
    _themeOption = State(initialValue: initialTheme)
  }

  var body: some View {
    TileQAGalleryContent(
      themeOption: $themeOption,
      quoteTapCount: $quoteTapCount,
      localFixture: localFixture
    )
    .environment(\.fontManager, fontManager)
    .environment(activeTileCoordinator)
    .applyTheme(themeManager)
    .onChange(of: themeOption) { _, next in
      themeManager.applyTheme(
        theme: next.themeArg,
        darkThemeMode: next.darkModeArg,
        accentColor: "default"
      )
    }
  }
}

// MARK: - Content

private struct TileQAGalleryContent: View {
  @Binding var themeOption: TileQAGalleryView.ThemeOption
  @Binding var quoteTapCount: Int
  let localFixture: TileLocalQAFixture

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: Space.lg) {
          Picker("Theme", selection: $themeOption) {
            ForEach(TileQAGalleryView.ThemeOption.allCases) { option in
              Text(option.label).tag(option)
            }
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("webtiles.qa.themePicker")

          liveRemoteSection
          localProtocolSection
          compactQuoteSection
        }
        .padding(Space.screenMargin)
      }
      .background(catbirdTheme.surface(.canvas))
      .navigationTitle("Web Tiles QA")
    }
  }

  @ViewBuilder
  private var liveRemoteSection: some View {
    CatbirdSectionHeader("Live ATProto Tiles")

    if let minesweeper = Self.minesweeperReference {
      TileEmbedView(reference: minesweeper, postID: "qa-minesweeper")
        .accessibilityIdentifier("webtiles.qa.minesweeper")
    }

    if let awaken = Self.awakenReference {
      TileEmbedView(reference: awaken, postID: "qa-awaken")
        .accessibilityIdentifier("webtiles.qa.awaken")
    }

    if let containment = Self.containmentReference {
      TileEmbedView(reference: containment, postID: "qa-containment")
        .accessibilityIdentifier("webtiles.qa.containment")
    }
  }

  @ViewBuilder
  private var localProtocolSection: some View {
    CatbirdSectionHeader("Local Protocol (tp-link & tp-size)")

    TileEmbedView(
      tile: localFixture.embedData,
      postID: "qa-local-protocol",
      resourceLoader: localFixture.resourceLoader
    )
    .accessibilityIdentifier("webtiles.qa.protocol")
  }

  @ViewBuilder
  private var compactQuoteSection: some View {
    CatbirdSectionHeader("Compact Quote (sheetOnly)")

    VStack(alignment: .leading, spacing: Space.sm) {
      HStack {
        Text("Quoted post wrapper")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
        Spacer()
        Text("Quote taps: \(quoteTapCount)")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .accessibilityIdentifier("webtiles.qa.quoteTapCount")
      }

      TileEmbedView(
        tile: localFixture.embedData,
        postID: "qa-compact-quote",
        presentationMode: .sheetOnly,
        resourceLoader: localFixture.resourceLoader
      )
      .accessibilityIdentifier("webtiles.qa.compactQuoteTile")
    }
    .padding(Space.md)
    .catbirdCard(.embed)
    .contentShape(Rectangle())
    .onTapGesture { quoteTapCount += 1 }
    .accessibilityIdentifier("webtiles.qa.compactQuoteCard")
  }

  private static let minesweeperReference: TileReference? = TileReference(
    authority: .did("did:plc:izttpdp3l6vss5crelt5kcux"),
    rkey: "3mcjwwoqjqs2v",
    sourceURL: URL(string: "https://appmosphe.re/did:plc:izttpdp3l6vss5crelt5kcux/3mcjwwoqjqs2v"),
    previewTitle: "Minesweeper",
    previewDescription: "Live DID-addressed DASL Web Tile fetched directly from ATProto PDS."
  )

  private static let awakenReference: TileReference? = URL(
    string: "https://appmosphe.re/@rpg.actor/3n3kjmiklzk24"
  ).flatMap {
    TileReference.detect(
      url: $0,
      title: "Awaken",
      description: "Live handle-addressed appmosphe.re tile testing bidirectional DID verification."
    )
  }

  private static let containmentReference: TileReference? = TileReference(
    authority: .handle("robin.berjon.com"),
    rkey: "bad",
    sourceURL: URL(string: "https://appmosphe.re/@robin.berjon.com/bad"),
    previewTitle: "Red-Team Containment Tile",
    previewDescription: "Robin Berjon Web Tile security & sandbox containment verification suite."
  )
}

// MARK: - Local CID-Verified Fixture

private struct TileLocalQAFixture {
  let embedData: TileEmbedData
  let resourceLoader: TileResourceLoader

  private static let htmlData = Data(
    """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1">
      <link rel="stylesheet" href="/style.css">
    </head>
    <body>
      <h3>Catbird Protocol Harness</h3>
      <p id="status">Ready (CID-verified local tile)</p>
      <div class="row">
        <button id="btn-link" type="button">Open External Link (tp-link)</button>
        <a id="anchor-link" href="https://dasl.ing/web-tiles/?source=anchor">Anchor Link (tp-link)</a>
      </div>
      <div class="row">
        <button id="btn-grow" type="button">Grow 460pt (tp-size)</button>
        <button id="btn-shrink" type="button">Shrink 220pt (tp-size)</button>
      </div>
      <script type="module" src="/app.js"></script>
    </body>
    </html>
    """.utf8
  )

  private static let cssData = Data(
    """
    body { font-family: -apple-system, sans-serif; margin: 16px; color: #111; background: #f8fafc; }
    @media (prefers-color-scheme: dark) { body { color: #f1f5f9; background: #0f172a; } }
    h3 { margin: 0 0 8px; font-size: 16px; }
    #status { font-size: 13px; margin: 0 0 12px; opacity: 0.8; }
    .row { display: flex; flex-wrap: wrap; gap: 8px; margin-bottom: 10px; align-items: center; }
    button, a { font: inherit; font-size: 13px; padding: 8px 12px; border-radius: 10px; border: 1px solid #64748b; background: transparent; color: inherit; text-decoration: none; cursor: pointer; }
    """.utf8
  )

  private static let scriptData = Data(
    """
    import { openLink } from '/.well-known/web-tiles/link.js';
    import { requestSize } from '/.well-known/web-tiles/size.js';
    const status = document.getElementById('status');
    document.getElementById('btn-link').addEventListener('click', async () => {
      status.textContent = 'Requesting tp-link confirmation...';
      const res = await openLink('https://example.com/catbird-webtiles?verify=full-url&mode=qa');
      status.textContent = 'tp-link result: opened=' + res.opened;
    });
    document.getElementById('btn-grow').addEventListener('click', async () => {
      const grant = await requestSize({ width: 320, height: 460 });
      status.textContent = 'tp-size granted: ' + grant.width + 'x' + grant.height;
    });
    document.getElementById('btn-shrink').addEventListener('click', async () => {
      const grant = await requestSize({ width: 320, height: 220 });
      status.textContent = 'tp-size granted: ' + grant.width + 'x' + grant.height;
    });
    """.utf8
  )

  static func make() -> TileLocalQAFixture {
    let htmlCID = CID.fromBlob(htmlData).string
    let cssCID = CID.fromBlob(cssData).string
    let jsCID = CID.fromBlob(scriptData).string
    let blobs: [String: Data] = [htmlCID: htmlData, cssCID: cssData, jsCID: scriptData]

    let manifest = TileManifest(
      name: "Protocol Test Tile",
      description: "Local CIDv1-verified tile exercising tp-link confirmation and tp-size dynamic resizing.",
      sizing: TileSizing(width: 320, height: 240, minWidth: 200, minHeight: 160, maxHeight: 520),
      resources: [
        "/": TileResource(src: TileResourceSource(directLink: htmlCID), contentType: "text/html; charset=utf-8"),
        "/style.css": TileResource(src: TileResourceSource(directLink: cssCID), contentType: "text/css; charset=utf-8"),
        "/app.js": TileResource(src: TileResourceSource(directLink: jsCID), contentType: "text/javascript; charset=utf-8")
      ]
    )

    let authorDID = "did:plc:catbirdlocalqa0000000000"
    let pdsURL = URL(string: "https://pds.local.invalid")!
    let embedData = TileEmbedData(
      uri: "at://\(authorDID)/ing.dasl.masl/qa-protocol",
      recordCID: "qa-protocol",
      tileCID: htmlCID,
      name: manifest.name,
      tileDescription: manifest.description,
      iconURL: nil,
      screenshotURL: nil,
      sizing: manifest.sizing,
      manifest: manifest,
      authorDID: authorDID,
      pdsURL: pdsURL
    )

    let cacheDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("catbird-tile-qa-\(UUID().uuidString)", isDirectory: true)
    let loader = TileResourceLoader(
      cacheDirectory: cacheDir,
      fetcher: { url in
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let cid = queryItems?.first(where: { $0.name == "cid" })?.value ?? ""
        guard let data = blobs[cid] else { throw TileResourceError.resourceNotFound(path: cid) }
        return data
      }
    )

    return TileLocalQAFixture(embedData: embedData, resourceLoader: loader)
  }
}
#endif
