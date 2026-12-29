//
//  CleanedTrackingLinkChipBar.swift
//  Catbird
//
//  Non-blocking dismissible chip shown above the composer keyboard toolbar when
//  tracking query parameters were stripped from a pasted URL.
//

import SwiftUI

struct CleanedTrackingLinkChipBar: View {
  let undoState: CleanedTrackingLinkUndoState
  let onUndo: () -> Void
  let onDismiss: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var chipTitle: Text {
    if undoState.cleanedURLCount > 1 {
      return Text(
        "Cleaned tracking links · Undo",
        comment: "Composer chip offering to undo tracking parameter removal on multiple pasted links"
      )
    }
    return Text(
      "Cleaned tracking link · Undo",
      comment: "Composer chip offering to undo tracking parameter removal on a pasted link"
    )
  }

  var body: some View {
    HStack(spacing: Space.sm) {
      CatbirdChip(
        title: chipTitle,
        systemImage: "arrow.uturn.backward",
        hue: .pond,
        size: .md,
        action: onUndo
      )
      .accessibilityIdentifier("composer.cleanedTrackingLink.undo")
      .accessibilityHint(
        Text(
          "Restores the original pasted link with its query parameters.",
          comment: "Accessibility hint for the cleaned tracking link undo chip"
        )
      )

      Spacer(minLength: Space.xs)

      CatbirdIconButton(
        systemImage: "xmark",
        label: Text(
          "Dismiss cleaned link notice",
          comment: "Accessibility label for dismissing the cleaned tracking link undo chip"
        ),
        size: .md,
        style: .quiet,
        action: onDismiss
      )
      .accessibilityIdentifier("composer.cleanedTrackingLink.dismiss")
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.top, Space.xs)
    .background(theme.surface(.canvas))
    .accessibilityElement(children: .contain)
  }
}
