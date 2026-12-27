#if os(iOS)
  import PhotosUI
  import SwiftUI

  // MARK: - Tools

  struct StoryToolsPanel: View {
    let model: StoryEditorModel

    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showingStickers = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let columns = typeSize.isAccessibilitySize ? 3 : 5
      LazyVGrid(
        columns: Array(
          repeating: GridItem(.flexible(minimum: ControlHeight.minHitTarget), spacing: Space.sm), count: columns),
        spacing: Space.sm
      ) {
        PhotosPicker(selection: $pickedPhoto, matching: .images) {
          StoryToolLabel(systemImage: "photo", title: "Photo")
        }
        .disabled(model.isLoadingPhoto)
        .accessibilityIdentifier("story.tool.photo")
        tool("face.smiling", "Sticker", "sticker") { showingStickers = true }
          .disabled(model.isLoadingPhoto)
        tool("textformat", "Text", "text") { model.startText() }
        tool("pencil.tip", "Draw", "draw") { model.startDrawing() }
        tool("paintpalette", "Background", "background") { model.startChoosingBackground() }
      }
      .buttonStyle(.plain)
      .padding(.horizontal, Space.screenMargin)
      .sheet(isPresented: $showingStickers) {
        BluemojiPicker(imageAction: "Add to Story", onImage: { data, alt in model.addSticker(data: data, alt: alt) })
      }
      .onChange(of: pickedPhoto) { _, item in
        guard let item else { return }
        pickedPhoto = nil
        Task { await model.addPhoto { try await item.loadTransferable(type: Data.self) } }
      }
    }

    private func tool(
      _ systemImage: String, _ title: LocalizedStringKey, _ name: String, action: @escaping () -> Void
    ) -> some View {
      Button(action: action) { StoryToolLabel(systemImage: systemImage, title: title) }
        .accessibilityIdentifier("story.tool.\(name)")
    }
  }
#endif
