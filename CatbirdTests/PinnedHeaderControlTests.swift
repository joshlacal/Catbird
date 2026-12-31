#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  /// A pinned header's controls stay on screen while rows scroll behind them. The soft scroll edge
  /// effect fades out across the header, including the spaces between its controls.
  @Suite("Controls in a pinned header", .serialized)
  @MainActor
  struct PinnedHeaderControlTests {
    enum Control: String, CaseIterable {
      case profileTabs
      case filterChip

      @MainActor
      @ViewBuilder var view: some View {
        switch self {
        case .profileTabs:
          ProfileTabSelector(
            path: .constant(CatbirdNavigationPath()),
            selectedTab: .constant(.posts),
            isLabeler: false
          )
          .padding(.horizontal, Space.screenMargin)
        case .filterChip:
          CatbirdChip(title: Text(verbatim: "Posts")) {}
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.screenMargin)
        }
      }

      /// A spot inside the control, clear of its text: between two unselected tabs, or just inside
      /// the chip's leading edge.
      func spot(in header: CGRect) -> CGPoint {
        switch self {
        case .profileTabs: CGPoint(x: header.midX, y: header.midY)
        case .filterChip: CGPoint(x: header.minX + Space.screenMargin + 5, y: header.midY)
        }
      }
    }

    @Test("The default canvas shields pinned controls from scrolling rows", arguments: Control.allCases)
    func rowsDoNotShowThrough(_ control: Control) async throws {
      guard #available(iOS 26.0, *) else { return }
      let overWhite = try await Self.pinnedColors(of: control, overRows: .white)
      let overBlack = try await Self.pinnedColors(of: control, overRows: .black)
      #expect(Self.difference(overWhite.inside, overBlack.inside) <= 2, "Rows show through \(control.rawValue)")
      #expect(Self.difference(overWhite.beside, overBlack.beside) <= 2, "Rows show beside \(control.rawValue)")
    }

    @Test("The canvas appears only while pinned and clears when the header unpins")
    func canvasFollowsPinState() throws {
      guard #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled else { return }
      let header = PostListPinnedHeaderView(frame: CGRect(x: 0, y: 0, width: 390, height: ControlHeight.minHitTarget))
      let scroll = UIScrollView()
      for style in [UIUserInterfaceStyle.light, .dark] {
        header.traitOverrides.userInterfaceStyle = style
        header.update(isPinned: true, barHeight: 100, scrollView: scroll)
        let expected = CatbirdUIKitBackdrop.opaqueFillColor(
          themeManager: nil, traitCollection: header.traitCollection, surface: .canvas
        )
        #expect(header.backgroundConfiguration?.backgroundColor == expected)
        header.update(isPinned: false, barHeight: 100, scrollView: scroll)
        #expect((header.backgroundConfiguration?.backgroundColor?.cgColor.alpha ?? 0) == 0)
      }
    }

    @Test("Profile tabs keep the soft scroll edge without a solid rectangle when pinned")
    func profileTabsUseOnlyTheScrollEdge() async throws {
      guard #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled else { return }
      let list = try await PostListTestSupport.makePinnedProfileList(
        pinnedHeader: AnyView(Control.profileTabs.view.frame(minHeight: ControlHeight.minHitTarget)),
        pinnedBackground: .scrollEdge
      )
      defer {
        list.controller.cancelTasks()
        list.window.isHidden = true
      }
      let collection = list.collection
      for offset: CGFloat in [0, 900, 100, 900] {
        try await PostListTestSupport.scrollAndLayout(collection, to: offset)
        let pinned = offset == 900
        #expect(list.controller.isHeaderPinned == pinned)
        let header = try #require(
          collection.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 1)
          ) as? PostListPinnedHeaderView)
        for style in [UIUserInterfaceStyle.light, .dark] {
          header.traitOverrides.userInterfaceStyle = style
          header.layoutIfNeeded()
          #expect((header.backgroundConfiguration?.backgroundColor?.cgColor.alpha ?? 0) == 0)
          let edges = header.interactions.compactMap { $0 as? UIScrollEdgeElementContainerInteraction }
          #expect(edges.count == (pinned ? 1 : 0))
          if pinned {
            #expect(edges.first?.scrollView === collection)
            #expect(collection.topEdgeEffect.style == .soft)
          }
        }
      }
    }

    @Test("A solid bar supplies its own background in True Black")
    func noBaseOnASolidBar() {
      guard #available(iOS 26.0, *) else { return }
      let manager = ThemeManager(fontManager: FontManager())
      let savedMode = manager.darkThemeMode
      defer { manager.darkThemeMode = savedMode }
      manager.darkThemeMode = .black
      let header = PostListPinnedHeaderView(frame: CGRect(x: 0, y: 0, width: 390, height: ControlHeight.minHitTarget))
      let scroll = UIScrollView()
      header.traitOverrides.userInterfaceStyle = .dark
      header.update(isPinned: true, barHeight: 100, scrollView: scroll)
      header.update(isPinned: true, barHeight: 100, scrollView: scroll, themeManager: manager)
      #expect((header.backgroundConfiguration?.backgroundColor?.cgColor.alpha ?? 0) == 0)
    }

    /// Sample inside the control and between its edge and the side of the screen.
    private static func pinnedColors(
      of control: Control, overRows rowColor: Color
    ) async throws -> (inside: RenderedPixels.Color, beside: RenderedPixels.Color) {
      let list = try await PostListTestSupport.makePinnedProfileList(
        pinnedHeader: AnyView(control.view.frame(minHeight: ControlHeight.minHitTarget)),
        row: AnyView(rowColor.frame(height: 100))
      )
      defer {
        list.controller.cancelTasks()
        list.window.isHidden = true
      }
      list.window.windowScene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      try await PostListTestSupport.scrollAndLayout(list.collection, to: 1_000)
      try await PostListTestSupport.waitUntil(window: list.window) { list.controller.isHeaderPinned }
      try await Task.sleep(for: .milliseconds(200))

      let header = try #require(
        list.collection.supplementaryView(
          forElementKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 1)
        ))
      let frame = header.convert(header.bounds, to: list.window)
      let pixels = try render(list.window, named: "pinned-\(control.rawValue)-\(rowColor)")
      // The rows really are what is behind the header.
      let row = pixels.color(at: CGPoint(x: frame.midX, y: frame.maxY + 60))
      try #require(rowColor == .black ? row.isSolidBlack : row.isNearWhite, "The rows are \(row)")
      let margin = CGPoint(x: frame.minX + Space.xs, y: frame.midY)
      return (pixels.color(at: control.spot(in: frame)), pixels.color(at: margin))
    }

    private static func render(_ window: UIWindow, named name: String) throws -> RenderedPixels {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 2
      format.opaque = true
      format.preferredRange = .standard
      let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
        _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
      }
      Attachment.record(image.pngData() ?? Data(), named: "\(name).png")
      return try RenderedPixels(image: try #require(image.cgImage), scale: format.scale)
    }

    /// The largest difference between two colors in any channel, 0–255.
    private static func difference(_ lhs: RenderedPixels.Color, _ rhs: RenderedPixels.Color) -> Int {
      max(abs(lhs.red - rhs.red), abs(lhs.green - rhs.green), abs(lhs.blue - rhs.blue))
    }
  }
#endif
