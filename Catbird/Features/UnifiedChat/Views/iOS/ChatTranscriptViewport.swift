import SwiftUI

private struct ChatTranscriptTopInsetKey: EnvironmentKey {
  static let defaultValue: CGFloat = 0
}

private struct ChatTranscriptBottomInsetKey: EnvironmentKey {
  static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
  /// Extra top clearance below the navigation bar safe area reserved for
  /// hanging header chrome (such as `ChatConversationHeader`'s name capsule).
  var chatTranscriptTopInset: CGFloat {
    get { self[ChatTranscriptTopInsetKey.self] }
    set { self[ChatTranscriptTopInsetKey.self] = newValue }
  }

  var chatTranscriptBottomInset: CGFloat {
    get { self[ChatTranscriptBottomInsetKey.self] }
    set { self[ChatTranscriptBottomInsetKey.self] = newValue }
  }
}

/// SwiftUI positions the footer above the keyboard and measures its height for
/// the collection's bottom inset while messages scroll behind the glass.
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
      }
  }
}

extension View {
  func chatTranscriptViewport<Footer: View>(@ViewBuilder footer: () -> Footer) -> some View {
    modifier(ChatTranscriptViewport(footer: footer()))
  }
}
