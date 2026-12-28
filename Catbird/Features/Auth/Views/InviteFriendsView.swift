import Nuke
import OSLog
import Petrel
import SwiftUI

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

/// Themed QR pass card and invite sharing view (G66).
public struct InviteFriendsView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.displayScale) private var displayScale
  @Environment(\.fontManager) private var fontManager
  @Environment(\.moderationPolicy) private var moderationPolicy

  @State private var selectedTheme: InviteTheme = .day
  @State private var showScanner: Bool = false
  @State private var copiedToClipboard: Bool = false
  @State private var qrImage: PlatformImage?
  @State private var preloadedAvatar: PlatformImage?
  @State private var renderedPassImage: PlatformImage?

  private let logger = Logger(subsystem: "blue.catbird", category: "InviteFriendsView")

  /// Opens a scanned profile after this sheet closes. Without it, the profile opens in the current tab.
  private let onOpenProfile: ((String) -> Void)?

  public init(onOpenProfile: ((String) -> Void)? = nil) {
    self.onOpenProfile = onOpenProfile
  }

  /// Falls back to the cached handle, then the account DID (bsky.app profile links accept both),
  /// so the invite never points at someone else's profile while the profile is still loading.
  private var currentHandle: String {
    appState.currentUserProfile?.handle.description
      ?? AppStateManager.shared.authentication.getCachedProfileData(for: appState.userDID)?.handle
      ?? appState.userDID
  }

  private var currentDisplayName: String {
    appState.currentUserProfile?.displayName ?? currentHandle
  }

  private var currentAvatarURL: URL? {
    guard let avatar = appState.currentUserProfile?.avatar else { return nil }
    return URL(string: avatar.uriString())
  }

  private var inviteURL: URL {
    InviteURLHelper.canonicalInviteURL(for: currentHandle) ?? URL(string: "https://bsky.app")!
  }

  private var footerDisplayText: String {
    InviteURLHelper.displayURLText(for: inviteURL)
  }

  private var storageKey: String {
    "invite.theme.\(appState.userDID)"
  }

  public var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xl) {
          Text("Share your personal QR code or invite link to connect on Bluesky")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.xxl)
            .padding(.top, Space.sm)

          VStack(spacing: Space.md) {
            CatbirdQRPassCard(
              title: currentDisplayName,
              subtitle: "@\(currentHandle)",
              footerText: footerDisplayText,
              theme: selectedTheme,
              qrImage: qrImage,
              avatarURL: currentAvatarURL,
              avatarDID: appState.userDID,
              avatarLabels: appState.currentUserProfile?.labels,
              footerCopied: copiedToClipboard,
              onSwipeStep: { step in
                stepTheme(by: step)
              },
              onTapFooter: {
                handleCopyLink()
              }
            )
            .frame(maxWidth: CatbirdQRPassRenderer.exportWidth)

            CatbirdSkyThemeIndicator(
              selectedTheme: selectedTheme,
              onStep: { step in
                stepTheme(by: step)
              }
            )
          }
          .padding(.horizontal, Space.xxl)

          actionButtons
            .frame(maxWidth: CatbirdQRPassRenderer.exportWidth)
            .padding(.horizontal, Space.xxl)
            .padding(.bottom, Space.xxl)
        }
        .frame(maxWidth: .infinity)
      }
      .background(catbirdTheme.surface(.grouped))
      .navigationTitle("Invite Friends")
      .modifier(InviteFriendsInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") {
            dismiss()
          }
        }
      }
      .sheet(isPresented: $showScanner) {
        InviteScannerView(onScannedProfile: { handleOrDID in
          openScannedProfile(handleOrDID)
        })
      }
      .task(id: inviteURL.absoluteString) {
        loadSavedTheme()
        qrImage = InviteURLHelper.generateQRCode(from: inviteURL.absoluteString, size: 220)
        await preloadAvatar()
        refreshRenderedPass()
      }
      .onChange(of: selectedTheme) { _, _ in
        refreshRenderedPass()
      }
    }
    .catbirdSheetChrome(usesGroupedBackground: true)
  }

  // MARK: - Actions Section

  private var actionButtons: some View {
    VStack(spacing: Space.md) {
      sharePassButton

      HStack(spacing: Space.md) {
        Button {
          handleCopyLink()
        } label: {
          HStack(spacing: Space.xs) {
            Image(systemName: copiedToClipboard ? "checkmark" : "doc.on.doc")
            Text(copiedToClipboard ? "Copied" : "Copy Link")
          }
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))

        Button {
          showScanner = true
        } label: {
          HStack(spacing: Space.xs) {
            Image(systemName: "qrcode.viewfinder")
            Text("Scan QR Code")
          }
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
      }
    }
  }

  @ViewBuilder
  private var sharePassButton: some View {
    let shareSubject = Text(
      "Connect with me on Bluesky",
      comment: "Subject line when sharing a Bluesky profile invite pass."
    )
    let shareMessage = Text(
      "Find me on Bluesky @\(currentHandle): \(inviteURL.absoluteString)",
      comment: "Share message when inviting friends. First placeholder is handle, second is profile URL."
    )

    if let renderedPassImage {
      ShareLink(
        item: Image(platformImage: renderedPassImage),
        subject: shareSubject,
        message: shareMessage,
        preview: SharePreview(currentDisplayName, image: Image(platformImage: renderedPassImage))
      ) {
        HStack(spacing: Space.sm) {
          Image(systemName: "square.and.arrow.up")
          Text("Share Pass")
        }
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    } else {
      ShareLink(
        item: inviteURL,
        subject: shareSubject,
        message: shareMessage
      ) {
        HStack(spacing: Space.sm) {
          Image(systemName: "square.and.arrow.up")
          Text("Share Pass")
        }
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    }
  }
}

// MARK: - Helpers

extension InviteFriendsView {
  /// Closes Invite Friends so the scanned profile isn't hidden behind this sheet.
  private func openScannedProfile(_ handleOrDID: String) {
    dismiss()
    if let onOpenProfile {
      onOpenProfile(handleOrDID)
    } else {
      sceneContext.navigationManager.navigate(to: .profile(handleOrDID))
    }
  }

  private func stepTheme(by delta: Int) {
    let nextTheme = selectedTheme.stepping(by: delta)
    PlatformHaptics.selection()
    Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
      selectedTheme = nextTheme
      saveTheme(nextTheme)
    }
  }

  private func handleCopyLink() {
    #if os(iOS)
      UIPasteboard.general.string = inviteURL.absoluteString
    #elseif os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(inviteURL.absoluteString, forType: .string)
    #endif
    PlatformHaptics.light()
    copiedToClipboard = true

    Task { @MainActor in
      try? await Task.sleep(for: .seconds(2))
      copiedToClipboard = false
    }
  }

  private func loadSavedTheme() {
    if let savedName = UserDefaults.standard.string(forKey: storageKey),
      let theme = InviteTheme(rawValue: savedName)
    {
      selectedTheme = theme
    }
  }

  private func saveTheme(_ theme: InviteTheme) {
    UserDefaults.standard.set(theme.rawValue, forKey: storageKey)
  }

  /// Preloads the current user's avatar off the body path for `ImageRenderer` export,
  /// honoring `moderationPolicy.concealsAvatar` so moderated avatars remain concealed.
  private func preloadAvatar() async {
    let labels = appState.currentUserProfile?.labels
    guard !moderationPolicy.concealsAvatar(did: appState.userDID, labels: labels) else {
      preloadedAvatar = nil
      return
    }
    guard let url = currentAvatarURL, url.scheme != nil else {
      preloadedAvatar = nil
      return
    }
    preloadedAvatar = try? await ImageLoadingManager.shared.pipeline.image(for: url)
  }

  @MainActor
  private func refreshRenderedPass() {
    renderedPassImage = CatbirdQRPassRenderer.renderPassImage(
      CatbirdQRPassExportRequest(
        title: currentDisplayName,
        subtitle: "@\(currentHandle)",
        footerText: footerDisplayText,
        theme: selectedTheme,
        qrImage: qrImage,
        preloadedAvatar: preloadedAvatar,
        displayScale: displayScale,
        fontManager: fontManager,
        moderationPolicy: moderationPolicy
      )
    )
  }
}

private struct InviteFriendsInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
