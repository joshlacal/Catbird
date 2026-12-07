//
//  LaunchHandoff.swift
//  Catbird
//
//  The loading screen draws the bird at 250pt in the centre of the screen. The
//  sign-in screen draws him smaller and near the top. These pieces let the
//  sign-in screen open looking exactly like the loading screen, then carry the
//  bird up to his place while the sky and the controls fade in, so he never
//  jumps.
//

import SwiftUI

/// What the loading screen and the first frame of the sign-in screen share.
enum LaunchScreen {
  /// The bird's size on the static launch screen and the loading screen.
  static let birdSize: CGFloat = 250
}

/// The "Loading…" caption under the loading screen's bird. Lay it over a view
/// that fills the whole screen; it places itself below the centred bird.
struct LaunchScreenCaption: View {
  var body: some View {
    Text("Loading…")
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(.secondary)
      .accessibilityHidden(true)
      .offset(y: LaunchScreen.birdSize / 2 + Space.x3l)
  }
}

/// The loading screen without its bird, laid over the sign-in screen's sky and
/// faded out as the bird rises.
struct LaunchHandoffBackdrop: View {
  /// 0 while the sign-in screen still looks like the loading screen, 1 once it
  /// has settled.
  let progress: CGFloat

  var body: some View {
    Color.clear
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay { LaunchScreenCaption() }
      .ignoresSafeArea()
      .background(Color.systemBackground)
      .opacity(1 - progress)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// Draws the sign-in bird where the loading screen drew him (centred on the
/// whole screen, at the loading screen's size) while `progress` is 0, and in
/// his own place once it reaches 1.
private struct LaunchHandoffBird: ViewModifier, Animatable {
  var progress: CGFloat
  /// The middle of the whole screen, safe areas included, in global coordinates.
  let screenMidY: CGFloat

  /// Animated in thousandths. A spring stops once it is within a small
  /// fixed distance of its target; measured on a 0...1 value, that left the
  /// bird a point short of his place, and he snapped the rest of the way.
  nonisolated var animatableData: CGFloat {
    get { progress * 1000 }
    set { progress = newValue / 1000 }
  }

  func body(content: Content) -> some View {
    let remaining = 1 - progress
    let screenMidY = screenMidY
    content.visualEffect { view, proxy in
      // The bird is as tall as he is wide and sits at the top of this view.
      let width = max(proxy.size.width, 1)
      let scale = 1 + (LaunchScreen.birdSize / width - 1) * remaining
      let top = proxy.frame(in: .global).minY
      return view
        .scaleEffect(scale, anchor: .top)
        .offset(y: (screenMidY - top - width * scale / 2) * remaining)
    }
  }
}

private struct ConditionalLaunchHandoffBird: ViewModifier {
  let active: Bool
  let progress: CGFloat
  let screenMidY: CGFloat

  @ViewBuilder
  func body(content: Content) -> some View {
    if active {
      content.modifier(LaunchHandoffBird(progress: progress, screenMidY: screenMidY))
    } else {
      content
    }
  }
}

extension View {
  /// Places the sign-in bird for the hand-off from the loading screen.
  /// Pass `active: false` when presented modally so `RealityView` is never
  /// wrapped in a no-op `.visualEffect` compositing pass.
  func launchHandoffBird(active: Bool = true, progress: CGFloat, screenMidY: CGFloat) -> some View {
    modifier(ConditionalLaunchHandoffBird(active: active, progress: progress, screenMidY: screenMidY))
  }
}
