#if os(iOS)
  import SwiftUI

  /// Threads web intents accept text and links. Keep the image on this
  /// device and let the author paste it into the composer before publishing.
  struct ThreadsImageAction: View {
    let image: UIImage
    @Environment(\.openURL) private var openURL
    @State private var failed = false

    var body: some View {
      if let composer = URL(string: "https://www.threads.com/intent/post") {
        Button {
          guard let data = image.pngData() else {
            failed = true
            return
          }
          UIPasteboard.general.setItems(
            [["public.png": data]],
            options: [.expirationDate: Date().addingTimeInterval(300), .localOnly: true])
          openURL(composer) { accepted in failed = !accepted }
        } label: {
          Label("Copy image and open Threads", systemImage: "doc.on.clipboard")
        }
        .buttonStyle(.catbird(.tonal, fullWidth: true))
        .accessibilityHint("Paste the image into your Threads draft.")
        if failed {
          Text("Couldn’t open Threads. Use Share image instead.").appFont(AppTextRole.footnote)
        }
      }
    }
  }
#endif
