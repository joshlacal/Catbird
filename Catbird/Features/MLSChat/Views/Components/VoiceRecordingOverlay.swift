import SwiftUI

struct VoiceRecordingOverlay: View {
  let duration: TimeInterval
  let onCancel: () -> Void
  let onSend: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var theme
  @State private var pulseScale: CGFloat = 1.0

  var body: some View {
    HStack(spacing: Space.lg) {
      // Cancel button
      CatbirdIconButton(
        systemImage: "xmark",
        label: "Cancel recording",
        size: .sm,
        style: .muted,
        action: onCancel
      )

      // Recording indicator + duration
      HStack(spacing: Space.sm) {
        Circle()
          .fill(theme.semantic(.danger))
          .frame(width: 10, height: 10)
          .scaleEffect(reduceMotion ? 1.0 : pulseScale)
          .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true),
            value: pulseScale
          )

        Text(formattedDuration)
          .appFont(AppTextRole.body).monospacedDigit()
          .foregroundStyle(.primary)
      }

      Spacer()

      // Send button
      CatbirdIconButton(
        systemImage: "arrow.up",
        label: "Send voice message",
        size: .sm,
        style: .primary,
        action: onSend
      )
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.xs)
    .background(
      Radius.capsule
        .fill(theme.semantic(.danger).opacity(0.08))
        .overlay(
          Radius.capsule
            .stroke(theme.semantic(.danger).opacity(0.3), lineWidth: 1)
        )
    )
    .onAppear {
      if !self.reduceMotion {
        self.pulseScale = 1.3
      }
    }
  }

  private var formattedDuration: String {
    Duration.seconds(max(0, Int(duration))).formatted(.time(pattern: .minuteSecond))
  }
}

#Preview {
  VStack {
    Spacer()
    VoiceRecordingOverlay(
      duration: 12.5,
      onCancel: {},
      onSend: {}
    )
    .padding()
  }
}
