//
//  FlexibleHeaderGeometry.swift
//  Catbird
//
//  Created by Josh LaCalamito on 8/27/25.
//

/*
See the LICENSE.txt file for this sample's licensing information.

Abstract:
View modifiers that stretch a view in a scroll view when a person scrolls beyond the top bounds.
*/

import SwiftUI

@MainActor @Observable class FlexibleHeaderGeometry {
    /// How far the scroll view is pulled past its top, as a negative number; zero otherwise.
    var offset: CGFloat = 0
    /// True while a pull on the header is refreshing the screen.
    private(set) var isRefreshing = false

    /// How far past the top a person pulls before letting go starts a refresh.
    static let refreshPullDistance: CGFloat = 96

    /// The pull has gone far enough that letting go now refreshes.
    var isPullArmed: Bool { -offset >= Self.refreshPullDistance }

    init(offset: CGFloat = 0) {
        self.offset = offset
    }

    /// Runs `action` as the header's refresh, unless one is already running.
    ///
    /// The header refreshes in place: unlike `.refreshable`, nothing adds a
    /// content inset, so the banner springs back with the content when the
    /// person lets go instead of staying stretched over a refresh control.
    func refresh(_ action: @MainActor () async -> Void) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        await action()
        isRefreshing = false
    }
}

/// A view modifer that stretches content when the containing geometry offset changes.
private struct FlexibleHeaderContentModifier: ViewModifier {
    @Environment(FlexibleHeaderGeometry.self) private var geometry

    var baseHeight: CGFloat = 200

    func body(content: Content) -> some View {
        let height = baseHeight - geometry.offset
        content
            .frame(height: height)
            .overlay { FlexibleHeaderRefreshIndicator() }
            .padding(.bottom, geometry.offset)
            .offset(y: geometry.offset)
    }
}

/// The pull-to-refresh cue drawn on the stretching header: an arrow that fades
/// in with the pull and flips once letting go would refresh, then a spinner
/// while the refresh runs.
private struct FlexibleHeaderRefreshIndicator: View {
    @Environment(FlexibleHeaderGeometry.self) private var geometry

    var body: some View {
        let pull = min(max(-geometry.offset / FlexibleHeaderGeometry.refreshPullDistance, 0), 1)
        ZStack {
            if geometry.isRefreshing {
                ProgressView()
            } else {
                Image(systemName: "arrow.down")
                    .catbirdSymbol(.toolbar, weight: .semibold)
                    .rotationEffect(.degrees(geometry.isPullArmed ? 180 : 0))
            }
        }
        .frame(width: ControlHeight.md, height: ControlHeight.md)
        .catbirdGlass(in: Circle())
        .opacity(geometry.isRefreshing ? 1 : pull)
        .scaleEffect(geometry.isRefreshing ? 1 : 0.6 + 0.4 * pull)
        .catbirdAnimation(.instant, value: geometry.isPullArmed)
        .catbirdAnimation(.enter, value: geometry.isRefreshing)
        .sensoryFeedback(.impact(weight: .light), trigger: geometry.isPullArmed) { _, isArmed in
            isArmed && !geometry.isRefreshing
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A view modifier that tracks scroll view geometry to stretch a view with ``FlexibleHeaderContentModifier``,
/// and, given an action, refreshes when a person lets go of a pull past
/// ``FlexibleHeaderGeometry/refreshPullDistance``.
private struct FlexibleHeaderScrollViewModifier: ViewModifier {
    @State private var geometry = FlexibleHeaderGeometry()

    var onRefresh: (@MainActor () async -> Void)?

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(geometry.contentOffset.y + geometry.contentInsets.top, 0)
            } action: { _, offset in
                if offset == 0 {
                    if geometry.offset != 0 {
                        geometry.offset = 0
                    }
                } else if abs(geometry.offset - offset) >= 0.25 {
                    geometry.offset = offset
                }
            }
            .onScrollPhaseChange { oldPhase, newPhase in
                // The finger has just lifted, so the offset is still the pull it let go of.
                guard let onRefresh, oldPhase == .interacting, newPhase != .interacting,
                      geometry.isPullArmed
                else { return }
                Task { await geometry.refresh(onRefresh) }
            }
            .modifier(FlexibleHeaderRefreshAccessibilityAction(geometry: geometry, onRefresh: onRefresh))
            .environment(geometry)
    }
}

/// Keeps refresh reachable without a pull gesture (VoiceOver, Switch Control).
private struct FlexibleHeaderRefreshAccessibilityAction: ViewModifier {
    let geometry: FlexibleHeaderGeometry
    let onRefresh: (@MainActor () async -> Void)?

    func body(content: Content) -> some View {
        if let onRefresh {
            content.accessibilityAction(
                named: Text("Refresh", comment: "Accessibility action that reloads the current screen.")
            ) {
                Task { await geometry.refresh(onRefresh) }
            }
        } else {
            content
        }
    }
}

// MARK: - View Extensions

extension ScrollView {
    /// A function that returns a view after it applies `FlexibleHeaderScrollViewModifier` to it.
    @MainActor func flexibleHeaderScrollView() -> some View {
        modifier(FlexibleHeaderScrollViewModifier())
    }

    /// Like ``flexibleHeaderScrollView()``, and refreshes when a person pulls the header down past
    /// ``FlexibleHeaderGeometry/refreshPullDistance`` and lets go. Use this instead of `.refreshable`,
    /// whose control holds the content down and the banner stretched for as long as it runs.
    @MainActor func flexibleHeaderScrollView(onRefresh: @escaping @MainActor () async -> Void) -> some View {
        modifier(FlexibleHeaderScrollViewModifier(onRefresh: onRefresh))
    }
}

extension View {
    /// A function that returns a view after it applies `FlexibleHeaderContentModifier` to it.
    func flexibleHeaderContent(height: CGFloat = 200) -> some View {
        modifier(FlexibleHeaderContentModifier(baseHeight: height))
    }
}

/// Clips a banner header to a uniform rounded rectangle whose radius matches
/// the concentric radius of the banner's top corners against its container.
/// The zero default inset keeps banners full-bleed while preserving a minimum
/// corner radius on platforms that cannot resolve concentric geometry.
struct ConcentricBannerClip: ViewModifier {
  var horizontalInset: CGFloat = 0
  var minimumCornerRadius: CGFloat = Radius.lg.value

  @State private var resolvedTopRadius: CGFloat?

  init(horizontalInset: CGFloat = 0, minimumCornerRadius: CGFloat = Radius.lg.value) {
    self.horizontalInset = horizontalInset
    self.minimumCornerRadius = minimumCornerRadius
  }

  private struct ResolvedCornerRadius {
    let value: CGFloat
  }

  private var resolvedCornerRadius: ResolvedCornerRadius {
    ResolvedCornerRadius(value: max(resolvedTopRadius ?? 0, minimumCornerRadius))
  }

  func body(content: Content) -> some View {
    content
      .clipShape(RoundedRectangle(cornerRadius: resolvedCornerRadius.value, style: .continuous))
      .onGeometryChange(for: CGFloat.self) { proxy in
        #if compiler(>=6.4)
        if #available(anyAppleOS 27.0, *),
          let radii = proxy.concentricCornerRadii {
          return max(radii.topLeading, radii.topTrailing)
        }
        #endif
        return 0
      } action: { topRadius in
        if topRadius > 0, resolvedTopRadius != topRadius {
          resolvedTopRadius = topRadius
        }
      }
      .padding(.horizontal, horizontalInset)
  }
}
