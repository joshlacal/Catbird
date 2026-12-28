#if os(macOS)
  import AppKit
#endif
import CoreImage
import CoreImage.CIFilterBuiltins
import Nuke
import OSLog
import Petrel
import SwiftUI

/// Six atmospheric sky themes for the QR pass card.
public enum InviteTheme: String, CaseIterable, Identifiable, Sendable {
  case dawn = "Dawn"
  case sunlight = "Sunlight"
  case day = "Day"
  case dusk = "Dusk"
  case twilight = "Twilight"
  case night = "Night"

  public var id: String { rawValue }

  public var displayName: LocalizedStringResource {
    switch self {
    case .dawn:
      return LocalizedStringResource("Dawn", comment: "Name of the Dawn color theme for the QR invite card.")
    case .sunlight:
      return LocalizedStringResource("Sunlight", comment: "Name of the Sunlight color theme for the QR invite card.")
    case .day:
      return LocalizedStringResource("Day", comment: "Name of the Day color theme for the QR invite card.")
    case .dusk:
      return LocalizedStringResource("Dusk", comment: "Name of the Dusk color theme for the QR invite card.")
    case .twilight:
      return LocalizedStringResource("Twilight", comment: "Name of the Twilight color theme for the QR invite card.")
    case .night:
      return LocalizedStringResource("Night", comment: "Name of the Night color theme for the QR invite card.")
    }
  }

  var palette: CatbirdInvitePalette.Entry {
    switch self {
    case .dawn: return CatbirdInvitePalette.dawn
    case .sunlight: return CatbirdInvitePalette.sunlight
    case .day: return CatbirdInvitePalette.day
    case .dusk: return CatbirdInvitePalette.dusk
    case .twilight: return CatbirdInvitePalette.twilight
    case .night: return CatbirdInvitePalette.night
    }
  }

  public var gradientColors: [Color] {
    palette.gradientColors
  }

  public var isDark: Bool {
    palette.isDark
  }

  public var foregroundColor: Color {
    palette.inkPrimary
  }

  public var secondaryForegroundColor: Color {
    palette.inkSecondary
  }

  public var qrBackgroundColor: Color {
    palette.qrBackground
  }

  public var qrForegroundColor: Color {
    palette.qrForeground
  }

  public var borderColor: Color {
    palette.border
  }

  /// Cycles through the six sky themes in either direction with wrap-around.
  public func stepping(by delta: Int) -> InviteTheme {
    let all = Self.allCases
    guard let current = all.firstIndex(of: self), !all.isEmpty else { return self }
    let next = (current + delta % all.count + all.count) % all.count
    return all[next]
  }
}

/// Helper for generating canonical invite URLs, rendering QR codes, and decoding QR payloads.
public enum InviteURLHelper {
  public static func canonicalInviteURL(for handle: String) -> URL? {
    let clean = handle.trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    guard !clean.isEmpty else { return nil }
    return URL(string: "https://bsky.app/profile/\(clean)")
  }

  public static func displayURLText(for url: URL) -> String {
    let raw = url.absoluteString
    if raw.hasPrefix("https://") {
      return String(raw.dropFirst("https://".count))
    }
    if raw.hasPrefix("http://") {
      return String(raw.dropFirst("http://".count))
    }
    return raw
  }

  public static func parseProfilePayload(_ payload: String) -> String? {
    let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let urlString: String
    if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
      urlString = "https://\(trimmed)"
    } else {
      urlString = trimmed
    }

    guard let url = URL(string: urlString),
      let host = url.host?.lowercased(),
      host == "bsky.app" || host == "www.bsky.app"
    else {
      return nil
    }

    let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
    guard components.count >= 2, components[0].lowercased() == "profile" else {
      return nil
    }

    let handleOrDID = components[1].trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    guard !handleOrDID.isEmpty else { return nil }
    return handleOrDID
  }

  public static func generateQRCode(from string: String, size: CGFloat = 200) -> PlatformImage? {
    guard let data = string.data(using: .utf8) else { return nil }
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(data, forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")

    guard let outputImage = filter.outputImage else { return nil }

    let scaleX = size / outputImage.extent.size.width
    let scaleY = size / outputImage.extent.size.height
    let transformedImage = outputImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

    let context = CIContext(options: nil)
    guard let cgImage = context.createCGImage(transformedImage, from: transformedImage.extent) else {
      return nil
    }
    #if os(iOS)
      return UIImage(cgImage: cgImage)
    #elseif os(macOS)
      return NSImage(cgImage: cgImage, size: CGSize(width: size, height: size))
    #endif
  }

  /// Decodes the first QR code payload embedded in raw image data (e.g. from PhotosPicker).
  public static func decodeQRCode(from imageData: Data) -> String? {
    guard let ciImage = CIImage(data: imageData) else { return nil }
    let detector = CIDetector(
      ofType: CIDetectorTypeQRCode,
      context: nil,
      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
    )
    let features = detector?.features(in: ciImage) ?? []
    for case let qrFeature as CIQRCodeFeature in features {
      if let payload = qrFeature.messageString, !payload.isEmpty {
        return payload
      }
    }
    return nil
  }
}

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
      comment: "Share message when inviting friends to Bluesky. First placeholder is the user's handle, second is the profile URL."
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

  // MARK: - Helpers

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
