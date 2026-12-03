import SwiftUI

/// A small progress mark that appears only when loading takes longer than `delay`, so a chat
/// that opens quickly never flashes a spinner.
struct ChatDelayedProgress: View {
  var delay: Duration = .milliseconds(300)
  @State private var isVisible = false

  var body: some View {
    ZStack {
      if isVisible {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel(Text("Loading", comment: "Accessibility label for the progress mark shown while a chat opens"))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task {
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      isVisible = true
    }
  }
}
