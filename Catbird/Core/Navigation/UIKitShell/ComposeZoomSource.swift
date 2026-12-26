#if os(iOS)
  import SwiftUI
  import UIKit

  /// Marks the floating compose button of a SwiftUI page, so that the composer can grow out of it as it does on Home.
  /// Goes behind the button, in its `background`.
  struct ComposeZoomSource: UIViewRepresentable {
    /// Leads back to the marked button. Two columns can each show one.
    @MainActor
    final class Anchor {
      weak var view: UIView?
    }

    let anchor: Anchor

    func makeUIView(context: Context) -> UIView {
      let view = UIView()
      view.isUserInteractionEnabled = false
      return view
    }

    func updateUIView(_ view: UIView, context: Context) {
      anchor.view = view
    }
  }
#endif
