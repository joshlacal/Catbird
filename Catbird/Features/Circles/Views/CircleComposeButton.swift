import PetrelCatbird
import SwiftUI

extension View {
  /// Offers a post in one of `circles`: a floating button on iPhone and iPad, a toolbar button on the Mac, which has
  /// no floating buttons. Without a Circle there is nothing to offer.
  func circleComposeButton(for circles: [CircleSummary]) -> some View {
    modifier(CircleComposeButtonModifier(circles: circles))
  }
}

extension [CircleSummary] {
  /// Names the action that starts a post in one of these Circles.
  var newPostTitle: Text {
    if count == 1, let circle = first {
      Text("New Post in \(circle.name)", comment: "Starts a post in one Circle — %1$@ is the Circle name.")
    } else {
      Text("New Circle Post", comment: "Starts a post in a Circle that is chosen next.")
    }
  }
}

/// Starts a post in a Circle. With one Circle the composer opens at once. With several it asks which one, so that a
/// private post never goes to a guessed audience.
struct CircleComposeControl<Content: View>: View {
  let circles: [CircleSummary]
  /// Runs once the composer has been asked for.
  var onCompose: () -> Void = {}
  @ViewBuilder let label: Content

  @Environment(SceneNavigationContext.self) private var sceneContext

  var body: some View {
    if circles.count == 1, let circle = circles.first {
      Button {
        PlatformHaptics.light()
        sceneContext.presentPostComposer(destination: .circle(circle))
        onCompose()
      } label: {
        label
      }
    } else {
      Menu {
        CircleComposeMenuItems(circles: circles, onCompose: onCompose)
      } label: {
        label
      }
      .accessibilityHint("Choose a Circle to compose a private post")
    }
  }
}

private struct CircleComposeMenuItems: View {
  let circles: [CircleSummary]
  let onCompose: () -> Void

  @Environment(SceneNavigationContext.self) private var sceneContext

  var body: some View {
    ForEach(circles, id: \.uri) { circle in
      Button {
        sceneContext.presentPostComposer(destination: .circle(circle))
        onCompose()
      } label: {
        Label {
          circles.count == 1 ? circles.newPostTitle : Text(verbatim: circle.name)
        } icon: {
          Image(systemName: circle.isEncrypted ? "lock.fill" : "person.2.fill")
        }
      }
    }
  }
}

private struct CircleComposeButtonModifier: ViewModifier {
  let circles: [CircleSummary]

  func body(content: Content) -> some View {
    #if os(iOS)
      content
        // An inset rather than an overlay, so that the last row can be scrolled clear of the button.
        .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
          if !circles.isEmpty {
            CircleFloatingComposeButton(circles: circles)
              .padding([.bottom, .trailing], FAB.edgeInset)
              .padding(.top, Space.sm)
          }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
    #else
      content.toolbar {
        if !circles.isEmpty {
          ToolbarItem(placement: .primaryAction) {
            CircleComposeControl(circles: circles) { Image(systemName: "square.and.pencil") }
              .accessibilityLabel(circles.newPostTitle)
          }
        }
      }
    #endif
  }
}

#if os(iOS)
  /// Home's compose button, for posts in a Circle.
  private struct CircleFloatingComposeButton: View {
    let circles: [CircleSummary]

    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.mainComposeOverlayActions) private var composeActions
    @State private var zoomAnchor = ComposeZoomSource.Anchor()

    /// An unfinished post is waiting for one of these Circles. A post for anyone else stays with Home's button.
    private var resumesDraft: Bool {
      let session = sceneContext.composerEditingSession
      guard session.hasMinimizedDraft, let destination = session.currentDraft?.circleDestination,
        destination.accountDID == appState.userDID, let circle = destination.circle
      else { return false }
      return circles.contains { $0.uri == circle.uri }
    }

    var body: some View {
      FloatingButtonContainer {
        control
          .floatingButtonGlass()
          .accessibilityLabel(
            resumesDraft
              ? Text(
                "Resume draft",
                comment: "Accessibility label on compose floating button when a minimized draft is waiting.")
              : circles.newPostTitle
          )
          .accessibilityIdentifier("circles.compose.fab")
      }
      .background { ComposeZoomSource(anchor: zoomAnchor) }
    }

    @ViewBuilder
    private var control: some View {
      if resumesDraft {
        Menu {
          CircleComposeMenuItems(circles: circles, onCompose: growComposer)
        } label: {
          ComposeButtonSymbol(hasDraft: true)
        } primaryAction: {
          PlatformHaptics.light()
          composeActions?.compose()
          growComposer()
        }
      } else {
        CircleComposeControl(circles: circles, onCompose: growComposer) { ComposeButtonSymbol(hasDraft: false) }
          .buttonStyle(.plain)
      }
    }

    /// The composer that was just asked for grows out of this button, whichever others are on screen.
    private func growComposer() {
      guard let request = sceneContext.postComposerRequest else { return }
      SceneComposerPresentationBridge.shared.markZoomTransition(for: request.id, from: zoomAnchor)
    }
  }
#endif
