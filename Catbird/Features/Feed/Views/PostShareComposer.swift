import SwiftUI

/// An optional message and Send, shown once one or more chats are picked.
struct PostShareComposer: View {
  @Bindable var model: PostShareModel
  let targets: [PostShareTarget]

  @Environment(\.catbirdTheme) private var theme

  private var allEncrypted: Bool {
    !targets.isEmpty && targets.allSatisfy(\.isEncrypted)
  }

  private var hasMixedPrivacy: Bool {
    targets.contains(where: \.isEncrypted) && targets.contains { !$0.isEncrypted }
  }

  private var prompt: String {
    if targets.count == 1, let target = targets.first {
      return String(
        localized: "Message \(target.title)",
        comment: "Share sheet: optional message sent with a post (%@ = person or group name)")
    }
    return String(
      localized: "Message \(targets.count) chats",
      comment: "Share sheet: optional message sent with a post to multiple chats (%lld = number of chats)")
  }

  private var sendAccessibilityLabel: Text {
    if targets.count == 1, let target = targets.first {
      return Text(
        "Send to \(target.accessibilityLabel)",
        comment: "VoiceOver label for Send in the share sheet (%@ = person or group name)")
    }
    return Text(
      "Send to \(targets.count) chats",
      comment: "VoiceOver label for Send in the share sheet (%lld = number of chats)")
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      if let message = model.inlineErrorMessage {
        Label {
          Text(verbatim: message)
            .foregroundStyle(theme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: CatbirdTone.danger.systemImage)
            .foregroundStyle(CatbirdTone.danger.color(in: theme))
        }
        .appFont(AppTextRole.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.sm)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("postShareError")
      }
      if hasMixedPrivacy {
        Label {
          Text(
            "Includes encrypted and Bluesky chats",
            comment: "Share sheet: privacy note when both encrypted and standard Bluesky chats are selected"
          )
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "lock.open")
            .foregroundStyle(theme.text(.secondary))
        }
        .appFont(AppTextRole.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.sm)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("postShareMixedPrivacy")
      }
      if targets.count > 1 {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.xs) {
            ForEach(targets) { target in
              PostShareSelectedChip(target: target, isDisabled: model.isSending) {
                model.toggle(target)
              }
            }
          }
        }
        .accessibilityIdentifier("postShareSelectedStrip")
      }
      HStack(alignment: .top, spacing: Space.sm) {
        CatbirdTextField(
          text: $model.note,
          prompt: prompt,
          leadingSystemImage: allEncrypted ? "lock.fill" : nil,
          validationError: lengthError,
          isDisabled: model.isSending,
          shape: .capsule,
          submitLabel: .send,
          onSubmit: { model.send() }
        )
        .accessibilityIdentifier("postShareNote")
        CatbirdIconButton(
          systemImage: "arrow.up",
          label: sendAccessibilityLabel,
          size: .lg,
          style: .primary,
          isLoading: model.isSending
        ) {
          model.send()
        }
        .disabled(!model.canSend)
        .overlay(alignment: .topTrailing) {
          if targets.count > 1, !model.isSending {
            Text(verbatim: "\(targets.count)")
              .appFont(AppTextRole.caption2.weight(.bold))
              .foregroundStyle(theme.onAccent)
              .padding(.horizontal, Space.xs)
              .frame(minWidth: Space.xl, minHeight: Space.xl)
              .background(theme.accentChrome, in: .capsule)
              .overlay {
                Capsule().strokeBorder(theme.surface(.canvas), lineWidth: Space.hairline)
              }
              .offset(x: Space.xs, y: -Space.xs)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
          }
        }
        .accessibilityIdentifier("postShareSend")
      }
    }
  }

  private var lengthError: String? {
    guard model.excessCharacters > 0 else { return nil }
    return String(
      localized: "Too long by \(model.excessCharacters)",
      comment: "Share sheet: the message is over the length limit (%lld = characters over)")
  }
}

private struct PostShareSelectedChip: View {
  let target: PostShareTarget
  let isDisabled: Bool
  let remove: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: remove) {
      HStack(spacing: Space.xs) {
        if target.isEncrypted {
          Image(systemName: "lock.fill")
            .catbirdSymbol(.inline, weight: .semibold)
            .accessibilityHidden(true)
        }
        Text(verbatim: target.title)
          .lineLimit(1)
        Image(systemName: "xmark")
          .catbirdSymbol(.inline, weight: .semibold)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)
      }
    }
    .buttonStyle(.catbird(.muted, size: .sm))
    .disabled(isDisabled)
    .accessibilityLabel(
      Text(
        "Remove \(target.accessibilityLabel)",
        comment: "VoiceOver label for removing a selected chat in the share sheet (%@ = chat name)")
    )
    .accessibilityIdentifier("postShareSelectedChip")
  }
}
