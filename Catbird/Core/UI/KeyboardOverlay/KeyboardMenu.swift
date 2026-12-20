//
//  KeyboardMenu.swift
//  Catbird
//
//  A menu drawn as a Liquid Glass panel over the top of the keyboard, in the style of the
//  iOS 26 messaging-app attachment menus. The keyboard stays up while it is open. Any
//  composer can show one: SwiftUI buttons and UIKit buttons both open it through
//  `KeyboardMenuController`. `KeyboardOverlayPresenter` does the drawing over the keys.
//

import SwiftUI

// MARK: - Entries

/// One row of a keyboard menu.
struct KeyboardMenuEntry: Identifiable {
  let id: String
  let title: LocalizedStringResource
  let systemImage: String
  /// Brand palette that colours the row's icon. `nil` is the neutral ink-on-paper icon.
  var tint: AccentColorOption?
  var detail: String?
  var isDisabled = false
  let action: () -> Void
}

/// How a section draws its row icons.
enum KeyboardMenuIconStyle: Sendable {
  /// A coloured glyph inside a ring of the same colour. For rows that change a setting.
  case outlined
  /// A glyph on a disc of solid colour. For rows that add something.
  case filled
}

/// A group of rows separated from the next by a hairline.
struct KeyboardMenuSection: Identifiable {
  let id: String
  var title: LocalizedStringResource?
  var iconStyle: KeyboardMenuIconStyle = .outlined
  let entries: [KeyboardMenuEntry]
}

#if os(iOS)

// MARK: - Controller

/// Opens and closes one keyboard menu from one button.
///
/// SwiftUI buttons hand it their anchor through `KeyboardOverlayAnchorReader`; UIKit
/// buttons call `attach(to:)`.
@MainActor
final class KeyboardMenuController {
  /// The panel's natural width, matching the system attachment menus.
  static let panelWidth: CGFloat = 320

  let anchor = KeyboardOverlayAnchor()
  private let presenter = KeyboardOverlayPresenter()

  var isPresented: Bool { presenter.isPresented }

  init() {}

  /// Uses `view` as the button the menu opens from.
  func attach(to view: UIView) {
    anchor.attach(view)
  }

  /// Opens the menu, or closes it when it is open.
  ///
  /// - Parameters:
  ///   - sections: The rows, top to bottom as they appear above the keyboard. Put the
  ///     rows people reach for most last, nearest the button.
  ///   - glyph: The button's glyph, styled as the button draws it. It dissolves into the
  ///     panel as the panel opens.
  ///   - theme: The theme the panel draws in. It lives outside the app's view hierarchy
  ///     and inherits none.
  ///   - fontManager: The font settings the panel's text uses.
  ///   - accessibilityIdentifier: Identifier of the panel. Each row's is this followed by
  ///     `-` and the entry's id.
  ///   - onOpenChange: Called with `true` once the panel is on screen and `false` once it
  ///     has closed. The caller hides its own glyph while the panel is open.
  func toggle(
    sections: [KeyboardMenuSection],
    glyph: some View,
    theme: CatbirdThemeColors,
    fontManager: FontManager,
    accessibilityIdentifier: String,
    onOpenChange: @escaping (Bool) -> Void
  ) {
    if presenter.isPresented {
      presenter.dismiss()
      return
    }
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
      openerGlyph: AnyView(glyph),
      panel: { dismiss in
        KeyboardMenuPanel(
          sections: sections,
          accessibilityIdentifier: accessibilityIdentifier,
          dismiss: dismiss
        )
      },
      onDismiss: { onOpenChange(false) }
    )
    if presenter.isPresented {
      onOpenChange(true)
    }
  }

  /// Closes the menu with its exit motion.
  func dismiss() {
    presenter.dismiss()
  }

  /// Removes the menu at once. Call when the button leaves the screen.
  func tearDown() {
    presenter.tearDown()
  }
}

// MARK: - Panel

/// The glass panel. Scrolls when its rows are taller than the space above the keyboard.
struct KeyboardMenuPanel: View {
  let sections: [KeyboardMenuSection]
  let accessibilityIdentifier: String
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
    .modifier(KeyboardMenuScrollEdges())
    // Interactive, like the system menus: the glass answers the touch that lands on it.
    .catbirdGlass(.regular, in: Self.shape, interactive: true)
    .catbirdElevation(.floating)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(accessibilityIdentifier)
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
          KeyboardMenuSectionTitle(title: title)
        }
        ForEach(section.entries) { entry in
          KeyboardMenuRow(
            entry: entry,
            iconStyle: section.iconStyle,
            accessibilityIdentifier: "\(accessibilityIdentifier)-\(entry.id)",
            dismiss: dismiss
          )
        }
      }
    }
    .padding(.vertical, Space.md)
  }
}

/// Fades rows out at the panel's edges where the list scrolls.
private struct KeyboardMenuScrollEdges: ViewModifier {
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

private struct KeyboardMenuSectionTitle: View {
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

private struct KeyboardMenuRow: View {
  let entry: KeyboardMenuEntry
  let iconStyle: KeyboardMenuIconStyle
  let accessibilityIdentifier: String
  let dismiss: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button {
      dismiss()
      entry.action()
    } label: {
      HStack(spacing: Space.md) {
        KeyboardMenuIcon(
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
    .accessibilityIdentifier(accessibilityIdentifier)
  }
}

/// A row's icon, drawn in one of the brand accent palettes resolved for the active
/// appearance, so the colour holds in Light, Dim and True Black. Outlined, it is a
/// coloured glyph inside a ring; filled, a glyph on a disc of that colour.
private struct KeyboardMenuIcon: View {
  let systemImage: String
  let tint: AccentColorOption?
  let style: KeyboardMenuIconStyle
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
