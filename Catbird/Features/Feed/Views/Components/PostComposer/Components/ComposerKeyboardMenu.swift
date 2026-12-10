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
  var detail: String?
  var isDisabled = false
  let action: () -> Void
}

/// A group of rows separated from the next by a hairline.
struct ComposerMenuSection: Identifiable {
  let id: String
  var title: LocalizedStringResource?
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

  /// The panel's natural width, matching the system attachment menus.
  private static var panelWidth: CGFloat { 280 }

  var body: some View {
    Button(action: toggle) {
      CatbirdIconCircleLabel(systemImage: "paperclip", kind: .glass, size: .lg)
    }
    .buttonStyle(.plain)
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
      margin: Space.lg,
      environment: { root in
        AnyView(
          root
            .environment(\.catbirdTheme, theme)
            .environment(\.fontManager, fontManager)
        )
      },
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
    .catbirdGlass(.regular, in: Radius.xl.shape)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("composer-keyboard-menu")
  }

  private var rows: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
        if index > 0 {
          CatbirdHairline(extent: .contentInset(Space.lg))
            .padding(.vertical, Space.xs)
        }
        if let title = section.title {
          ComposerKeyboardMenuSectionTitle(title: title)
        }
        ForEach(section.entries) { entry in
          ComposerKeyboardMenuRow(entry: entry, dismiss: dismiss)
        }
      }
    }
    .padding(.vertical, Space.sm)
  }
}

private struct ComposerKeyboardMenuSectionTitle: View {
  let title: LocalizedStringResource

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Text(title)
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
      .padding(.horizontal, Space.lg)
      .padding(.top, Space.xs)
      .accessibilityAddTraits(.isHeader)
  }
}

private struct ComposerKeyboardMenuRow: View {
  let entry: ComposerMenuEntry
  let dismiss: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button {
      dismiss()
      entry.action()
    } label: {
      HStack(spacing: Space.md) {
        CatbirdIconCircleLabel(systemImage: entry.systemImage, kind: .muted, size: .lg)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(entry.title)
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(entry.isDisabled ? .disabled : .primary))
          if let detail = entry.detail {
            Text(detail)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }
        }

        Spacer(minLength: 0)
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.xs)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(entry.isDisabled)
    .accessibilityIdentifier("composer-keyboard-menu-\(entry.id)")
  }
}
#endif
