//
//  ComposerKeyboardMenu.swift
//  Catbird
//
//  The composer's attachment menu as a Liquid Glass panel that covers the top of the
//  keyboard, in the style of the iOS 26 messaging-app attachment menus. Shown in place of
//  the system menu when `ExperimentalSettings.composerKeyboardMenuEnabled` is on.
//

import SwiftUI

// MARK: - Entries

/// One row of the composer's attachment menu.
struct ComposerMenuEntry: Identifiable {
  let id: String
  let title: LocalizedStringResource
  let systemImage: String
  /// Brand palette that colours the row's icon in the glass menu. `nil` is the neutral
  /// ink-on-paper icon.
  var tint: AccentColorOption?
  var detail: String?
  var isDisabled = false
  let action: () -> Void
}

/// How a section draws its row icons in the glass menu.
enum ComposerMenuIconStyle: Sendable {
  /// A coloured glyph inside a ring of the same colour. For rows that change a setting.
  case outlined
  /// A glyph on a disc of solid colour. For rows that add something to the post.
  case filled
}

/// A group of rows separated from the next by a hairline.
struct ComposerMenuSection: Identifiable {
  let id: String
  var title: LocalizedStringResource?
  var iconStyle: ComposerMenuIconStyle = .outlined
  let entries: [ComposerMenuEntry]
}

// MARK: - Button

#if os(iOS)
/// The composer's paperclip button. Opens the glass menu over the keyboard.
struct ComposerKeyboardMenuButton: View {
  let sections: [ComposerMenuSection]

  @State private var anchor = KeyboardOverlayAnchor()
  @State private var presenter = KeyboardOverlayPresenter()
  @State private var isOpen = false

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.fontManager) private var fontManager

  private static var glyphName: String { "paperclip" }

  /// The panel's natural width, matching the system attachment menus.
  private static var panelWidth: CGFloat { 320 }

  var body: some View {
    Button(action: toggle) {
      CatbirdIconCircleLabel(systemImage: Self.glyphName, kind: .glass, size: .lg)
    }
    .buttonStyle(.plain)
    // The button becomes the panel: it steps aside while the panel is open.
    .opacity(isOpen ? 0 : 1)
    .catbirdAnimation(Motion.instant, value: isOpen)
    .background { KeyboardOverlayAnchorReader(anchor: anchor) }
    .accessibilityLabel(
      Text(
        "Attachments and Post Settings",
        comment: "Accessibility label to open composer attachments and post settings menu"
      )
    )
    .accessibilityAddTraits(isOpen ? .isSelected : [])
    .accessibilityIdentifier("composer-attachments-menu")
    .onDisappear { presenter.tearDown() }
  }

  private func toggle() {
    if presenter.isPresented {
      presenter.dismiss()
      return
    }
    let theme = theme
    let fontManager = fontManager
    let sections = sections
    isOpen = true
    presenter.present(
      from: anchor,
      preferredWidth: Self.panelWidth,
      margin: Space.sm,
      environment: { root in
        AnyView(
          root
            .environment(\.catbirdTheme, theme)
            .environment(\.fontManager, fontManager)
        )
      },
      openerGlyph: AnyView(
        Image(systemName: Self.glyphName)
          .appFont(size: CatbirdButtonSize.lg.iconGlyphSize, weight: .semibold, relativeTo: .body)
          .foregroundStyle(theme.text(.primary))
      ),
      panel: { dismiss in
        ComposerKeyboardMenuPanel(sections: sections, dismiss: dismiss)
      },
      onDismiss: { isOpen = false }
    )
    if !presenter.isPresented {
      isOpen = false
    }
  }
}

// MARK: - Panel

/// The glass panel. Scrolls when its rows are taller than the space above the keyboard.
struct ComposerKeyboardMenuPanel: View {
  let sections: [ComposerMenuSection]
  let dismiss: () -> Void

  var body: some View {
    ViewThatFits(in: .vertical) {
      rows
      ScrollView {
        rows
      }
      .scrollBounceBehavior(.basedOnSize)
      // The rows nearest the button come last, so a list too tall to fit opens on them.
      .defaultScrollAnchor(.bottom)
    }
    .modifier(ComposerKeyboardMenuScrollEdges())
    // Interactive, like the system menus: the glass answers the touch that lands on it.
    .catbirdGlass(.regular, in: Self.shape, interactive: true)
    .catbirdElevation(.floating)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("composer-keyboard-menu")
  }

  /// The panel outline. Deeper than the card radii, like the system menus it sits beside.
  private static var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: Radius.xl.value + Space.md, style: .continuous)
  }

  private var rows: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
        if index > 0 {
          CatbirdHairline(extent: .contentInset(Space.xl))
            .padding(.vertical, Space.xs)
        }
        if let title = section.title {
          ComposerKeyboardMenuSectionTitle(title: title)
        }
        ForEach(section.entries) { entry in
          ComposerKeyboardMenuRow(entry: entry, iconStyle: section.iconStyle, dismiss: dismiss)
        }
      }
    }
    .padding(.vertical, Space.md)
  }
}

/// Fades rows out at the panel's edges where the list scrolls.
private struct ComposerKeyboardMenuScrollEdges: ViewModifier {
  func body(content: Content) -> some View {
    #if compiler(>=6.2)
    if #available(iOS 26.0, macOS 26.0, *) {
      content.scrollEdgeEffectStyle(.soft, for: .all)
    } else {
      content
    }
    #else
    content
    #endif
  }
}

private struct ComposerKeyboardMenuSectionTitle: View {
  let title: LocalizedStringResource

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Text(title)
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
      .padding(.horizontal, Space.xl)
      .padding(.top, Space.xs)
      .accessibilityAddTraits(.isHeader)
  }
}

private struct ComposerKeyboardMenuRow: View {
  let entry: ComposerMenuEntry
  let iconStyle: ComposerMenuIconStyle
  let dismiss: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button {
      dismiss()
      entry.action()
    } label: {
      HStack(spacing: Space.md) {
        ComposerKeyboardMenuIcon(
          systemImage: entry.systemImage,
          tint: entry.tint,
          style: iconStyle,
          isDisabled: entry.isDisabled
        )
        .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(entry.title)
            .appFont(AppTextRole.title3.weight(.regular))
            .foregroundStyle(theme.text(entry.isDisabled ? .disabled : .primary))
          if let detail = entry.detail {
            Text(detail)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }
        }

        Spacer(minLength: 0)
      }
      .padding(.horizontal, Space.xl)
      .padding(.vertical, Space.sm)
      .frame(minHeight: ControlHeight.lg + Space.sm)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(entry.isDisabled)
    .accessibilityIdentifier("composer-keyboard-menu-\(entry.id)")
  }
}

/// A row's icon, drawn in one of the brand accent palettes resolved for the active
/// appearance, so the colour holds in Light, Dim and True Black. Outlined, it is a
/// coloured glyph inside a ring; filled, a glyph on a disc of that colour.
private struct ComposerKeyboardMenuIcon: View {
  let systemImage: String
  let tint: AccentColorOption?
  let style: ComposerMenuIconStyle
  let isDisabled: Bool

  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric(relativeTo: .title3) private var side = ControlHeight.md

  var body: some View {
    Image(systemName: systemImage)
      .appFont(size: CatbirdButtonSize.md.iconGlyphSize, weight: .semibold, relativeTo: .title3)
      .foregroundStyle(glyph)
      .frame(width: side, height: side)
      .background {
        if style == .filled {
          Circle().fill(disc)
        }
      }
      .overlay {
        if style == .outlined {
          Circle().strokeBorder(accent, lineWidth: Space.hairline)
        }
      }
  }

  private var palette: CatbirdThemeColors? {
    guard let tint, !isDisabled else { return nil }
    return CatbirdThemeColors(
      colorScheme: theme.colorScheme,
      darkThemeMode: theme.darkThemeMode,
      accentOption: tint,
      isHighContrast: theme.isHighContrast
    )
  }

  private var accent: Color {
    if isDisabled { return theme.text(.disabled) }
    return palette?.accentChrome ?? theme.text(.primary)
  }

  private var disc: Color {
    isDisabled ? theme.surface(.grouped) : accent
  }

  private var glyph: Color {
    switch style {
    case .outlined: return accent
    case .filled:
      if isDisabled { return theme.text(.disabled) }
      return palette?.onAccent ?? theme.surface(.canvas)
    }
  }
}
#endif
