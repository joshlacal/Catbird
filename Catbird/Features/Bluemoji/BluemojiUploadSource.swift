import BluemojiKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct BluemojiUploadSource: View {
  @Binding var artwork: BluemojiUploadImage?
  @Binding var notice: String?
  @Environment(\.catbirdTheme) private var theme
  @State private var photo: PhotosPickerItem?
  @State private var choosingFile = false
  @State private var request: Request?
  @State private var problem: String?

  private enum Source {
    case file(URL)
    case photo(PhotosPickerItem)
  }

  private struct Request: Identifiable {
    let id = UUID()
    let source: Source
  }

  var body: some View {
    VStack(spacing: Space.md) {
      if let artwork {
        Image(artwork.thumbnail, scale: 1, label: Text("Selected image preview"))
          .resizable().scaledToFit()
          .frame(width: AvatarSize.xxl, height: AvatarSize.xxl)
          .accessibilityIdentifier("bluemoji-artwork-preview")
      } else if request != nil {
        ProgressView("Opening image…").appFont(AppTextRole.footnote)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.sm) { sources }.fixedSize(horizontal: true, vertical: false)
        VStack(spacing: Space.sm) { sources }
      }
      if let problem {
        CatbirdNotice(tone: .warning, message: Text(verbatim: problem))
      }
    }
    .frame(maxWidth: .infinity)
    .padding(Space.md)
    .background(theme.surface(.grouped))
    .catbirdClip(.lg)
    .onChange(of: photo) {
      guard let photo else { return }
      self.photo = nil
      choose(.photo(photo))
    }
    .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
      switch result {
      case .success(let url):
        choose(.file(url))
      case .failure(let error):
        guard (error as? CocoaError)?.code != .userCancelled else { return }
        request = nil
        artwork = nil
        notice = nil
        problem = String(localized: "Couldn’t open this file. Try choosing it again.")
      }
    }
    .task(id: request?.id) { [request] in
      if let request { await load(request) }
    }
  }

  @ViewBuilder
  private var sources: some View {
    PhotosPicker(selection: $photo, matching: .images) {
      Label("Photos", systemImage: "photo")
    }
    .buttonStyle(.catbird(.tonal))
    .accessibilityLabel("Choose image from Photos")
    .accessibilityIdentifier("bluemoji-choose-image")
    Button {
      choosingFile = true
    } label: {
      Label("Files", systemImage: "folder")
    }
    .buttonStyle(.catbird(.tonal))
    .accessibilityLabel("Choose image from Files")
    .accessibilityIdentifier("bluemoji-choose-file")
  }

  private func choose(_ source: Source) {
    // No old image can slip into a confirmation while its replacement is loading.
    artwork = nil
    problem = nil
    notice = nil
    request = Request(source: source)
  }

  private func load(_ pending: Request) async {
    defer { if pending.id == request?.id { request = nil } }
    do {
      let result: BluemojiUploadImage
      switch pending.source {
      case .photo(let image):
        guard let imported = try await image.loadTransferable(type: BluemojiUploadImage.self) else {
          throw BluemojiError.invalidImage
        }
        result = imported
      case .file(let url):
        result = try await .open(url)
      }
      if !Task.isCancelled, pending.id == request?.id { artwork = result }
    } catch {
      guard !Task.isCancelled, pending.id == request?.id else { return }
      problem = (error as? BluemojiError)?.errorDescription ?? String(localized: "Couldn’t open this image.")
    }
  }
}
