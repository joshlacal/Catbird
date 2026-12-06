import AVKit
import SwiftUI

struct StreamplaceVideoPlayerView: View {
  let video: StreamplaceService.VideoRecord
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var catbirdTheme
  @State private var player: AVPlayer?

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Space.md) {
        CatbirdIconButton(
          systemImage: "xmark",
          label: Text("Close Video", comment: "Accessibility label for closing the Streamplace fullscreen video player"),
          size: .md,
          style: .glass
        ) {
          dismiss()
        }
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("streamplace.player.close")

        if !video.video.title.isEmpty {
          Text(video.video.title)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.primary))
            .lineLimit(1)
        }

        Spacer(minLength: 0)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.xs)

      AVPlayerViewControllerRepresentable(player: player, onDismiss: { dismiss() })
        .ignoresSafeArea(edges: .bottom)
    }
    .background(catbirdTheme.surface(.canvas).ignoresSafeArea())
    .catbirdForcedDarkTheme()
    .accessibilityAction(.escape) { dismiss() }
    .modifier(StreamplacePlayerPlatformModifier())
    .task {
      let avPlayer = AVPlayer(url: video.hlsURL)
      player = avPlayer
      #if os(iOS)
      try? AVAudioSession.sharedInstance().setCategory(.playback)
      try? AVAudioSession.sharedInstance().setActive(true)
      #endif
      avPlayer.play()
    }
    .onDisappear {
      player?.pause()
      player = nil
    }
  }
}

private struct StreamplacePlayerPlatformModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content
      .statusBar(hidden: true)
      .interactiveDismissDisabled(false)
    #elseif os(macOS)
    content
      .frame(minWidth: 640, minHeight: 420)
    #else
    content
    #endif
  }
}

#if os(iOS)
private struct AVPlayerViewControllerRepresentable: UIViewControllerRepresentable {
  let player: AVPlayer?
  let onDismiss: () -> Void

  func makeUIViewController(context: Context) -> AVPlayerViewController {
    let vc = AVPlayerViewController()
    vc.player = player
    vc.allowsPictureInPicturePlayback = true
    vc.delegate = context.coordinator
    return vc
  }

  func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
    if vc.player !== player {
      vc.player = player
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(onDismiss: onDismiss)
  }

  class Coordinator: NSObject, AVPlayerViewControllerDelegate {
    let onDismiss: () -> Void
    init(onDismiss: @escaping () -> Void) { self.onDismiss = onDismiss }

    func playerViewController(
      _ playerViewController: AVPlayerViewController,
      willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator
    ) {
      coordinator.animate(alongsideTransition: nil) { _ in
        self.onDismiss()
      }
    }
  }
}
#elseif os(macOS)
private struct AVPlayerViewControllerRepresentable: NSViewRepresentable {
  let player: AVPlayer?
  let onDismiss: () -> Void

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.player = player
    return view
  }

  func updateNSView(_ nsView: AVPlayerView, context: Context) {
    if nsView.player !== player {
      nsView.player = player
    }
  }
}
#endif
