//
//  DockedThreadPillView.swift
//  Catbird
//
//  Single-slot ephemeral docked thread pill rendered inside the `FAB` floating container.
//

import SwiftUI

extension FAB {
  /// Whether the single ephemeral docked thread pill is currently visible alongside the compose control.
  var showsDockedThreadPill: Bool {
    guard let dockedThreadTitle, !dockedThreadTitle.isEmpty else { return false }
    return restoreDockedThreadAction != nil
  }

  /// Whether both a minimized composer draft and a docked thread pill are active simultaneously.
  var coexistsWithMinimizedDraft: Bool {
    hasMinimizedComposer && showsDockedThreadPill
  }

  @ViewBuilder
  var dockedThreadPillIfVisible: some View {
    if let title = dockedThreadTitle,
      !title.isEmpty,
      let restoreAction = restoreDockedThreadAction
    {
      DockedThreadPillView(
        title: title,
        onRestore: {
          Self.triggerTapHaptic()
          restoreAction()
        },
        onDismiss: dismissDockedThreadAction.map { dismiss in
          {
            Self.triggerTapHaptic()
            dismiss()
          }
        }
      )
    }
  }
}

/// Ephemeral single-slot pill rendered inside the `FAB` container to restore or dismiss
/// a docked thread without introducing a competing floating bar.
struct DockedThreadPillView: View {
  let title: String
  let onRestore: () -> Void
  let onDismiss: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: 0) {
      Button(action: onRestore) {
        HStack(spacing: Space.xs) {
          Image(systemName: "bubble.left.and.text.bubble.right")
            .appFont(AppTextRole.footnote.weight(.semibold))
            .foregroundStyle(theme.accentText)
            .accessibilityHidden(true)

          Text(title)
            .appFont(AppTextRole.footnote.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .padding(.leading, Space.md)
        .padding(.trailing, onDismiss == nil ? Space.md : Space.xs)
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(title)
      .accessibilityHint(
        Text(
          "Returns to your docked thread at the exact scroll position",
          comment: "Accessibility hint for restoring a docked thread from the floating pill."
        )
      )
      .accessibilityIdentifier("dockedThread.restore")

      if let onDismiss {
        Button(action: onDismiss) {
          Image(systemName: "xmark")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.secondary))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          String(
            localized: "Dismiss docked thread",
            comment: "Accessibility label for closing the floating docked thread pill."
          )
        )
        .accessibilityIdentifier("dockedThread.dismiss")
      }
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .catbirdGlass(.regular, in: Radius.capsule, interactive: true, tinted: false)
    .catbirdElevation(.floating)
  }
}
