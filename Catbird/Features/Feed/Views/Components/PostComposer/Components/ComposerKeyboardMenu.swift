//
//  ComposerKeyboardMenu.swift
//  Catbird
//
//  The post composer's paperclip button for the attachment menu drawn over the keyboard
//  (`KeyboardMenu`). The Mac keeps the quick media buttons and the system menu.
//

#if os(iOS)
import SwiftUI

/// The composer's paperclip button. Opens the glass menu over the keyboard.
struct ComposerKeyboardMenuButton: View {
  let sections: [KeyboardMenuSection]

  @State private var menu = KeyboardMenuController()
  @State private var isOpen = false

    @Environment(\.catbirdTheme) private var theme
    @Environment(\.fontManager) private var fontManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var buttonSize: CatbirdButtonSize {
      dynamicTypeSize.isAccessibilitySize ? .md : .lg
    }

    private static var glyphName: String { "paperclip" }

    var body: some View {
      Button(action: toggle) {
        CatbirdIconCircleLabel(systemImage: Self.glyphName, kind: .glass, size: buttonSize)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Circle())
      }
    .buttonStyle(.plain)
    // The button becomes the panel: it steps aside while the panel is open.
    .opacity(isOpen ? 0 : 1)
    .catbirdAnimation(Motion.instant, value: isOpen)
    .background { KeyboardOverlayAnchorReader(anchor: menu.anchor) }
    .accessibilityLabel(
      Text(
        "Attachments and Post Settings",
        comment: "Accessibility label to open composer attachments and post settings menu"
      )
    )
    .accessibilityAddTraits(isOpen ? .isSelected : [])
    .accessibilityIdentifier("composer-attachments-menu")
    .onDisappear { menu.tearDown() }
  }

  private func toggle() {
    menu.toggle(
      sections: sections,
        glyph: Image(systemName: Self.glyphName)
          .appFont(size: buttonSize.iconGlyphSize, weight: .semibold, relativeTo: .body)
        .foregroundStyle(theme.text(.primary)),
      theme: theme,
      fontManager: fontManager,
      accessibilityIdentifier: "composer-keyboard-menu",
      onOpenChange: { isOpen = $0 }
    )
  }
}
#endif
