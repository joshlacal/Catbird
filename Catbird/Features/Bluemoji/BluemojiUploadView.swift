import AuthenticationServices
import BluemojiKit
import ImageIO
import Petrel
import PhotosUI
import SwiftUI

/// Creating an item is a separate public action, even from a private editor.
struct BluemojiUploadView: View {
  let appState: AppState
  let onCreated: (BluemojiItem) -> Void

  @Environment(\.bluemojiCatalog) private var catalog
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var photo: PhotosPickerItem?
  @State private var data: Data?
  @State private var preview: CGImage?
  @State private var name = ""
  @State private var alt = ""
  @State private var sticker = true
  @State private var publishing = false
  @State private var message: String?
  @State private var confirmed = false

  private var alias: String? { try? BluemojiCatalog.alias(name) }

  private var canPublish: Bool {
    !publishing && data != nil && alias != nil
      && !alt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !appState.isAccountSwitchSuspended
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          PhotosPicker(selection: $photo, matching: .images) {
            VStack(spacing: Space.md) {
              if let preview {
                Image(decorative: preview, scale: 1).resizable().scaledToFit()
                  .frame(width: AvatarSize.xxl, height: AvatarSize.xxl)
              }
              Label(photo == nil ? "Choose Image" : "Change Image", systemImage: "photo")
                .appFont(AppTextRole.headline)
            }
            .frame(maxWidth: .infinity, minHeight: ControlHeight.lg)
            .padding(.vertical, Space.md)
            .background(theme.surface(.grouped))
            .catbirdClip(.lg)
          }
          .buttonStyle(.plain)
          .foregroundStyle(theme.accentText)
          .accessibilityIdentifier("bluemoji-choose-image")
          VStack(alignment: .leading, spacing: Space.sm) {
            CatbirdTextField(
              text: $name, prompt: String(localized: "happy-cat"), label: String(localized: "Short name"),
              autocorrectionDisabled: true)
            if let alias {
              Text(verbatim: ":\(alias):")
                .appFont(AppTextRole.footnote).foregroundStyle(theme.text(.secondary))
            } else if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
              Text("Use 1–64 letters a–z, numbers, dots, hyphens or underscores. Colons are added for you.")
                .appFont(AppTextRole.footnote).foregroundStyle(theme.text(.secondary))
            } else {
              CatbirdNotice(
                tone: .warning,
                message:
                  "Use 1–64 letters a–z, numbers, dots, hyphens or underscores. Start and end with a letter or number. Avoid two hyphens in positions 3 and 4."
              )
            }
          }
          CatbirdTextField(
            text: $alt, prompt: String(localized: "Describe the image"), label: String(localized: "Alt text"))
          Toggle("Also make a full-size sticker", isOn: $sticker)
            .appFont(AppTextRole.body)
          CatbirdNotice(
            tone: .info, title: "Public collection",
            message:
              "Anyone can see and reuse this image, name and description, even if you’re writing a private message or story. Animated images become still pictures."
          )
          if let message {
            CatbirdNotice(tone: .warning, message: Text(verbatim: message))
          }
          Button {
            confirmed = true
          } label: {
            if publishing { ProgressView() } else { Text("Publish Publicly") }
          }
          .buttonStyle(.catbird(.primary))
          .disabled(!canPublish)
          .frame(maxWidth: .infinity)
        }
        .padding(Space.screenMargin)
        .disabled(publishing)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("New Bluemoji")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) { dismiss() }.disabled(publishing)
        }
      }
      .confirmationDialog("Publish to your public collection?", isPresented: $confirmed, titleVisibility: .visible) {
        Button("Publish Publicly") {
          Task { await publish() }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("This publishes the image now. Your draft stays unsent.")
      }
      .task(id: photo) { await loadPreview() }
    }
    .interactiveDismissDisabled(publishing)
    .catbirdSheetChrome()
  }

  private func loadPreview() async {
    preview = nil
    data = nil
    message = nil
    guard let photo else { return }
    do {
      guard let bytes = try await photo.loadTransferable(type: Data.self) else { throw BluemojiError.invalidImage }
      try Task.checkCancellation()
      guard bytes.count <= 32_000_000 else { throw BluemojiError.tooLarge }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 512
      ]
      guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      else { throw BluemojiError.invalidImage }
      data = bytes
      preview = thumbnail
    } catch {
      if !Task.isCancelled {
        message = (error as? BluemojiError)?.errorDescription ?? String(localized: "Couldn’t open this image.")
      }
    }
  }

  private func publish() async {
    guard canPublish, let data, let alias else { return }
    let did = appState.userDID
    let manager = AppStateManager.shared
    let client = appState.client
    publishing = true
    message = nil
    defer { publishing = false }
    do {
      guard manager.allowsPermissionRequest(for: did) else { throw BluemojiError.accountChanged }
      try appState.ageAccess.require(.generalContent)
      if case .gateway = await client.currentAuthMode {
        try await manager.authentication.ensureGatewayPermission(.createBluemoji) { url in
          try await webAuthenticationSession.authenticateCatbird(
            using: url, callbackRoute: .permissionCallback, preferredBrowserSession: .shared)
        }
      }
      guard manager.allowsPermissionRequest(for: did), !appState.isAccountSwitchSuspended else {
        throw BluemojiError.accountChanged
      }
      try appState.ageAccess.require(.generalContent)
      let item = try await catalog.upload(
        client: client, did: did, name: alias, alt: alt, imageData: data, sticker: sticker)
      guard manager.allowsPermissionRequest(for: did) else { throw BluemojiError.accountChanged }
      onCreated(item)
      dismiss()
    } catch is CancellationError {
      return
    } catch GatewayPermissionError.cancelled {
      return
    } catch is GatewayPermissionError {
      message = String(
        localized: "This account couldn’t grant permission to publish Bluemoji. You can still use existing ones.")
    } catch {
      message =
        (error as? BluemojiError)?.errorDescription
        ?? String(localized: "Couldn’t publish. Check your connection and try an unused name.")
    }
  }
}
