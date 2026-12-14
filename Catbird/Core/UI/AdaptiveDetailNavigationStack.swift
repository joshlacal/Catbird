//
//  AdaptiveDetailNavigationStack.swift
//  Catbird
//
//  A tab's navigation container. In a narrow scene it is an ordinary navigation
//  stack. In a scene wide enough for two phone-width panes (an unfolded iPhone
//  Duo in landscape, an iPad) the tab's root stays on the leading side and
//  whatever it navigates to opens beside it, so opening the device shows a second
//  level of the same hierarchy instead of a wider copy of the first.
//

#if os(iOS)
import SwiftUI

// MARK: - Layout

/// A raw display division reported by the system (`ReservedRegion` of kind `.division`).
struct AdaptiveDetailDivision: Equatable, Sendable {
  var frame: CGRect
  var isActive: Bool
}

/// The space a tab's navigation container has, and where a fold divides it.
struct AdaptiveDetailLayout: Equatable {
  /// Two panes need room for two phone-width columns.
  static let minimumSplitWidth: CGFloat = 800

  /// The band around the container's centre a fold has to cross to count as
  /// dividing the two panes. A division elsewhere belongs to some other layout.
  private static let centredFoldBand: ClosedRange<CGFloat> = 0.35...0.65

  var width: CGFloat = 0
  /// A division that runs top to bottom through the container, in the
  /// container's coordinate space. It has no width while the device is flat.
  var fold: CGRect?

  init() {}

  init(width: CGFloat, fold: CGRect? = nil) {
    self.width = width.isFinite ? max(0, width.rounded()) : 0
    self.fold = fold.map { Self.normalizedFold(AdaptiveDetailDivision(frame: $0, isActive: $0.width > 0)) }
  }

  init(width: CGFloat, division: AdaptiveDetailDivision?) {
    let containerWidth = width.isFinite ? max(0, width.rounded()) : 0
    self.width = containerWidth
    self.fold = division.flatMap { Self.selectVerticalFold(from: [$0], containerWidth: containerWidth) }
  }

  init(proxy: GeometryProxy) {
    let containerWidth = proxy.size.width.isFinite ? max(0, proxy.size.width.rounded()) : 0
    width = containerWidth
    if #available(iOS 27.1, *) {
      let divisions = proxy.reservedRegions(kind: .division, options: .includeInactive)
        .map { AdaptiveDetailDivision(frame: $0.frame, isActive: $0.isActive) }
      fold = Self.selectVerticalFold(from: divisions, containerWidth: containerWidth)
    }
  }

  /// Resolves a division region into the integral pane-split band.
  ///
  /// - An inactive division (a flat unfolded display queried via
  ///   `.includeInactive`) still includes interactive-content `margins` in its
  ///   `frame` (e.g. 41pt on iPhone Duo). While the display is flat, the panes
  ///   meet at a hairline along its zero-width centreline (`midX`) with no gap.
  /// - An active division (a partly folded display) reserves its full outward-
  ///   rounded width so neither pane sits inside the curved hinge.
  static func normalizedFold(_ division: AdaptiveDetailDivision) -> CGRect {
    let rect = division.frame
    guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else {
      return .zero
    }
    let minY = rect.minY.rounded(.down)
    let height = max(0, rect.height.rounded())
    guard division.isActive, rect.width > 0 else {
      let centreX = (rect.width > 0 ? rect.midX : rect.minX).rounded(.down)
      return CGRect(x: centreX, y: minY, width: 0, height: height)
    }
    let minX = rect.minX.rounded(.down)
    let maxX = rect.maxX.rounded(.up)
    return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: height)
  }

  /// Picks the vertical division (if any) from a list of divisions,
  /// preferring one that sits inside the centred split band.
  static func selectVerticalFold(from divisions: [AdaptiveDetailDivision], containerWidth: CGFloat) -> CGRect? {
    let vertical = divisions
      .filter { $0.frame.height > $0.frame.width && $0.frame.height > 0 }
      .map(Self.normalizedFold)
    if containerWidth > 0, let centred = vertical.first(where: { isCentredFold($0, in: containerWidth) }) {
      return centred
    }
    return vertical.first
  }

  private static func isCentredFold(_ fold: CGRect, in width: CGFloat) -> Bool {
    guard width > 0,
          fold.height > fold.width,
          fold.minX > 0,
          fold.maxX < width
    else { return false }
    return Self.centredFoldBand.contains(fold.midX / width)
  }

  var fitsTwoPanes: Bool { width >= Self.minimumSplitWidth }

  /// Wide iPadOS scenes (`regular` horizontal size class and at least `minimumSplitWidth`)
  /// host Ask Catbird in a native trailing `.inspector`; narrower scenes use a modal `.sheet`.
  static func usesCopilotInspector(
    horizontalSizeClass: UserInterfaceSizeClass?,
    width: CGFloat
  ) -> Bool {
    horizontalSizeClass == .regular && width.isFinite && width >= Self.minimumSplitWidth
  }

  private var centredFold: CGRect? {
    guard let fold, Self.isCentredFold(fold, in: width) else { return nil }
    return fold
  }

  /// The leading pane ends at the fold when there is one, so each pane sits on
  /// its own half of the display; otherwise the panes share the width equally.
  var listWidth: CGFloat {
    centredFold?.minX ?? (width / 2).rounded(.down)
  }

  /// The strip a partly folded display curves through. Nothing is placed in it.
  var foldWidth: CGFloat {
    centredFold?.width ?? 0
  }
}

// MARK: - List Path Relay

/// Stable proxy for the leading pane's navigation path binding.
///
/// UIKit bridges (`FeedCollectionViewControllerIntegrated`,
/// `NativeFeedRowCoordinator`, hosted collection cells) capture their
  /// `Binding<CatbirdNavigationPath>` once when created. Routing reads and writes
/// through one reference-backed binding keeps those captured bindings accurate
/// across live compact ↔ split transitions (folding/unfolding an iPhone Duo or
/// resizing Split View) without recreating controllers or reconfiguring cells.
@MainActor
final class AdaptiveDetailListPathRelay {
  private var splitsDetail = false
    private var backingPath: Binding<CatbirdNavigationPath> = .constant(CatbirdNavigationPath())

    private(set) lazy var listPath: Binding<CatbirdNavigationPath> = Binding(
    get: { [weak self] in
        guard let self else { return CatbirdNavigationPath() }
        return self.splitsDetail ? CatbirdNavigationPath() : self.backingPath.wrappedValue
    },
    set: { [weak self] newValue in
      guard let self else { return }
      if self.splitsDetail {
        // While split, the leading stack stays at root; ignore an empty write
        // (such as a compact→split teardown reconciliation) so it never wipes
        // the detail pane's stack.
        guard !newValue.isEmpty else { return }
        self.backingPath.wrappedValue = newValue
      } else {
        self.backingPath.wrappedValue = newValue
      }
    }
  )

    func update(splitsDetail: Bool, backing: Binding<CatbirdNavigationPath>) -> Binding<CatbirdNavigationPath> {
    self.splitsDetail = splitsDetail
    self.backingPath = backing
    return listPath
  }
}

// MARK: - Container

struct AdaptiveDetailNavigationStack<
  Root: View,
  Destination: View,
  DetailDestinations: ViewModifier
>: View {
    @Binding var path: CatbirdNavigationPath
  /// The tab's root. The binding it receives is the one to navigate with: beside
  /// a detail pane, appending to it replaces what that pane shows.
    @ViewBuilder var root: (Binding<CatbirdNavigationPath>) -> Root
    @ViewBuilder var destination: (NavigationDestination, Binding<CatbirdNavigationPath>) -> Destination
  var onDetailVisibilityChange: (Bool) -> Void = { _ in }
    var detailDestinations: (Binding<CatbirdNavigationPath>) -> DetailDestinations

    @Environment(AppState.self) private var appState: AppState?
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @State private var layout = AdaptiveDetailLayout()
  @State private var listPathRelay = AdaptiveDetailListPathRelay()

  init(
      path: Binding<CatbirdNavigationPath>,
      @ViewBuilder root: @escaping (Binding<CatbirdNavigationPath>) -> Root,
      @ViewBuilder destination: @escaping (NavigationDestination, Binding<CatbirdNavigationPath>) -> Destination,
      detailDestinations: @escaping (Binding<CatbirdNavigationPath>) -> DetailDestinations
  ) {
    self._path = path
    self.root = root
    self.destination = destination
    self.detailDestinations = detailDestinations
  }

  private var splitsDetail: Bool {
    horizontalSizeClass == .regular && layout.fitsTwoPanes
  }

  private var showsDetail: Bool {
    splitsDetail && !path.isEmpty
  }

    @ViewBuilder
    private func routeDestinationView(_ route: CatbirdRoute) -> some View {
      switch route {
      case .destination(let navDestination):
        destination(navDestination, $path)
      case .profile(let profileDestination):
        if let appState {
          NavigationHandler.viewForProfileDestination(
            profileDestination,
            path: $path,
            appState: appState
          )
        }
      }
    }

  var body: some View {
    let isRegularHorizontalSizeClass = horizontalSizeClass == .regular
    let listPath = listPathRelay.update(splitsDetail: splitsDetail, backing: $path)
    HStack(spacing: 0) {
      NavigationStack(path: listPath) {
        root(listPath)
          .environment(\.tabRootNavigationPath, listPath)
            .navigationDestination(for: CatbirdRoute.self) { routeDestinationView($0) }
      }
      .frame(width: showsDetail ? layout.listWidth : nil)

      if showsDetail {
        AdaptiveDetailSeparator(foldWidth: layout.foldWidth)
        NavigationStack(path: $path) {
          AdaptiveDetailBackdrop()
              .navigationDestination(for: CatbirdRoute.self) { routeDestinationView($0) }
            .modifier(detailDestinations($path))
        }
        .transition(.move(edge: .trailing))
      }
    }
    .onGeometryChange(for: AdaptiveDetailLayout.self) { proxy in
      guard isRegularHorizontalSizeClass else { return AdaptiveDetailLayout() }
      return AdaptiveDetailLayout(proxy: proxy)
    } action: { newLayout in
      if layout != newLayout {
        layout = newLayout
      }
    }
    .onChange(of: showsDetail, initial: true) { _, isVisible in
      onDetailVisibilityChange(isVisible)
    }
    .catbirdAnimation(Motion.enter, value: showsDetail)
  }
}

extension AdaptiveDetailNavigationStack where DetailDestinations == EmptyModifier {
  init(
      path: Binding<CatbirdNavigationPath>,
      onDetailVisibilityChange: @escaping (Bool) -> Void = { _ in },
      @ViewBuilder root: @escaping (Binding<CatbirdNavigationPath>) -> Root,
      @ViewBuilder destination: @escaping (NavigationDestination, Binding<CatbirdNavigationPath>) -> Destination
    ) {
    self.init(
      path: path,
      root: root,
      destination: destination,
      detailDestinations: { _ in EmptyModifier() }
    )
    self.onDetailVisibilityChange = onDetailVisibilityChange
  }
}

// MARK: - Environment

extension EnvironmentValues {
  /// The path a tab root navigates with, for root content that reaches for the
  /// tab path itself rather than being handed a binding. Nil outside an
  /// `AdaptiveDetailNavigationStack` root.
    @Entry var tabRootNavigationPath: Binding<CatbirdNavigationPath>?
}

// MARK: - Pane chrome

/// What lies under the detail pane's first screen. It is only seen in passing,
/// while that screen is popped and the pane closes.
private struct AdaptiveDetailBackdrop: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    theme.surface(.canvas)
      .ignoresSafeArea()
      .toolbar(.hidden, for: .navigationBar)
      .accessibilityHidden(true)
  }
}

/// A hairline between the panes, or the empty strip a partly folded display
/// curves through.
private struct AdaptiveDetailSeparator: View {
  let foldWidth: CGFloat
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if foldWidth > 0 {
      theme.surface(.canvas)
        .frame(width: foldWidth)
        .ignoresSafeArea(edges: .vertical)
        .accessibilityHidden(true)
    } else {
      CatbirdHairline(axis: .vertical)
        .ignoresSafeArea(edges: .vertical)
    }
  }
}
#endif
