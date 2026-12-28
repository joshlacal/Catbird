//
//  StarterPackQRCodeCard.swift
//  Catbird
//
//  Created for Bluesky social app parity (WS-H / G58).
//

import Nuke
import Petrel
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

public struct StarterPackQRCodeCard: View {
  let starterPack: AppBskyGraphDefs.StarterPackView
  let shareURL: URL

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.displayScale) private var displayScale
  @Environment(\.fontManager) private var fontManager
  @Environment(\.moderationPolicy) private var moderationPolicy

  @State private var selectedTheme: InviteTheme = .day
  @State private var qrImage: PlatformImage?
  @State private var renderedCardImage: PlatformImage?
  @State private var creatorAvatar: PlatformImage?
  @State private var copiedLink: Bool = false

  public init(starterPack: AppBskyGraphDefs.StarterPackView, shareURL: URL) {
    self.starterPack = starterPack
    self.shareURL = shareURL
  }

  private var packName: String {
    if let starterpack = starterPack.record.decoded(AppBskyGraphStarterpack.self) {
      return starterpack.name
    }
    return String(
      localized: "Starter Pack",
      comment: "Fallback title when a starter pack has no custom name."
    )
  }

  private var creatorSubtitle: String {
    String(
      localized: "Starter pack by @\(starterPack.creator.handle.description)",
      comment: "Creator attribution on starter pack QR code card. Placeholder is the creator handle."
    )
  }

  private var creatorAvatarURL: URL? {
    guard let raw = starterPack.creator.avatar?.uriString() else { return nil }
    return URL(string: raw)
  }

  private var footerDisplayText: String {
    InviteURLHelper.displayURLText(for: shareURL)
  }

  public var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xl) {
          VStack(spacing: Space.md) {
            CatbirdQRPassCard(
              title: packName,
              subtitle: creatorSubtitle,
              footerText: footerDisplayText,
              theme: selectedTheme,
              qrImage: qrImage,
              avatarURL: creatorAvatarURL,
              avatarDID: starterPack.creator.did.didString(),
              avatarLabels: starterPack.creator.labels,
              footerCopied: copiedLink,
              onSwipeStep: { step in
                stepTheme(by: step)
              },
              onTapFooter: {
                copyLink()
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
        .padding(.top, Space.xl)
        .frame(maxWidth: .infinity)
      }
      .background(catbirdTheme.surface(.grouped))
      .navigationTitle("QR Code")
      .modifier(StarterPackQRInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") {
            dismiss()
          }
        }
      }
      .task(id: shareURL.absoluteString) {
        qrImage = InviteURLHelper.generateQRCode(from: shareURL.absoluteString, size: 220)
        await loadCreatorAvatar()
        refreshRenderedCard()
      }
      .onChange(of: selectedTheme) { _, _ in
        refreshRenderedCard()
      }
    }
    .catbirdSheetChrome(usesGroupedBackground: true)
  }

  // MARK: - Actions

  private var actionButtons: some View {
    VStack(spacing: Space.md) {
      sharePassButton

      Button {
        copyLink()
      } label: {
        HStack(spacing: Space.sm) {
          Image(systemName: copiedLink ? "checkmark" : "doc.on.doc")
          Text(copiedLink ? "Link Copied" : "Copy Link")
        }
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
    }
  }

  @ViewBuilder
  private var sharePassButton: some View {
    let shareMessage = Text(
      "\(packName) — \(shareURL.absoluteString)",
      comment: "Share message for Starter Pack QR pass. First placeholder is name, second is URL."
    )

    if let cardImage = renderedCardImage {
      ShareLink(
        item: Image(platformImage: cardImage),
        subject: Text(packName),
        message: shareMessage,
        preview: SharePreview(packName, image: Image(platformImage: cardImage))
      ) {
        HStack(spacing: Space.sm) {
          Image(systemName: "square.and.arrow.up")
          Text("Share Pass")
        }
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    } else {
      ShareLink(
        item: shareURL,
        subject: Text(packName),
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

  private func stepTheme(by delta: Int) {
    let nextTheme = selectedTheme.stepping(by: delta)
    PlatformHaptics.selection()
    Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
      selectedTheme = nextTheme
    }
  }

  private func copyLink() {
    #if os(iOS)
      UIPasteboard.general.string = shareURL.absoluteString
    #elseif os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(shareURL.absoluteString, forType: .string)
    #endif
    PlatformHaptics.light()
    copiedLink = true

    Task { @MainActor in
      try? await Task.sleep(for: .seconds(2))
      copiedLink = false
    }
  }

  /// Preloads the creator's avatar for the exported pass. An avatar the
  /// moderation policy conceals is not downloaded; the pass keeps the placeholder.
  private func loadCreatorAvatar() async {
    let creator = starterPack.creator
    guard !moderationPolicy.concealsAvatar(did: creator.did.didString(), labels: creator.labels) else {
      creatorAvatar = nil
      return
    }
    guard let url = creatorAvatarURL, url.scheme != nil else {
      creatorAvatar = nil
      return
    }
    creatorAvatar = try? await ImageLoadingManager.shared.pipeline.image(for: url)
  }

  @MainActor
  private func refreshRenderedCard() {
    renderedCardImage = CatbirdQRPassRenderer.renderPassImage(
      CatbirdQRPassExportRequest(
        title: packName,
        subtitle: creatorSubtitle,
        footerText: footerDisplayText,
        theme: selectedTheme,
        qrImage: qrImage,
        preloadedAvatar: creatorAvatar,
        displayScale: displayScale,
        fontManager: fontManager,
        moderationPolicy: moderationPolicy
      )
    )
  }
}

private struct StarterPackQRInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
