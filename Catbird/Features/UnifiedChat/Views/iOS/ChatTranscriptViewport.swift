import SwiftUI

extension EnvironmentValues {
  /// Extra top clearance below the navigation bar safe area reserved for
  /// hanging header chrome (such as `ChatConversationHeader`'s name capsule).
  @Entry var chatTranscriptTopInset: CGFloat = 0

  /// Extra top clearance below the navigation bar safe area reserved for
  /// banners layered above the transcript (removal, recovery, invite, upload).
  @Entry var chatTranscriptTopBannerInset: CGFloat = 0

  @Entry var chatTranscriptBottomInset: CGFloat = 0
}

/// SwiftUI owns navigation and keyboard avoidance. Only the measured footer is
/// reserved by the collection's content inset, so messages scroll behind glass.
private struct ChatTranscriptViewport<Footer: View>: ViewModifier {
  let footer: Footer
  @State private var footerHeight: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .environment(\.chatTranscriptBottomInset, footerHeight)
      .overlay(alignment: .bottom) {
        VStack(spacing: 0) { footer }
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            footerHeight = max(0, height)
          }
          .modifier(TranscriptFooterTabBarClearance())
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
    #if os(iOS)
    content
      .environment(\.chatTranscriptTopBannerInset, bannerHeight)
      .overlay(alignment: .top) {
        VStack(spacing: 0) { banner }
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            bannerHeight = max(0, height)
          }
      }
    #else
    content
      .safeAreaInset(edge: .top, spacing: 0) {
        banner
      }
    #endif
  }
}

private struct TranscriptFooterTabBarClearance: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.restsOnTabBar()
    #else
    content
    #endif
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
