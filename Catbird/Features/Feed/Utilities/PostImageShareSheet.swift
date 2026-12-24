#if os(iOS)
  import MessageUI
  import Nuke
  import Petrel
  import Photos
  import SwiftUI
  import UniformTypeIdentifiers

  struct PostImageShareSheet: View {
    let post: AppBskyFeedDefs.PostView
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.fontManager) private var fontManager
    @Environment(\.dismiss) private var dismiss

    @State private var format: PostImageFormat

    init(post: AppBskyFeedDefs.PostView, format: PostImageFormat = .portrait) {
      self.post = post
      _format = State(initialValue: format)
    }
    @State private var gradient = true
    @State private var images: [String: UIImage] = [:]
    @State private var preview: UIImage?
    @State private var loaded = false
    @State private var failed = false
    @State private var retry = 0
    @State private var saving = false
    @State private var notice: String?
    @State private var destination: Destination?

    private enum Destination: Identifiable {
      case share(UIImage)
      case message(Data)

      var id: String {
        switch self {
        case .share: "share"
        case .message: "message"
        }
      }
    }

    private var allowed: Bool { PostImagePolicy.canShare(post, appState: appState) }

    var body: some View {
      NavigationStack {
        Group {
          if allowed {
            ScrollView {
              VStack(spacing: Space.lg) {
                previewPanel
                Picker("Format", selection: $format) {
                  ForEach(PostImageFormat.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                  }
                }
                .pickerStyle(.segmented)
                Toggle("Accent gradient", isOn: $gradient)
                if let preview { actions(preview) }
                if let notice { Text(notice).appFont(AppTextRole.footnote) }
              }
              .frame(maxWidth: 480)
              .padding(Space.lg)
              .frame(maxWidth: .infinity)
            }
            .task(id: retry) { await prepare() }
            .onChange(of: format) { render() }
            .onChange(of: gradient) { render() }
          } else {
            ContentUnavailableView("Image sharing unavailable", systemImage: "eye.slash")
          }
        }
        .navigationTitle("Share as image")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Close") { dismiss() }
          }
        }
        .sheet(item: $destination) { item in
          switch item {
          case .share(let image): PostImageActivity(image: image)
          case .message(let data): PostMessageComposer(payload: .image(data))
          }
        }
      }
    }

    @ViewBuilder private var previewPanel: some View {
      if let preview {
        Image(uiImage: preview)
          .resizable().scaledToFit()
          .frame(maxHeight: 390)
          .catbirdClip(.lg)
          .accessibilityLabel(Text(post.record.decoded(AppBskyFeedPost.self)?.text ?? ""))
      } else if failed {
        ContentUnavailableView {
          Label("Couldn’t prepare this image", systemImage: "photo")
        } actions: {
          Button("Try again") { retry += 1 }.buttonStyle(.catbird(.tonal))
        }
      } else {
        ProgressView("Preparing image…").frame(height: 300)
      }
    }

    @ViewBuilder private func actions(_ image: UIImage) -> some View {
      if format == .story, let url = Self.instagramURL {
        Button {
          guard let data = image.pngData() else { return }
          UIPasteboard.general.setItems(
            [["com.instagram.sharedSticker.backgroundImage": data]],
            options: [.expirationDate: Date().addingTimeInterval(300), .localOnly: true])
          UIApplication.shared.open(url) { opened in
            if !opened { notice = String(localized: "Couldn’t open Instagram. Use Share image instead.") }
          }
        } label: {
          Label("Instagram Stories", systemImage: "camera")
        }
        .buttonStyle(.catbird(.tonal, fullWidth: true))
      }
      Button {
        destination = .share(image)
      } label: {
        Label("Share image", systemImage: "square.and.arrow.up")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

      HStack(spacing: Space.sm) {
        Button {
          save(image)
        } label: {
          Label("Save", systemImage: "square.and.arrow.down")
        }
        .disabled(saving)
        Button {
          UIPasteboard.general.image = image
          notice = String(localized: "Image copied")
        } label: {
          Label("Copy", systemImage: "doc.on.doc")
        }
      }
      .buttonStyle(.catbird(.muted, fullWidth: true))

      ThreadsImageAction(image: image)
      if MFMessageComposeViewController.canSendText() && MFMessageComposeViewController.canSendAttachments() {
        Button {
          if let data = image.pngData() { destination = .message(data) }
        } label: {
          Label("Messages", systemImage: "message")
        }
        .buttonStyle(.catbird(.tonal, fullWidth: true))
      }
    }

    static var instagramURL: URL? {
      guard let id = Bundle.main.object(forInfoDictionaryKey: "FacebookAppID") as? String,
        !id.isEmpty, id.allSatisfy(\.isNumber),
        let url = URL(string: "instagram-stories://share?source_application=\(id)"),
        UIApplication.shared.canOpenURL(url)
      else { return nil }
      return url
    }

    private func save(_ image: UIImage) {
      saving = true
      Task {
        defer { saving = false }
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
          notice = String(localized: "Allow Catbird to add photos in Settings to save this image.")
          return
        }
        do {
          try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAsset(from: image)
          }
          notice = String(localized: "Saved to Photos")
        } catch {
          notice = UserFacingError.message(for: error, action: "save this image")
        }
      }
    }

    private func prepare() async {
      loaded = false
      failed = false
      var media = PostImageMedia(post.embed).photos
      var avatars = [post.author.avatar]
      if let quote = PostModerationPresentation.quotedRecord(in: post) {
        media += PostImageMedia(quote).photos
        avatars.append(quote.author.avatar)
      }
      for uri in media + avatars.compactMap({ $0 }) {
        guard allowed, !Task.isCancelled else { return }
        let key = uri.uriString()
        guard images[key] == nil, let url = URL(string: key), url.scheme == "https" else { continue }
        let request = ImageRequest(
          url: url,
          processors: [
            ImageProcessors.Resize(size: CGSize(width: 1080, height: 1080), unit: .pixels, contentMode: .aspectFit)
          ])
        images[key] = try? await ImageLoadingManager.shared.pipeline.image(for: request)
      }
      guard !Task.isCancelled, allowed else { return }
      guard media.allSatisfy({ images[$0.uriString()] != nil }) else {
        failed = true
        return
      }
      loaded = true
      render()
    }

    private func render() {
      guard loaded else { return }
      notice = nil
      preview = Self.renderImage(
        post: post, images: images, format: format, gradient: gradient, style: (theme, fontManager))
      failed = preview == nil
    }

    /// Increase the layout width for unusually tall posts. Keep the output at the
    /// requested pixel dimensions and refuse export if the card still won't fit.
    static func renderImage(
      post: AppBskyFeedDefs.PostView, images: [String: UIImage], format: PostImageFormat,
      gradient: Bool, style: (CatbirdThemeColors, FontManager)
    ) -> UIImage? {
      let (theme, sourceFonts) = style
      let fontManager = PostImageFormat.exportFonts(from: sourceFonts)
      let size = format.pixels
      for width: CGFloat in [360, 432, 540, 720, 900, 1080] {
        let height = width * size.height / size.width
        let card = PostImageCard(post: post, images: images)
          .frame(width: width - Space.x3l)
          .fixedSize(horizontal: false, vertical: true)
          .environment(\.catbirdTheme, theme)
          .environment(\.fontManager, fontManager)
          .environment(\.colorScheme, theme.colorScheme)
          .dynamicTypeSize(.large)
        let measure = ImageRenderer(content: card)
        var fits = false
        measure.render { bounds, _ in fits = bounds.height <= height - Space.x3l }
        guard fits else { continue }
        let renderer = ImageRenderer(
          content: card.frame(width: width, height: height)
            .background {
              if gradient { BrandGradient.current(theme: theme) } else { theme.surface(.grouped) }
            })
        renderer.scale = size.width / width
        return renderer.uiImage
      }
      return nil
    }
  }

  private struct PostImageCard: View {
    let post: AppBskyFeedDefs.PostView
    let images: [String: UIImage]
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(alignment: .leading, spacing: Space.md) {
        author(post.author)
        if let record = post.record.decoded(AppBskyFeedPost.self), !record.text.isEmpty {
          Text(verbatim: record.text)
            .appFont(AppTextRole.title3)
            .fixedSize(horizontal: false, vertical: true)
        }
        attachments(PostImageMedia(post.embed))
        if let quote = PostModerationPresentation.quotedRecord(in: post) {
          VStack(alignment: .leading, spacing: Space.sm) {
            author(quote.author)
            if let record = quote.value.decoded(AppBskyFeedPost.self), !record.text.isEmpty {
              Text(verbatim: record.text)
                .appFont(AppTextRole.body)
                .fixedSize(horizontal: false, vertical: true)
            }
            attachments(PostImageMedia(quote))
          }
          .padding(Space.md)
          .background(theme.surface(.grouped))
          .catbirdClip(.md)
        }
        HStack(spacing: Space.sm) {
          Text(post.indexedAt.date, format: .dateTime.month().day().year())
          if post.editedAt != nil { Text("Edited") }
          Spacer(minLength: Space.xs)
          Label("Catbird", systemImage: "bird.fill")
            .foregroundStyle(theme.accentText)
        }
        .foregroundStyle(theme.text(.secondary))
        .appFont(AppTextRole.caption)
      }
      .foregroundStyle(theme.text(.primary))
      .padding(Space.lg)
      .background(theme.surface(.card))
      .catbirdClip(.xl)
    }

    private func author(_ profile: AppBskyActorDefs.ProfileViewBasic) -> some View {
      HStack(spacing: Space.sm) {
        if let key = profile.avatar?.uriString(), let avatar = images[key] {
          Image(uiImage: avatar)
            .resizable().scaledToFill()
            .frame(width: AvatarSize.md, height: AvatarSize.md)
            .clipShape(Circle())
        }
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(verbatim: profile.displayName ?? profile.handle.description)
            .appFont(AppTextRole.headline).lineLimit(1)
          Text(verbatim: "@\(profile.handle.description)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        Spacer(minLength: 0)
      }
    }

    @ViewBuilder private func attachments(_ media: PostImageMedia) -> some View {
      let photos = media.photos.compactMap { images[$0.uriString()] }
      if photos.count == 1, let first = photos.first {
        Image(uiImage: first)
          .resizable().scaledToFit()
          .frame(maxWidth: .infinity, maxHeight: 200)
          .catbirdClip(.md)
      } else if photos.count > 1 {
        let columns = photos.count > 4 ? 3 : 2
        let rows = (photos.count + columns - 1) / columns
        VStack(spacing: Space.xs) {
          ForEach(0..<rows, id: \.self) { row in
            HStack(spacing: Space.xs) {
              ForEach(0..<columns, id: \.self) { column in
                let index = row * columns + column
                if index < photos.count {
                  theme.surface(.grouped)
                    .frame(height: 200 / CGFloat(rows))
                    .overlay { Image(uiImage: photos[index]).resizable().scaledToFill() }
                    .clipped()
                }
              }
            }
          }
        }
        .catbirdClip(.md)
      }
      if media.video {
        Label("Video", systemImage: "play.circle").appFont(AppTextRole.caption)
      }
      if let link = media.external {
        Label(link.title.isEmpty ? link.uri.uriString() : link.title, systemImage: "link")
          .appFont(AppTextRole.subheadline)
          .lineLimit(2)
      }
    }
  }

  private struct PostImageActivity: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
      UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
  }

  struct PostMessageComposer: UIViewControllerRepresentable {
    enum Payload {
      case image(Data)
      case link(URL)
    }
    let payload: Payload

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
      let controller = MFMessageComposeViewController()
      controller.messageComposeDelegate = context.coordinator
      switch payload {
      case .image(let data):
        controller.addAttachmentData(data, typeIdentifier: UTType.png.identifier, filename: "Catbird.png")
      case .link(let url):
        controller.body = url.absoluteString
      }
      return controller
    }

    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
      func messageComposeViewController(
        _ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult
      ) {
        controller.dismiss(animated: true)
      }
    }
  }
#endif
