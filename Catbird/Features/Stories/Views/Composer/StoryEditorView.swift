import CatbirdStoryCanvas
import SwiftUI

/// Makes a story from photos, text and drawing. Present it full screen on iOS
/// or in a sheet on macOS.
///
/// The editor doesn't post anything. It hands the finished picture to
/// `onFinish`, and whoever presents it chooses the audience and sends it.
struct StoryEditorView: View {
  let model: StoryEditorModel
  let onClose: () -> Void
  let onFinish: (StoryImage) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var isConfirmingClose = false
  @State private var isEditingAltText = false

  var body: some View {
    VStack(spacing: Space.md) {
      StoryEditorTopBar(
        model: model,
        onClose: close,
        onNext: finish
      )
      StoryCanvasView(model: model, onEditAltText: { isEditingAltText = true })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      StoryEditorPanel(model: model)
    }
    .padding(.vertical, Space.sm)
    .background(theme.surface(.canvas))
    .overlay(alignment: .top) { problemNotice }
    .sheet(isPresented: $isEditingAltText) {
      StoryAltTextSheet(model: model)
    }
    .confirmationDialog(
      Text("Discard this story?", comment: "Title when closing the story editor with unsaved work."),
      isPresented: $isConfirmingClose, titleVisibility: .visible
    ) {
      Button(role: .destructive, action: onClose) {
        Text("Discard Story", comment: "Closes the story editor and loses the story.")
      }
      Button(role: .cancel) {
      } label: {
        Text("Keep Editing", comment: "Returns to the story editor.")
      }
    } message: {
      Text("Catbird doesn’t keep drafts of stories.", comment: "Explains why closing the story editor loses work.")
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("story.editor")
  }

  @ViewBuilder private var problemNotice: some View {
    if let problem = model.problem {
      CatbirdNotice(tone: .warning, message: Text(problem.message), onDismiss: { model.problem = nil })
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.x6l)
        .transition(.opacity)
    }
  }

  private func close() {
    if model.hasUnsavedWork {
      isConfirmingClose = true
    } else {
      onClose()
    }
  }

  private func finish() {
    Task {
      if let image = await model.finish() { onFinish(image) }
    }
  }
}

// MARK: - Top bar

private struct StoryEditorTopBar: View {
  let model: StoryEditorModel
  let onClose: () -> Void
  let onNext: () -> Void

  var body: some View {
    HStack(spacing: Space.sm) {
      switch model.mode {
      case .arrange:
        CatbirdIconButton(systemImage: "xmark", label: "Close", style: .muted, action: onClose)
        Spacer()
        undoButton
        CatbirdIconButton(systemImage: "arrow.uturn.forward", label: "Redo", style: .muted) { model.redo() }
          .disabled(!model.history.canRedo)
        Button(action: onNext) {
          Text("Next", comment: "Finishes the story and goes on to choosing who sees it.")
        }
        .buttonStyle(.catbird(.primary, isLoading: model.isFinishing))
        .disabled(!model.hasContent)
        .accessibilityIdentifier("story.next")
      case .text:
        Button {
          model.cancelText()
        } label: {
          Text("Cancel", comment: "Leaves the story text tool without keeping changes.")
        }
        .buttonStyle(.catbird(.muted))
        Spacer()
        doneButton
      case .draw, .background:
        undoButton
        Spacer()
        doneButton
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .modifier(WindowControlsClearance())
  }

  private var undoButton: some View {
    CatbirdIconButton(systemImage: "arrow.uturn.backward", label: "Undo", style: .muted) { model.undo() }
      .disabled(!model.history.canUndo)
      .accessibilityIdentifier("story.undo")
  }

  private var doneButton: some View {
    Button {
      model.finishTool()
    } label: {
      Text("Done", comment: "Leaves the current story tool and keeps its changes.")
    }
    .buttonStyle(.catbird(.primary))
    .accessibilityIdentifier("story.done")
  }
}

// MARK: - Alt text sheet

private struct StoryAltTextSheet: View {
  let model: StoryEditorModel

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase
  @State private var draft = ""
  @FocusState private var isFocused: Bool

  private var characterCount: Int { draft.count }
  private var isAtLimit: Bool { characterCount >= StoryEditorModel.maxAltTextLength }
  private var isCovered: Bool {
    let manager = AppStateManager.shared
    return scenePhase != .active || manager.appLock.shouldWithholdContent(for: manager.lifecycle)
  }

  var body: some View {
    ZStack {
      NavigationStack {
        VStack(alignment: .leading, spacing: Space.md) {
          Text(
            "Describe this story so blind, low-vision, and sighted readers can understand the image.",
            comment: "Helper copy in the story alt-text editor sheet."
          )
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))

          ZStack(alignment: .topLeading) {
            if draft.isEmpty {
              Text(
                "Describe what’s in this story…",
                comment: "Placeholder in the story alt-text editor."
              )
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.tertiary))
              .padding(.horizontal, Space.md)
              .padding(.vertical, Space.md)
              .allowsHitTesting(false)
            }
            TextEditor(text: $draft)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .scrollContentBackground(.hidden)
              .focused($isFocused)
              .padding(Space.sm)
              .accessibilityLabel(Text("Image description", comment: "Accessibility label for the alt-text field."))
              .accessibilityIdentifier("story.alt.field")
          }
          .frame(minHeight: 160, maxHeight: .infinity)
          .background(theme.surface(.elevated), in: Radius.md.shape)
          .overlay(
            Radius.md.shape
              .strokeBorder(theme.border(.subtle), lineWidth: 1)
          )

          HStack {
            Text(verbatim: "\(characterCount) / \(StoryEditorModel.maxAltTextLength)")
              .appFont(AppTextRole.caption)
              .monospacedDigit()
              .foregroundStyle(isAtLimit ? theme.semantic(.warning) : theme.text(.secondary))
              .accessibilityIdentifier("story.alt.count")
            Spacer()
            if !draft.isEmpty {
              Button {
                draft = ""
              } label: {
                Text("Clear", comment: "Clears the story alt-text description.")
              }
              .buttonStyle(.catbird(.quiet, size: .sm))
              .accessibilityIdentifier("story.alt.clear")
            }
          }
        }
        .padding(Space.screenMargin)
        .navigationTitle(Text("Alt Text", comment: "Title of the story alt-text editor sheet."))
        .catbirdSheetToolbar(
          cancelTitle: "Cancel",
          onCancel: { dismiss() },
          confirmTitle: "Done",
          onConfirm: {
            model.altText = draft
            dismiss()
          }
        )
      }
      if isCovered {
        CircleStoryPrivacyCover()
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large])
    .onAppear {
      draft = String(model.altText.prefix(StoryEditorModel.maxAltTextLength))
      isFocused = true
    }
    .onChange(of: draft) { _, value in
      if value.count > StoryEditorModel.maxAltTextLength {
        draft = String(value.prefix(StoryEditorModel.maxAltTextLength))
      }
    }
  }
}

// MARK: - Canvas

private struct StoryCanvasView: View {
  let model: StoryEditorModel
  let onEditAltText: () -> Void

  private static let ratio = StoryDocument.canvasSize.x / StoryDocument.canvasSize.y

  var body: some View {
    StoryCanvasRepresentable(model: model)
      .overlay {
        GeometryReader { proxy in
          StoryCanvasOverlay(model: model, pointsPerUnit: proxy.size.width / StoryDocument.canvasSize.x)
        }
        .allowsHitTesting(false)
      }
      .catbirdClip(.lg)
      .overlay(alignment: .bottomLeading) {
        if model.mode == .arrange {
          altTextButton
        }
      }
      .overlay {
        if model.isLoadingPhoto { BirdSpinner() }
      }
      .aspectRatio(Self.ratio, contentMode: .fit)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text("Story", comment: "The picture being made in the story editor."))
      .accessibilityIdentifier("story.canvas")
  }

  private var altTextButton: some View {
    let hasAltText = model.trimmedAltText != nil
    return Button(action: onEditAltText) {
      Text("ALT", comment: "Button on the story canvas to add or edit image alt text.")
    }
    .buttonStyle(.catbird(hasAltText ? .tonal : .muted, size: .sm))
    .padding(Space.md)
    .accessibilityLabel(
      hasAltText
        ? Text("Edit alt text", comment: "Accessibility label when the story already has alt text.")
        : Text(
            "Add alt text",
            comment: "Accessibility label when the story has no alt text yet."
          ))
    .accessibilityValue(hasAltText ? Text(verbatim: model.trimmedAltText ?? "") : Text(""))
    .accessibilityIdentifier("story.alt")
  }
}

/// Alignment lines, the outline of the selected layer, and one
/// accessibility element for each layer.
private struct StoryCanvasOverlay: View {
  let model: StoryEditorModel
  let pointsPerUnit: Double

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ZStack(alignment: .topLeading) {
      ForEach(model.document.layers) { layer in
        layerFrame(layer)
      }
      if !model.guides.isEmpty { guideLines }
    }
    .environment(\.layoutDirection, .leftToRight)
  }

  private func layerFrame(_ layer: StoryLayer) -> some View {
    let size = layer.baseSize * layer.scale * pointsPerUnit
    let isSelected = model.selection == layer.id && model.mode == .arrange
    return Radius.xs.shape
      .strokeBorder(isSelected ? theme.accentChrome : .clear, lineWidth: 2)
      .frame(width: size.x, height: size.y)
      .contentShape(Rectangle())
      .rotationEffect(.radians(layer.rotation))
      .position(x: layer.center.x * pointsPerUnit, y: layer.center.y * pointsPerUnit)
      .modifier(StoryLayerAccessibility(model: model, layer: layer))
  }

  private var guideLines: some View {
    Path { path in
      for guide in model.guides {
        switch guide.axis {
        case .vertical:
          path.move(to: CGPoint(x: guide.position, y: guide.span.lowerBound))
          path.addLine(to: CGPoint(x: guide.position, y: guide.span.upperBound))
        case .horizontal:
          path.move(to: CGPoint(x: guide.span.lowerBound, y: guide.position))
          path.addLine(to: CGPoint(x: guide.span.upperBound, y: guide.position))
        }
      }
    }
    .applying(CGAffineTransform(scaleX: pointsPerUnit, y: pointsPerUnit))
    .stroke(theme.accentChrome, lineWidth: 1)
    .accessibilityHidden(true)
  }
}

/// Everything a gesture can do to a layer, for VoiceOver and Switch Control.
private struct StoryLayerAccessibility: ViewModifier {
  let model: StoryEditorModel
  let layer: StoryLayer

  private static let step = 60.0

  func body(content: Content) -> some View {
    content
      .accessibilityElement()
      .accessibilityLabel(label)
      .accessibilityAddTraits(model.selection == layer.id ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction { model.select(layer.id) }
      .accessibilityAdjustableAction { direction in
        model.nudge(layer.id, scale: direction == .increment ? 1.1 : 1 / 1.1)
      }
      .accessibilityActions {
        Button("Move Up") { model.nudge(layer.id, by: [0, -Self.step]) }
        Button("Move Down") { model.nudge(layer.id, by: [0, Self.step]) }
        Button("Move Left") { model.nudge(layer.id, by: [-Self.step, 0]) }
        Button("Move Right") { model.nudge(layer.id, by: [Self.step, 0]) }
        Button("Rotate Right") { model.nudge(layer.id, rotation: .pi / 12) }
        Button("Rotate Left") { model.nudge(layer.id, rotation: -.pi / 12) }
        Button("Delete") { model.deleteLayer(layer.id) }
      }
  }

  private var label: Text {
    switch layer.content {
    case .photo: Text("Photo", comment: "A photo layer in the story editor.")
    case .text(let text): Text(verbatim: text.string)
    case .drawing: Text("Drawing", comment: "A drawing layer in the story editor.")
    }
  }
}
