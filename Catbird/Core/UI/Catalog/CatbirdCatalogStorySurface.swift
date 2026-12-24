#if DEBUG && os(iOS)
  import CatbirdStoryCanvas
  import SwiftUI
  import UIKit

  /// The story editor with a drawing, some text and a page color, so there's
  /// something to select. Next shows the exported picture.
  struct CatalogStoryEditorSurface: View {
    @State private var model = Self.sample()
    @State private var finished: UIImage?

    var body: some View {
      if let finished {
        Image(uiImage: finished)
          .resizable()
          .scaledToFit()
          .accessibilityLabel(Text(verbatim: "Finished story"))
          .accessibilityIdentifier("story.finished")
      } else if let model {
        StoryEditorView(model: model) {
          self.model = Self.sample()
        } onFinish: { image in
          finished = UIImage(data: image.jpeg)
        }
      } else {
        CatbirdNotice(tone: .danger, message: Text(verbatim: "This device has no Metal support."))
      }
    }

    private static func sample() -> StoryEditorModel? {
      guard let renderer = try? StoryRenderer() else { return nil }
      let model = StoryEditorModel(renderer: renderer)
      if let backdrop = StoryBackdrop.all.first(where: { $0.id == "sea" }) {
        model.setBackground(.gradient(backdrop.gradient))
      }
      model.startText()
      model.draftText = StoryText("Snow day", typeface: .rounded, color: .black, highlight: .white, fontSize: 150)
      model.finishTool()
      model.select(nil)
      model.startDrawing()
      let wave = (0...120).map { step in
        let part = Double(step) / 120
        return BrushSample([200 + 680 * part, 1250 + sin(part * 12) * 60], time: part)
      }
      model.beginStroke(wave, pixelsPerUnit: 1)
      model.endStroke()
      model.finishTool()
      return model
    }
  }
#endif
