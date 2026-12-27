import AuthenticationServices
import BluemojiKit
import Petrel
import SwiftUI

/// Creating an item is a separate public action, even from a private editor.
struct BluemojiUploadView: View {
  let appState: AppState
  let onCreated: (BluemojiItem) -> Void

  @Environment(\.bluemojiCatalog) private var catalog
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var artwork: BluemojiUploadImage?
  @FocusState private var describing: Bool
  @State private var name = ""
  @State private var alt = ""
  @State private var sticker = true
  @State private var publishing = false
  @State private var message: String?
  @State private var confirmed = false
  @State private var discarding = false

  private var hasUnsavedChanges: Bool {
    artwork != nil || !name.isEmpty || !alt.isEmpty || !sticker
  }

  private var alias: String? { try? BluemojiCatalog.alias(name) }

  private var canPublish: Bool {
    !publishing && artwork != nil && alias != nil
      && !alt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !appState.isAccountSwitchSuspended
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          BluemojiUploadSource(artwork: $artwork, notice: $message)
          VStack(alignment: .leading, spacing: Space.sm) {
            Text("Short name")
              .appFont(AppTextRole.headline)
              .accessibilityHidden(true)
            CatbirdTextField(
              text: $name, prompt: String(localized: "happy-cat"), label: String(localized: "Short name"),
              autocorrectionDisabled: true
            )
            .accessibilityIdentifier("bluemoji-new-name")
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
          VStack(alignment: .leading, spacing: Space.sm) {
            Text("Image description")
              .appFont(AppTextRole.headline)
              .accessibilityHidden(true)
            TextEditor(text: $alt)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .focused($describing)
              .scrollContentBackground(.hidden)
              .scrollDisabled(true)
              .frame(minHeight: ControlHeight.lg + Space.xl)
              .padding(.horizontal, Space.md)
              .padding(.vertical, Space.xs)
              .catbirdTextFieldChrome(isFocused: describing)
              .accessibilityLabel("Image description")
              .accessibilityIdentifier("bluemoji-new-alt")
          }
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
          .accessibilityIdentifier("bluemoji-publish")
          .disabled(!canPublish)
          .frame(maxWidth: .infinity)
        }
        .padding(Space.screenMargin)
        .disabled(publishing)
      }
      .scrollDismissesKeyboard(.interactively)
      .background(theme.surface(.canvas))
      .navigationTitle("New Bluemoji")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) {
            if hasUnsavedChanges { discarding = true } else { dismiss() }
          }
          .accessibilityIdentifier("bluemoji-cancel-creation")
          .disabled(publishing)
        }
      }
      .alert("Discard this Bluemoji?", isPresented: $discarding) {
        Button("Discard Bluemoji", role: .destructive) { dismiss() }
        Button("Keep Editing", role: .cancel) {}
      } message: {
        Text("The image, name and description will be removed from this form. Your draft will stay open.")
      }
      .alert("Publish to your public collection?", isPresented: $confirmed) {
        Button("Publish Publicly") {
          Task { await publish() }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("This publishes the image now. Your draft stays unsent.")
      }
    }
    .interactiveDismissDisabled(hasUnsavedChanges || publishing)
    .catbirdSheetChrome()
  }

  private func publish() async {
    guard canPublish, let artwork, let alias else { return }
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
        client: client, did: did, name: alias, alt: alt, imageData: artwork.data, sticker: sticker)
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
    } catch BluemojiError.tooLarge where sticker {
      message = String(
        localized:
          "This image is too large. Turn off “Also make a full-size sticker” to try just the emoji, or choose a simpler image."
      )
    } catch {
      message =
        (error as? BluemojiError)?.errorDescription
        ?? String(localized: "Couldn’t publish. Check your connection and try an unused name.")
    }
  }
}
