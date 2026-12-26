#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  /// The system share sheet for a post's link.
  struct NativePostShareSheet: UIViewControllerRepresentable {
    let post: AppBskyFeedDefs.PostView

    func makeUIViewController(context: Context) -> UIActivityViewController {
      UIActivityViewController(
        activityItems: [PostSharePolicy.publicLink(for: post)].compactMap(\.self), applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
  }
#endif
