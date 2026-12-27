#if os(iOS)
  import SwiftUI

  @testable import Catbird

  // Only the integration harness uses SwiftUI overlays to exercise the collection's
  // measured insets. Production chat controllers lay out their own UIKit chrome.
  private struct ChatTranscriptViewport<Footer: View>: ViewModifier {
    let footer: Footer
    @State private var footerHeight: CGFloat = 0

    func body(content: Content) -> some View {
      content
        .environment(\.chatTranscriptBottomInset, footerHeight)
        .overlay(alignment: .bottom) {
          VStack(spacing: 0) { footer }
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: { height in
              footerHeight = max(0, height)
            }
        }
    }
  }

  /// Layers top status banners above a chat transcript while reserving their
  /// measured height in the transcript's top content inset so the first messages
  /// and date headers sit cleanly below the banner instead of behind it.
  private struct ChatTranscriptTopBanner<Banner: View>: ViewModifier {
    let banner: Banner
    @State private var bannerHeight: CGFloat = 0

    func body(content: Content) -> some View {
      content
        .environment(\.chatTranscriptTopBannerInset, bannerHeight)
        .overlay(alignment: .top) {
          VStack(spacing: 0) { banner }
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: { height in
              bannerHeight = max(0, height)
            }
        }
    }
  }

  extension View {
    func chatTranscriptViewport<Footer: View>(@ViewBuilder footer: () -> Footer) -> some View {
      modifier(ChatTranscriptViewport(footer: footer()))
    }

    func chatTranscriptTopBanner<Banner: View>(@ViewBuilder banner: () -> Banner) -> some View {
      modifier(ChatTranscriptTopBanner(banner: banner()))
    }
  }
#endif
