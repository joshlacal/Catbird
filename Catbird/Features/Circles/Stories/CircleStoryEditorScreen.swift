#if os(iOS)
  import CatbirdStoryCanvas
  import SwiftUI

  /// The story editor for one Circle. It stays up until the story is posted, so
  /// a failure loses no work.
  struct CircleStoryEditorScreen: View {
    let circle: CircleSummary

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @State private var editor: StoryEditorModel?
    @State private var posting: CircleStoryPostingModel?
    @State private var picture: StoryImage?
    @State private var cannotDraw = false

    var body: some View {
      ZStack {
        theme.surface(.canvas).ignoresSafeArea()
        if let editor, let posting {
          StoryEditorView(
            model: editor,
            onClose: { dismiss() },
            onFinish: { image in
              picture = image
              post(with: posting)
            }
          )
          .disabled(posting.isBusy)
          .accessibilityHidden(posting.state != .idle)
          CircleStoryPostingOverlay(circle: circle, model: posting) { post(with: posting) }
        } else if cannotDraw {
          VStack(spacing: Space.md) {
            CatbirdNotice(
              tone: .danger,
              message: Text("This device can’t make stories.", comment: "Shown when the story editor can’t start."))
            Button {
              dismiss()
            } label: {
              Text("Close", comment: "Closes the story editor.")
            }
            .buttonStyle(.catbird(.primary, size: .md))
          }
          .padding(Space.screenMargin)
        }
        // The draft stays in memory, so the system must not snapshot it to disk.
        if scenePhase != .active {
          CircleStoryPrivacyCover()
        }
      }
      .task {
        guard editor == nil else { return }
        posting = CircleStoryPostingModel(service: appState.circleStoryService)
        do {
          editor = StoryEditorModel(renderer: try StoryRenderer())
        } catch {
          cannotDraw = true
        }
      }
      .onChange(of: posting?.state) {
        guard posting?.state == .posted else { return }
        PlatformHaptics.success()
        dismiss()
      }
      .onDisappear {
        if posting?.state != .posted { posting?.cancel() }
      }
    }

    private func post(with model: CircleStoryPostingModel) {
      guard let picture else { return }
      model.post(
        jpeg: picture.jpeg, width: picture.pixelSize.x, height: picture.pixelSize.y, to: circle)
    }
  }
#endif
