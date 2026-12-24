//
//  CatbirdButtonStyle.swift
//  Catbird
//
//  One capsule button style at three heights, plus a unified round icon button & Menu label.
//
//  Colour: solid/brand/onAccent/glassProminent foregrounds use `catbirdTheme.onAccent` (pure `#FFFFFF`
//  wherever white clears WCAG 2.1 AA UI/Large >= 3.0:1, deepening fills under High Contrast to
//  >= 4.5:1; `#0B0D12` on bright pastels). `.muted` shares one soft neutral filled surface across
//  capsule buttons and circular icon buttons (`surface(.card)` Light, `surface(.elevated)` Dim/OLED,
//  subtle hairline only in OLED True Black or High Contrast).
//  Hit targets are always >= 44x44. Circular icon buttons scale with Dynamic Type (max 1.5x).
//

import SwiftUI

enum CatbirdButtonKind: CaseIterable, Sendable {
  /// Solid accent fill (`theme.accentChrome`), contrast-safe `onAccent` label.
  case primary
  /// Opt-in hero button: brand gradient (accent toward palette partner), `onAccent` label.
  case brand
  /// Soft accent wash fill, `accentText` label.
  case tonal
  /// Transparent capsule with hairline stroke, primary label.
  case outline
  /// Soft neutral filled capsule (`surface(.card)` Light, `surface(.elevated)` Dim/OLED;
  /// subtle hairline only in OLED True Black or High Contrast), primary label.
  case muted
  case quiet
  /// Chromeless button on an existing accent surface. Allows the label to wrap.
  case onAccent
  case destructive
  /// Liquid Glass capsule, primary label. For secondary actions over imagery.
  /// Falls back cleanly pre-iOS 26, under Reduce Transparency, and in OLED True Black.
  case glass
  /// Liquid Glass tinted with active `accentChrome`, `onAccent` label. For the main action over imagery.
  /// Falls back cleanly pre-iOS 26, under Reduce Transparency, and in OLED True Black.
  case glassProminent
}

enum CatbirdButtonSize: CaseIterable, Sendable {
  case sm, md, lg

  /// Visual capsule height and circular icon diameter (32 / 40 / 48pt).
  var height: CGFloat {
    switch self {
    case .sm: return ControlHeight.sm
    case .md: return ControlHeight.md
    case .lg: return ControlHeight.lg
    }
  }

  var horizontalPadding: CGFloat {
    switch self {
    case .sm: return Space.md
    case .md: return Space.lg
    case .lg: return Space.xl
    }
  }

  /// footnote.semibold / subheadline.semibold / headline
  var textRole: AppTextRole {
    switch self {
    case .sm: return .footnote.weight(.semibold)
    case .md: return .subheadline.weight(.semibold)
    case .lg: return .headline
    }
  }

  /// SF Symbol point size inside circular icon buttons (13 / 16 / 20pt semibold).
  var iconGlyphSize: CGFloat {
    switch self {
    case .sm: return 13
    case .md: return IconSize.sm
    case .lg: return IconSize.md
    }
  }

  fileprivate var spinnerControlSize: ControlSize {
    switch self {
    case .sm: return .mini
    case .md: return .small
    case .lg: return .regular
    }
  }
}

// MARK: - Shared Surface Palette

private enum CatbirdButtonPalette {
  /// Tinted destructive pill washes the background with danger@0.08–0.22, so text/glyphs use
  /// a deeper red in Light (#B42318, ~6.4:1) and brighter coral in Dark (#FF6961, ~5.5:1)
  /// to clear WCAG AA (>= 4.5:1) across Light, Dim, and True Black.
  static func destructiveForeground(for theme: CatbirdThemeColors) -> Color {
    theme.isDark
      ? Color(.sRGB, red: 1.0, green: 0.412, blue: 0.380, opacity: 1.0)
      : Color(.sRGB, red: 0.706, green: 0.137, blue: 0.094, opacity: 1.0)
  }

  /// Light mode uses a lighter tonal wash (0.08 / 0.10 high-contrast) so `accentText`
  /// clears WCAG AA (>= 4.65:1) cleanly across all 7 palettes without anti-alias dips.
  static func tonalOpacity(for theme: CatbirdThemeColors, increased: Bool) -> Double {
    theme.isDark ? (increased ? 0.22 : 0.14) : (increased ? 0.10 : 0.08)
  }

  /// Soft neutral fill shared by `.muted` capsule buttons and `.muted` circular icon buttons.
  static func mutedFill(for theme: CatbirdThemeColors) -> Color {
    theme.isDark ? theme.surface(.elevated) : theme.surface(.card)
  }

  static func iconForeground(
    for style: CatbirdIconButtonStyle,
    theme: CatbirdThemeColors
  ) -> AnyShapeStyle {
    switch style {
    case .primary, .onAccent, .glassProminent: return AnyShapeStyle(theme.onAccent)
    case .tonal, .quiet: return AnyShapeStyle(theme.accentText)
    case .muted, .outline, .glass: return AnyShapeStyle(theme.text(.primary))
    case .destructive: return AnyShapeStyle(destructiveForeground(for: theme))
    }
  }

  @MainActor
  static func triggerTapHaptic() {
    #if os(iOS)
    PlatformHaptics.light()
    #endif
  }
}

// MARK: - Capsule Button Style

/// `.buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))`
struct CatbirdButtonStyle: ButtonStyle {
  var kind: CatbirdButtonKind = .primary
  var size: CatbirdButtonSize = .md
  var fullWidth = false
  var isLoading = false
  var haptic = true
  var leadingAccessoryInset = false
  var suppressPress = false

  func makeBody(configuration: Configuration) -> some View {
    CatbirdButtonBody(
      configuration: configuration,
      kind: kind,
      size: size,
      fullWidth: fullWidth,
      isLoading: isLoading,
      haptic: haptic,
      leadingAccessoryInset: leadingAccessoryInset,
      suppressPress: suppressPress
    )
  }
}

extension ButtonStyle where Self == CatbirdButtonStyle {
  static func catbird(
    _ kind: CatbirdButtonKind = .primary,
    size: CatbirdButtonSize = .md,
    fullWidth: Bool = false,
    isLoading: Bool = false,
    haptic: Bool = true,
    leadingAccessoryInset: Bool = false,
    suppressPress: Bool = false
  ) -> CatbirdButtonStyle {
    CatbirdButtonStyle(
      kind: kind,
      size: size,
      fullWidth: fullWidth,
      isLoading: isLoading,
      haptic: haptic,
      leadingAccessoryInset: leadingAccessoryInset,
      suppressPress: suppressPress
    )
  }
}

/// Sets a symbol beside a title that wraps. Inside a list, a `Label` takes on the list's own
/// layout, which draws a wrapped title too narrow and drops the end of the line.
private struct CatbirdWrappingLabel: ViewModifier {
  let isActive: Bool

  func body(content: Content) -> some View {
    if isActive {
      content.labelStyle(SymbolBesideTitle())
    } else {
      content
    }
  }

  private struct SymbolBesideTitle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      HStack(spacing: Space.sm) {
        configuration.icon
        configuration.title
      }
    }
  }
}

private struct CatbirdButtonBody: View {
  let configuration: ButtonStyleConfiguration
  let kind: CatbirdButtonKind
  let size: CatbirdButtonSize
  let fullWidth: Bool
  let isLoading: Bool
  let haptic: Bool
  let leadingAccessoryInset: Bool
  let suppressPress: Bool

  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var increased: Bool { theme.isHighContrast || contrast == .increased }

  /// A full-width label wraps once text is larger than the default size: one line would
  /// cut long labels off, and the button already has the whole width to itself.
  private var wrapsLabel: Bool {
    kind == .onAccent || (fullWidth && dynamicTypeSize > .large)
  }

  private var showsBorder: Bool {
    kind == .outline || (kind == .muted && (theme.isTrueBlack || increased))
  }

  private var foreground: AnyShapeStyle {
    switch kind {
    case .primary, .brand, .onAccent, .glassProminent: return AnyShapeStyle(theme.onAccent)
    case .tonal, .quiet: return AnyShapeStyle(theme.accentText)
    case .outline, .muted, .glass: return AnyShapeStyle(theme.text(.primary))
    case .destructive: return AnyShapeStyle(CatbirdButtonPalette.destructiveForeground(for: theme))
    }
  }

  var body: some View {
    let pressed = configuration.isPressed && !suppressPress
    configuration.label
      .appFont(size.textRole)
      .lineLimit(wrapsLabel ? nil : 1)
      .minimumScaleFactor(wrapsLabel ? 1 : 0.85)
      .multilineTextAlignment(.center)
      .modifier(CatbirdWrappingLabel(isActive: wrapsLabel))
      .opacity(isLoading ? 0 : 1)
      .overlay {
        if isLoading {
          ProgressView().tint(foreground)
        }
      }
      .foregroundStyle(foreground)
      .padding(.leading, leadingAccessoryInset ? Space.sm : size.horizontalPadding)
      .padding(.trailing, size.horizontalPadding)
      .padding(.vertical, wrapsLabel ? Space.sm : .zero)
      .frame(minHeight: size.height)
      .frame(maxWidth: fullWidth ? .infinity : nil)
      .background { background }
      .modifier(CatbirdButtonGlassChrome(kind: kind))
      .overlay {
        if showsBorder {
          Capsule(style: .continuous)
            .strokeBorder(
              theme.border(increased ? .prominent : .subtle),
              lineWidth: increased ? 1.5 : 1
            )
        }
      }
      // Visual height stays 32/40/48; the layout box grows to the 44pt hit target.
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
      .scaleEffect(pressed ? 0.97 : 1)
      .opacity(pressed ? 0.85 : 1)
      // A loading button keeps full strength; only a disabled one dims.
      .opacity(isEnabled || isLoading ? 1 : 0.4)
      .allowsHitTesting(!isLoading)
      .accessibilityAddTraits(isLoading ? .updatesFrequently : [])
      .catbirdAnimation(MotionIntent.instant, value: pressed)
      .onChange(of: pressed) { _, nowPressed in
        if nowPressed && haptic && isEnabled && !isLoading {
          CatbirdButtonPalette.triggerTapHaptic()
        }
      }
  }

  @ViewBuilder private var background: some View {
    let shape = Capsule(style: .continuous)
    let tonal = CatbirdButtonPalette.tonalOpacity(for: theme, increased: increased)
    switch kind {
    case .primary: shape.fill(theme.accentChrome)
    case .brand:
      if BrandGradient.isSolid(for: theme.accentOption, scheme: theme.colorScheme) {
        shape.fill(theme.accentChrome)
      } else {
        shape.fill(BrandGradient.current(theme: theme))
      }
    case .tonal: shape.fill(theme.accentChrome.opacity(tonal))
    case .muted: shape.fill(CatbirdButtonPalette.mutedFill(for: theme))
    case .destructive: shape.fill(theme.semantic(.danger).opacity(tonal))
    case .outline, .quiet, .onAccent, .glass, .glassProminent: Color.clear
    }
  }
}

/// Routes `.glass` and `.glassProminent` through the unified `.catbirdGlass(...)` pipeline.
private struct CatbirdButtonGlassChrome: ViewModifier {
  let kind: CatbirdButtonKind

  @ViewBuilder func body(content: Content) -> some View {
    switch kind {
    case .glass:
      content.catbirdGlass(.regular, in: Capsule(style: .continuous), interactive: true, tinted: false)
    case .glassProminent:
      content.catbirdGlass(.prominent, in: Capsule(style: .continuous), interactive: true, tinted: true)
    default:
      content
    }
  }
}

// MARK: - Icon Button & Menu Label

enum CatbirdIconButtonStyle: CaseIterable, Sendable, Hashable {
  /// Solid accent fill (`theme.accentChrome`), `onAccent` glyph.
  case primary
  /// Soft accent wash fill, `accentText` glyph.
  case tonal
  /// Soft neutral filled circle (`surface(.card)` Light, `surface(.elevated)` Dim/OLED;
  /// subtle hairline only in OLED True Black or High Contrast), primary glyph.
  case muted
  /// Transparent circle with hairline stroke, primary glyph.
  case outline
  /// Chromeless button (no background fill), `accentText` glyph.
  case quiet
  /// Chromeless button on an existing accent surface, with a contrasting glyph.
  case onAccent
  /// Soft danger wash fill, AA-safe destructive glyph.
  case destructive
  /// Liquid Glass via `.catbirdGlass(.regular)` (handles iOS 26, pre-26, Reduce Transparency, True Black).
  case glass
  /// Tinted prominent Liquid Glass via `.catbirdGlass(.prominent)`, `onAccent` glyph.
  case glassProminent
}

typealias CatbirdIconButtonKind = CatbirdIconButtonStyle

/// Visual circular icon label matching `CatbirdIconButton` pixel-for-pixel.
/// Use inside `Menu { ... } label: { CatbirdIconCircleLabel(...) }` so menu triggers share
/// the exact diameter (32/40/48pt), soft surface, glyph sizing, loading state, and 44pt hit target.
struct CatbirdIconCircleLabel: View {
  let systemImage: String
  var size: CatbirdButtonSize = .md
  var style: CatbirdIconButtonStyle = .tonal
  var isLoading: Bool = false

  init(
    systemImage: String,
    size: CatbirdButtonSize = .md,
    style: CatbirdIconButtonStyle = .tonal,
    isLoading: Bool = false
  ) {
    self.systemImage = systemImage
    self.size = size
    self.style = style
    self.isLoading = isLoading
  }

  init(
    systemImage: String,
    kind: CatbirdIconButtonStyle,
    size: CatbirdButtonSize = .md,
    isLoading: Bool = false
  ) {
    self.init(systemImage: systemImage, size: size, style: kind, isLoading: isLoading)
  }

  var body: some View {
    Image(systemName: systemImage)
      .appFont(size: size.iconGlyphSize, weight: .semibold, relativeTo: .body)
      .modifier(CatbirdIconCircleChrome(style: style, size: size, isLoading: isLoading))
  }
}

/// Round SF Symbol button. Visual 32/40/48pt (scaled with Dynamic Type, max 1.5x), 44pt minimum hit target.
struct CatbirdIconButton: View {
  let systemImage: String
  var label: Text
  var size: CatbirdButtonSize = .md
  var style: CatbirdIconButtonStyle = .tonal
  var isLoading: Bool = false
  var haptic: Bool = true
  var action: () -> Void

  @Environment(\.isEnabled) private var isEnabled

  init(
    systemImage: String,
    label: LocalizedStringKey,
    size: CatbirdButtonSize = .md,
    style: CatbirdIconButtonStyle = .tonal,
    isLoading: Bool = false,
    haptic: Bool = true,
    action: @escaping () -> Void
  ) {
    self.init(
      systemImage: systemImage,
      label: Text(label),
      size: size,
      style: style,
      isLoading: isLoading,
      haptic: haptic,
      action: action
    )
  }

  init(
    systemImage: String,
    label: Text,
    size: CatbirdButtonSize = .md,
    style: CatbirdIconButtonStyle = .tonal,
    isLoading: Bool = false,
    haptic: Bool = true,
    action: @escaping () -> Void
  ) {
    self.systemImage = systemImage
    self.label = label
    self.size = size
    self.style = style
    self.isLoading = isLoading
    self.haptic = haptic
    self.action = action
  }

  init(
    systemImage: String,
    label: LocalizedStringKey,
    kind: CatbirdIconButtonStyle,
    size: CatbirdButtonSize = .md,
    isLoading: Bool = false,
    haptic: Bool = true,
    action: @escaping () -> Void
  ) {
    self.init(
      systemImage: systemImage,
      label: Text(label),
      size: size,
      style: kind,
      isLoading: isLoading,
      haptic: haptic,
      action: action
    )
  }

  init(
    systemImage: String,
    label: Text,
    kind: CatbirdIconButtonStyle,
    size: CatbirdButtonSize = .md,
    isLoading: Bool = false,
    haptic: Bool = true,
    action: @escaping () -> Void
  ) {
    self.init(
      systemImage: systemImage,
      label: label,
      size: size,
      style: kind,
      isLoading: isLoading,
      haptic: haptic,
      action: action
    )
  }

  var body: some View {
    Button {
      guard !self.isLoading else { return }
      if self.haptic {
        CatbirdButtonPalette.triggerTapHaptic()
      }
      self.action()
    } label: {
      CatbirdIconCircleLabel(
        systemImage: systemImage,
        size: size,
        style: style,
        isLoading: isLoading
      )
    }
    .buttonStyle(CatbirdIconPressStyle())
    .opacity(isEnabled || isLoading ? 1 : 0.4)
    .allowsHitTesting(!isLoading)
    .accessibilityLabel(label)
    .accessibilityAddTraits(isLoading ? .updatesFrequently : [])
  }
}

/// Circular icon `ButtonStyle` for custom icon labels: `.buttonStyle(.catbirdIcon(.muted, size: .md))`
struct CatbirdIconCircleButtonStyle: ButtonStyle {
  var style: CatbirdIconButtonStyle = .tonal
  var size: CatbirdButtonSize = .md
  var isLoading = false
  var haptic = true

  func makeBody(configuration: Configuration) -> some View {
    CatbirdIconCircleButtonBody(
      configuration: configuration,
      style: style,
      size: size,
      isLoading: isLoading,
      haptic: haptic
    )
  }
}

extension ButtonStyle where Self == CatbirdIconCircleButtonStyle {
  static func catbirdIcon(
    _ style: CatbirdIconButtonStyle = .tonal,
    size: CatbirdButtonSize = .md,
    isLoading: Bool = false,
    haptic: Bool = true
  ) -> CatbirdIconCircleButtonStyle {
    CatbirdIconCircleButtonStyle(
      style: style,
      size: size,
      isLoading: isLoading,
      haptic: haptic
    )
  }
}

private struct CatbirdIconCircleButtonBody: View {
  let configuration: ButtonStyleConfiguration
  let style: CatbirdIconButtonStyle
  let size: CatbirdButtonSize
  let isLoading: Bool
  let haptic: Bool

  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    let pressed = configuration.isPressed
    configuration.label
      .appFont(size: size.iconGlyphSize, weight: .semibold, relativeTo: .body)
      .modifier(CatbirdIconCircleChrome(style: style, size: size, isLoading: isLoading))
      .scaleEffect(pressed ? 0.94 : 1)
      .opacity(pressed ? 0.85 : 1)
      .opacity(isEnabled || isLoading ? 1 : 0.4)
      .allowsHitTesting(!isLoading)
      .accessibilityAddTraits(isLoading ? .updatesFrequently : [])
      .catbirdAnimation(MotionIntent.instant, value: pressed)
      .onChange(of: pressed) { _, nowPressed in
        if nowPressed && haptic && isEnabled && !isLoading {
          CatbirdButtonPalette.triggerTapHaptic()
        }
      }
  }
}

private struct CatbirdIconCircleChrome: ViewModifier {
  let style: CatbirdIconButtonStyle
  let size: CatbirdButtonSize
  let isLoading: Bool

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

  private var increased: Bool { theme.isHighContrast || contrast == .increased }
  private var side: CGFloat { size.height * min(scale, 1.5) }
  private var showsBorder: Bool {
    style == .outline || (style == .muted && (theme.isTrueBlack || increased))
  }
  private var foreground: AnyShapeStyle {
    CatbirdButtonPalette.iconForeground(for: style, theme: theme)
  }

  func body(content: Content) -> some View {
    content
      .opacity(isLoading ? 0 : 1)
      .overlay {
        if isLoading {
          ProgressView()
            .controlSize(size.spinnerControlSize)
            .tint(foreground)
        }
      }
      .foregroundStyle(foreground)
      .frame(width: side, height: side)
      .background { circleBackground }
      .modifier(CatbirdIconGlassChrome(style: style))
      .overlay {
        if showsBorder {
          Circle()
            .strokeBorder(
              theme.border(increased ? .prominent : .subtle),
              lineWidth: increased ? 1.5 : 1
            )
        }
      }
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
  }

  @ViewBuilder private var circleBackground: some View {
    let tonal = CatbirdButtonPalette.tonalOpacity(for: theme, increased: increased)
    switch style {
    case .primary: Circle().fill(theme.accentChrome)
    case .tonal: Circle().fill(theme.accentChrome.opacity(tonal))
    case .muted: Circle().fill(CatbirdButtonPalette.mutedFill(for: theme))
    case .destructive: Circle().fill(theme.semantic(.danger).opacity(tonal))
    case .outline, .quiet, .onAccent, .glass, .glassProminent: Color.clear
    }
  }
}

private struct CatbirdIconGlassChrome: ViewModifier {
  let style: CatbirdIconButtonStyle

  @ViewBuilder func body(content: Content) -> some View {
    switch style {
    case .glass:
      content.catbirdGlass(.regular, in: Circle(), interactive: true, tinted: false)
    case .glassProminent:
      content.catbirdGlass(.prominent, in: Circle(), interactive: true, tinted: true)
    default:
      content
    }
  }
}

private struct CatbirdIconPressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.94 : 1)
      .opacity(configuration.isPressed ? 0.85 : 1)
      .catbirdAnimation(MotionIntent.instant, value: configuration.isPressed)
  }
}

#Preview("Buttons") {
  @Previewable @Environment(\.catbirdTheme) var theme

  VStack(alignment: .leading, spacing: Space.md) {
    ForEach(CatbirdButtonKind.allCases, id: \.self) { kind in
      HStack {
        ForEach(CatbirdButtonSize.allCases, id: \.self) { size in
          Button {} label: { Text(verbatim: "Label") }
            .buttonStyle(.catbird(kind, size: size))
            .background(kind == .onAccent ? theme.accentChrome : .clear, in: Capsule(style: .continuous))
        }
      }
    }
    Button {} label: { Text(verbatim: "Continue") }
      .buttonStyle(.catbird(.brand, size: .lg, fullWidth: true))
    Button {} label: { Text(verbatim: "Loading") }
      .buttonStyle(.catbird(.primary, size: .md, isLoading: true))
    HStack(spacing: Space.sm) {
      CatbirdIconButton(systemImage: "message", label: Text(verbatim: "Message"), kind: .muted, size: .md) {}
      FollowButton(state: .following) {}
      Menu {
        Button("Mute") {}
      } label: {
        CatbirdIconCircleLabel(systemImage: "bell", kind: .muted, size: .md)
      }
      CatbirdIconButton(
        systemImage: "message",
        label: Text(verbatim: "Opening chat"),
        kind: .muted,
        size: .md,
        isLoading: true
      ) {}
    }
    HStack {
      ForEach(CatbirdIconButtonStyle.allCases, id: \.self) { style in
        CatbirdIconButton(systemImage: "plus", label: Text(verbatim: "Add"), size: .sm, style: style) {}
          .background(style == .onAccent ? theme.accentChrome : .clear, in: Circle())
      }
    }
  }
  .padding(Space.screenMargin)
}
