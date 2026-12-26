#if os(iOS)
  import CatbirdStoryCanvas
  import PhotosUI
  import SwiftUI

  /// The controls under the canvas. They change with the tool.
  struct StoryEditorPanel: View {
    let model: StoryEditorModel

    var body: some View {
      Group {
        switch model.mode {
        case .arrange:
          if let layer = model.selectedLayer {
            StoryLayerPanel(model: model, layer: layer)
          } else {
            StoryToolsPanel(model: model)
          }
        case .draw: StoryDrawPanel(model: model)
        case .text: StoryTextPanel(model: model)
        case .background: StoryBackgroundPanel(model: model)
        }
      }
      .frame(maxWidth: 560)
    }
  }

  /// A symbol over a short name. Up to five share a row, so at accessibility sizes a long name
  /// shrinks until it fits instead of being cut off, and holding one down shows it large.
  private struct StoryToolLabel: View {
    let systemImage: String
    let title: LocalizedStringKey
    var isSelected = false

    @Environment(\.catbirdTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
      VStack(spacing: Space.xs) {
        Image(systemName: systemImage)
          .catbirdSymbol(.toolbar)
          .frame(minHeight: Space.xxl)
        Text(title)
          .appFont(AppTextRole.caption)
          .lineLimit(1)
          .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.3 : 0.7)
      }
      .foregroundStyle(isSelected ? theme.accentText : theme.text(.primary))
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
      .accessibilityShowsLargeContentViewer {
        Label(title, systemImage: systemImage)
      }
    }
  }

  // MARK: - Tools

  private struct StoryToolsPanel: View {
    let model: StoryEditorModel

    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showingStickers = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let columns = typeSize.isAccessibilitySize ? 3 : 5
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(minimum: ControlHeight.minHitTarget), spacing: Space.sm), count: columns),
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

  private struct StoryLayerPanel: View {
    let model: StoryEditorModel
    let layer: StoryLayer

    var body: some View {
      HStack(spacing: Space.sm) {
        if case .text = layer.content {
          Button {
            model.startText(editing: layer.id)
          } label: {
            StoryToolLabel(systemImage: "character.cursor.ibeam", title: "Edit")
          }
        }
        Button {
          model.bringToFront(layer.id)
        } label: {
          StoryToolLabel(systemImage: "square.3.layers.3d.top.filled", title: "To Front")
        }
        .disabled(model.document.layers.last?.id == layer.id)
        Button(role: .destructive) {
          model.deleteLayer(layer.id)
        } label: {
          StoryToolLabel(systemImage: "trash", title: "Delete")
        }
        .accessibilityIdentifier("story.layer.delete")
        Button {
          model.select(nil)
        } label: {
          StoryToolLabel(systemImage: "checkmark", title: "Deselect")
        }
      }
      .buttonStyle(.plain)
      .padding(.horizontal, Space.screenMargin)
    }
  }

  // MARK: - Draw

  private struct StoryDrawPanel: View {
    @Bindable var model: StoryEditorModel

    var body: some View {
      VStack(spacing: Space.md) {
        HStack(spacing: Space.sm) {
          ForEach(Brush.Preset.allCases, id: \.self) { preset in
            Button {
              model.pen = preset
            } label: {
              StoryToolLabel(
                systemImage: preset.systemImage, title: preset.title, isSelected: model.pen == preset)
            }
            .accessibilityAddTraits(model.pen == preset ? .isSelected : [])
          }
        }
        .buttonStyle(.plain)
        Slider(value: $model.penScale, in: 0.4...3) {
          Text("Line width", comment: "Slider for how thick the story pen draws.")
        }
        StorySwatchRow(selection: model.inkColor) { model.inkColor = $0 }
          .padding(.horizontal, -Space.screenMargin)
      }
      .padding(.horizontal, Space.screenMargin)
    }
  }

  extension Brush.Preset {
    fileprivate var systemImage: String {
      switch self {
      case .ink: "pencil.tip"
      case .fineliner: "pencil"
      case .marker: "highlighter"
      case .lettering: "paintbrush.pointed"
      }
    }

    fileprivate var title: LocalizedStringKey {
      switch self {
      case .ink: "Ink"
      case .fineliner: "Fine"
      case .marker: "Marker"
      case .lettering: "Lettering"
      }
    }
  }

  // MARK: - Text

  private struct StoryTextPanel: View {
    @Bindable var model: StoryEditorModel

    @FocusState private var isFocused: Bool
    @Environment(\.catbirdTheme) private var theme

    private var words: Binding<String> {
      Binding {
        model.draftText.string
      } set: { value in
        let style = model.draftText
        model.draftText = StoryText(
          value, typeface: style.typeface, isBold: style.isBold, color: style.color,
          highlight: style.highlight, alignment: style.alignment, fontSize: style.fontSize)
      }
    }

    var body: some View {
      VStack(spacing: Space.md) {
        HStack(spacing: Space.sm) {
          typefaceMenu
          alignmentButton
          toggle("bold", "Bold", isOn: model.draftText.isBold) { model.draftText.isBold.toggle() }
          toggle("a.square.fill", "Highlight", isOn: model.draftText.highlight != nil, action: toggleHighlight)
        }
        .buttonStyle(.plain)
        TextField(text: words, axis: .vertical) {
          Text("Say something", comment: "Prompt in the story text field.")
        }
        .appFont(AppTextRole.body)
        .lineLimit(1...3)
        .focused($isFocused)
        .padding(Space.md)
        .background(theme.surface(.elevated), in: Radius.lg.shape)
        .accessibilityIdentifier("story.text.field")
        StorySwatchRow(selection: model.draftText.highlight ?? model.draftText.color, onSelect: setColor)
          .padding(.horizontal, -Space.screenMargin)
      }
      .padding(.horizontal, Space.screenMargin)
      .onAppear { isFocused = true }
    }

    private var typefaceMenu: some View {
      Menu {
        Picker(selection: $model.draftText.typeface) {
          ForEach(StoryText.Typeface.allCases, id: \.self) { typeface in
            Text(typeface.title).tag(typeface)
          }
        } label: {
          Text("Typeface", comment: "Menu of typefaces for story text.")
        }
      } label: {
        StoryToolLabel(systemImage: "textformat", title: model.draftText.typeface.title)
      }
      .accessibilityLabel(Text("Typeface", comment: "Menu of typefaces for story text."))
      .accessibilityValue(Text(model.draftText.typeface.title))
    }

    private var alignmentButton: some View {
      let alignment = model.draftText.alignment
      return Button {
        let all = StoryText.Alignment.allCases
        let index = all.firstIndex(of: alignment) ?? 0
        model.draftText.alignment = all[(index + 1) % all.count]
      } label: {
        StoryToolLabel(systemImage: alignment.systemImage, title: "Align")
      }
      .accessibilityValue(Text(alignment.title))
    }

    private func toggle(
      _ systemImage: String, _ title: LocalizedStringKey, isOn: Bool, action: @escaping () -> Void
    ) -> some View {
      Button(action: action) {
        StoryToolLabel(systemImage: systemImage, title: title, isSelected: isOn)
      }
      .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
    }

    /// With a highlight, the picked color is the box, and the words switch to
    /// black or white so they stay readable.
    private func setColor(_ color: StoryColor) {
      if model.draftText.highlight != nil {
        var text = model.draftText
        text.highlight = color
        text.color = color.readableInk
        model.draftText = text
      } else {
        model.draftText.color = color
      }
    }

    private func toggleHighlight() {
      var text = model.draftText
      if let highlight = text.highlight {
        text.highlight = nil
        text.color = highlight
      } else {
        text.highlight = text.color
        text.color = text.color.readableInk
      }
      model.draftText = text
    }
  }

  extension StoryText.Typeface {
    fileprivate var title: LocalizedStringKey {
      switch self {
      case .standard: "Standard"
      case .rounded: "Rounded"
      case .serif: "Serif"
      case .monospaced: "Mono"
      }
    }
  }

  extension StoryText.Alignment {
    fileprivate var systemImage: String {
      switch self {
      case .left: "text.alignleft"
      case .center: "text.aligncenter"
      case .right: "text.alignright"
      }
    }

    fileprivate var title: LocalizedStringKey {
      switch self {
      case .left: "Left"
      case .center: "Center"
      case .right: "Right"
      }
    }
  }

  // MARK: - Background

  private struct StoryBackgroundPanel: View {
    let model: StoryEditorModel

    private var solid: StoryColor? {
      if case .solid(let color) = model.document.background { return color }
      return nil
    }

    var body: some View {
      VStack(spacing: Space.md) {
        HStack(spacing: Space.md) {
          ForEach(StoryBackdrop.all) { backdrop in
            let isSelected = model.document.background == .gradient(backdrop.gradient)
            Button {
              model.setBackground(.gradient(backdrop.gradient))
            } label: {
              StorySwatchCircle(
                fill: LinearGradient(
                  colors: backdrop.gradient.stops.map { Color(cgColor: $0.color.cgColor) },
                  startPoint: .top, endPoint: .bottom),
                isSelected: isSelected)
            }
            .accessibilityLabel(Text(backdrop.name))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
          }
        }
        .buttonStyle(.plain)
        StorySwatchRow(selection: solid) { model.setBackground(.solid($0)) }
        if model.frontPhoto != nil {
          Button {
            Task { await model.matchBackgroundToPhoto() }
          } label: {
            Text("Match Photo", comment: "Gives the story a background in the colors of its photo.")
          }
          .buttonStyle(.catbird(.muted))
        }
      }
    }
  }

  // MARK: - Swatches

  private struct StorySwatchRow: View {
    let selection: StoryColor?
    let onSelect: (StoryColor) -> Void

    var body: some View {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.xs) {
          ForEach(StorySwatch.all) { swatch in
            Button {
              onSelect(swatch.color)
            } label: {
              StorySwatchCircle(
                fill: Color(cgColor: swatch.color.cgColor), isSelected: swatch.color == selection)
            }
            .accessibilityLabel(Text(swatch.name))
            .accessibilityAddTraits(swatch.color == selection ? .isSelected : [])
          }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Space.screenMargin)
      }
    }
  }

  private struct StorySwatchCircle<Fill: ShapeStyle>: View {
    let fill: Fill
    let isSelected: Bool

    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      Circle()
        .fill(fill)
        .strokeBorder(theme.border(.prominent), lineWidth: 1)
        .frame(width: ControlHeight.sm, height: ControlHeight.sm)
        .padding(Space.xs)
        .overlay {
          if isSelected { Circle().strokeBorder(theme.accentChrome, lineWidth: 2) }
        }
        .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
  }
#endif
