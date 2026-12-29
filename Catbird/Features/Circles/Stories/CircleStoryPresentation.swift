import SwiftUI

/// The viewer, opened on one Circle's stories and going on through the rest.
struct CircleStoryViewerRequest: Identifiable {
  let id = UUID()
  let stories: [CircleStory]
  let startAt: Int

  /// `rings` in row order. Starts at the ring's first unseen story.
  init(opening ring: CircleStoryRing, in rings: [CircleStoryRing]) {
    stories = rings.flatMap(\.stories)
    let first = ring.firstUnseen ?? ring.stories.first?.id
    startAt = stories.firstIndex { $0.id == first } ?? 0
  }
}

/// The editor, making a story for one Circle.
struct CircleStoryEditorRequest: Identifiable {
  let circle: CircleSummary
  var id: String { circle.uri.uriString() }
}

extension View {
  /// The story viewer and editor screens (full-screen cover on iOS, sheet on macOS).
  func circleStoryScreens(
    viewer: Binding<CircleStoryViewerRequest?>, editor: Binding<CircleStoryEditorRequest?>
  ) -> some View {
    modifier(CircleStoryScreens(viewer: viewer, editor: editor))
  }
}

private struct CircleStoryScreens: ViewModifier {
  @Binding var viewer: CircleStoryViewerRequest?
  @Binding var editor: CircleStoryEditorRequest?
  @Environment(AppState.self) private var appState

  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .fullScreenCover(item: $viewer) { request in
          CircleStoryViewerView(request: request)
            .environment(appState)
        }
        .fullScreenCover(item: $editor) { request in
          CircleStoryEditorScreen(circle: request.circle)
            .environment(appState)
        }
    #else
      content
        .sheet(item: $viewer) { request in
          CircleStoryViewerView(request: request)
            .environment(appState)
            .frame(minWidth: 420, idealWidth: 480, minHeight: 640, idealHeight: 820)
        }
        .sheet(item: $editor) { request in
          CircleStoryEditorScreen(circle: request.circle)
            .environment(appState)
            .frame(minWidth: 480, idealWidth: 540, minHeight: 700, idealHeight: 820)
        }
    #endif
  }
}
