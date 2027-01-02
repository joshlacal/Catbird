//
//  ChatConversationHeader.swift
//  Catbird
//
//  Messages-style navigation bar title for a conversation: a large avatar
//  that hangs below the bar, with the conversation name in a small Liquid
//  Glass capsule overlapping its bottom edge. Tapping it opens the
//  conversation's details.
//

import SwiftUI

enum ChatConversationHeaderMetrics {
  /// Diameter of the avatar centered in the navigation bar.
  static let avatarSize: CGFloat = AvatarSize.lg
  /// Widest the name capsule grows before the name truncates.
  static let titleMaxWidth: CGFloat = 220
  /// How far the name capsule hangs below the navigation bar, and the extra
  /// top clearance reserved below the safe area for the transcript.
  static let overhang: CGFloat = Space.xxl
}

struct ChatConversationHeader<Avatar: View>: View {
  let title: String
  /// Shows a lock in the capsule for end-to-end encrypted chats.
  var isEncrypted: Bool = false
  /// Shows a megaphone badge for workspace channels with restricted `postPolicy` (`adminsOnly`/`moderatorsAndAdmins`).
  var showsMegaphoneBadge: Bool = false
  var onTap: (() -> Void)?
  @ViewBuilder var avatar: () -> Avatar

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    ZStack(alignment: .bottom) {
      avatar()
        .frame(width: ChatConversationHeaderMetrics.avatarSize, height: ChatConversationHeaderMetrics.avatarSize)
        .clipShape(Circle())
        .catbirdElevation(.raised)
        .offset(y: Space.xs)

      titleCapsule
        .offset(y: Space.lg)
    }
    .contentShape(Rectangle())
    .onTapGesture { onTap?() }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(onTap == nil ? [.isHeader] : [.isHeader, .isButton])
    .accessibilityAction { onTap?() }
    .accessibilityIdentifier(isEncrypted ? "chat.header.encrypted" : "chat.header")
  }

  private var titleCapsule: some View {
    HStack(spacing: Space.xs) {
      Text(title)
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.primary))
        .lineLimit(1)
      if showsMegaphoneBadge {
        Image(systemName: "megaphone.fill")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(catbirdTheme.accentText)
          .accessibilityIdentifier("chat.header.megaphone")
      }
      if isEncrypted {
        Image(systemName: "lock.fill")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(catbirdTheme.semantic(.encryptionShield))
      }
    }
    .padding(.horizontal, Space.sm)
    .padding(.vertical, Space.xs)
    .frame(maxWidth: ChatConversationHeaderMetrics.titleMaxWidth)
    .catbirdGlass(.regular, in: Capsule(), interactive: onTap != nil)
    // Keep the capsule at its natural width; the principal slot would
    // otherwise squeeze it to the avatar's width and truncate the name.
    .fixedSize()
  }

  private var accessibilityLabel: Text {
    if isEncrypted {
      Text(
        "\(title), encrypted chat",
        comment: "Accessibility label for encrypted chat header. %@ is the conversation title."
      )
    } else {
      Text(verbatim: title)
    }
  }
}

// MARK: - Overhang tap target

extension View {
  /// Reserves top transcript clearance for `ChatConversationHeader`'s overhanging
  /// name capsule and lets taps on the overhang open conversation details.
  /// UIKit delivers touches to a bar's title view only inside the bar's bounds,
  /// so the capsule, which sits just under the bar, needs a matching target in
  /// the content. Apply it to the conversation content, inside the same
  /// navigation bar.
  func chatConversationHeaderOverhang(isActive: Bool = true, onTap: (() -> Void)?) -> some View {
    modifier(ChatConversationHeaderOverhangModifier(isActive: isActive, onTap: onTap))
  }
}

private struct ChatConversationHeaderOverhangModifier: ViewModifier {
  let isActive: Bool
  let onTap: (() -> Void)?

  func body(content: Content) -> some View {
    content
      .environment(\.chatTranscriptTopInset, isActive ? ChatConversationHeaderMetrics.overhang : 0)
      .overlay(alignment: .top) {
        if isActive, let onTap {
          Color.clear
            .frame(
              width: ChatConversationHeaderMetrics.titleMaxWidth,
              height: ChatConversationHeaderMetrics.overhang
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            // VoiceOver reaches the header itself, which carries the action.
            .accessibilityHidden(true)
        }
      }
  }
}
