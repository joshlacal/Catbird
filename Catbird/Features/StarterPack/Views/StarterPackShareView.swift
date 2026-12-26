//
//  StarterPackShareView.swift
//  Catbird
//
//  Created for Bluesky social app parity (WS-H / G58).
//

import Petrel
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

/// Ways to pass a starter pack on: the system's share sheet, its link, or a QR code.
public struct StarterPackShareView: View {
  let starterPack: AppBskyGraphDefs.StarterPackView

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dismiss) private var dismiss
  @State private var showingQRCode = false
  @State private var copiedLink = false

  public init(starterPack: AppBskyGraphDefs.StarterPackView) {
    self.starterPack = starterPack
  }

  /// Canonical share URL: https://bsky.app/start/<creator-handle>/<rkey>
  public var canonicalShareURL: URL {
    let handle = starterPack.creator.handle
    let rkey = starterPack.uri.recordKey ?? "default"
    return URL(string: "https://bsky.app/start/\(handle)/\(rkey)")!
  }

  public var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xl) {
          // The same card people see when the pack is shared in a post.
          CollectionEmbedCard(item: .starterPack(sharedPack))
          actions
        }
        .padding(Space.lg)
      }
      .navigationTitle("Share Starter Pack")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") {
            dismiss()
          }
        }
      }
      .sheet(isPresented: $showingQRCode) {
        StarterPackQRCodeCard(starterPack: starterPack, shareURL: canonicalShareURL)
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large])
  }

  private var sharedPack: AppBskyGraphDefs.StarterPackViewBasic {
    AppBskyGraphDefs.StarterPackViewBasic(
      uri: starterPack.uri,
      cid: starterPack.cid,
      record: starterPack.record,
      creator: starterPack.creator,
      listItemCount: starterPack.list?.listItemCount,
      labels: starterPack.labels,
      indexedAt: starterPack.indexedAt
    )
  }

  private var actions: some View {
    VStack(spacing: Space.md) {
      ShareLink(item: canonicalShareURL) {
        Label("Share Starter Pack", systemImage: "square.and.arrow.up")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

      Button(action: copyLink) {
        Label {
          Text(copiedLink ? "Link Copied!" : "Copy Link")
        } icon: {
          Image(systemName: copiedLink ? "checkmark" : "doc.on.doc")
        }
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))

      Button {
        showingQRCode = true
      } label: {
        Label("Show QR Code", systemImage: "qrcode")
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
    }
  }

  private func copyLink() {
    #if os(iOS)
      UIPasteboard.general.string = canonicalShareURL.absoluteString
    #elseif os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(canonicalShareURL.absoluteString, forType: .string)
    #endif

    Motion.withAnimation(MotionIntent.instant, reduceMotion: reduceMotion) { copiedLink = true }
    Task {
      try? await Task.sleep(for: .seconds(2))
      Motion.withAnimation(MotionIntent.instant, reduceMotion: reduceMotion) { copiedLink = false }
    }
  }
}
