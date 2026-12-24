import SwiftUI

struct AppearanceSettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.colorScheme) private var colorScheme
  @State private var isShowingResetConfirmation = false
  #if os(iOS)
  @State private var currentAppIcon: AppIconChoice = .default
  #endif
  var initialFocus: SettingsControlID? = nil

  // Direct binding to AppSettings - no local state needed
  private var theme: Binding<String> {
    Binding(
      get: { appState.appSettings.theme },
      set: { appState.appSettings.theme = $0 }
    )
  }

  private var darkThemeMode: Binding<String> {
    Binding(
      get: { appState.appSettings.darkThemeMode },
      set: { appState.appSettings.darkThemeMode = $0 }
    )
  }

  private var accentColor: Binding<String> {
    Binding(
      get: { appState.appSettings.accentColor },
      set: { appState.appSettings.accentColor = $0 }
    )
  }

  private var usesDarkTheme: Bool { theme.wrappedValue == "dark" || (theme.wrappedValue == "system" && colorScheme == .dark) }

  #if os(macOS)
    private static let accessibilitySummaryKey: LocalizedStringKey = "Motion, contrast and alt text"
    static let accessibilitySummaryResource: LocalizedStringResource = "Motion, contrast and alt text"
    static let appearanceScopeFooterResource: LocalizedStringResource =
      "Appearance and text choices apply to this account in Catbird on this device."
    static let resetAppearanceFooterResource: LocalizedStringResource =
      "Resets the theme, accent color, and custom typography for this account. Your accessibility settings are kept."
  #else
    private static let accessibilitySummaryKey: LocalizedStringKey = "Motion, contrast, alt text and haptics"
    static let accessibilitySummaryResource: LocalizedStringResource = "Motion, contrast, alt text and haptics"
    static let appearanceScopeFooterResource: LocalizedStringResource =
      "Appearance and text choices apply to this account in Catbird on this device. The app icon applies to this device."
    static let resetAppearanceFooterResource: LocalizedStringResource =
      "Resets the theme, accent color, and custom typography for this account. Your app icon and accessibility settings are kept."
  #endif

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus, isReady: appState.appSettings.persistenceState != .unavailable) {
      SettingsPersistenceStatusSection(settings: appState.appSettings)

      // Theme Section
      Section("Theme") {
        Picker("App Theme", selection: theme) {
          Text("System").tag("system")
          Text("Light").tag("light")
          Text("Dark").tag("dark")
          if !["system", "light", "dark"].contains(theme.wrappedValue) {
            Text("Custom").tag(theme.wrappedValue)
          }
        }
        .settingsControl(.init(rawValue: "appearance.theme"))

        if usesDarkTheme || initialFocus?.rawValue == "appearance.darkMode" {
          Picker("Dark Mode Style", selection: darkThemeMode) {
            Text("Dim").tag("dim")
            Text("True Black").tag("black")
            if !["dim", "black"].contains(darkThemeMode.wrappedValue) {
              Text("Custom").tag(darkThemeMode.wrappedValue)
            }
          }
          .disabled(!usesDarkTheme)
          .settingsControl(.init(rawValue: "appearance.darkMode"))
          if !usesDarkTheme { Text("Dark Mode Style only applies when Catbird is using a dark theme. Switch App Theme to Dark, or to System while your device is in dark mode.").foregroundStyle(.secondary) }
        }
      }
      .pickerStyle(.menu)
      .disabled(!appState.appSettings.canEditPersistedSettings)

      #if os(iOS)
        if UIApplication.shared.supportsAlternateIcons {
          Section("App Icon") {
            SettingsLink(screen: .appIcon, summary: currentAppIcon.displayName, systemImage: "app.badge", family: .appearance)
              .settingsControl(.init(rawValue: "appearance.appIcon"))
          }
        } else if initialFocus?.rawValue == "appearance.appIcon" {
          Section { Text("Custom app icons are not available on this device.").settingsControl(.init(rawValue: "appearance.appIcon")) }
        }
      #endif

      // Accent Color Section
      Section("Accent Color") {
        AccentColorPicker(selection: accentColor)
          .settingsControl(.init(rawValue: "appearance.accent"))
      }
      .disabled(!appState.appSettings.canEditPersistedSettings)

      Section {
        NavigationLink {
          TextReadabilitySettingsView()
        } label: {
          SettingsNavigationRow(title: "Text & Readability", summary: "Font, spacing, text size and reading aids", systemImage: "textformat.size", family: .accessibility)
        }
        SettingsLink(
          screen: .accessibility,
          summary: Self.accessibilitySummaryKey,
          systemImage: "accessibility",
          family: .accessibility
        )
      } footer: {
        Text(Self.appearanceScopeFooterResource)
      }

      // Colors Section
      Section("App Appearance") {
        ColorSchemePreview(
          theme: theme.wrappedValue,
          darkThemeMode: darkThemeMode.wrappedValue,
          systemIsDark: colorScheme == .dark,
          accentColorKey: accentColor.wrappedValue
        )
      }

      Section {
        Button("Reset Appearance…", role: .destructive) {
          isShowingResetConfirmation = true
        }
        .disabled(!appState.appSettings.canEditPersistedSettings)
        .settingsControl(.init(rawValue: "appearance.reset"))
      } footer: {
        Text(Self.resetAppearanceFooterResource)
      }
    }
    .navigationTitle("Appearance")
    #if os(iOS)
    .onAppear { currentAppIcon = AppIconChoice.current }
    #endif
    .confirmationDialog("Reset Appearance?", isPresented: $isShowingResetConfirmation, titleVisibility: .visible) {
      Button("Reset Appearance", role: .destructive) {
        appState.appSettings.resetAppearanceToDefaults()
      }
      .disabled(!appState.appSettings.canEditPersistedSettings)
      Button("Cancel", role: .cancel) { }
    } message: {
      Text("Reset the theme, accent color, and custom typography for this account? Accessibility, content, privacy, languages, and accounts will stay as they are.")
    }
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .contrastAwareBackground(appState: appState, defaultColor: Color.systemBackground)
    // No manual sync needed - direct binding to AppSettings
  }
}

// MARK: - Accent Color Picker

struct AccentColorPicker: View {
  @Binding var selection: String
  @Environment(\.colorScheme) private var colorScheme

  private let columns = [GridItem(.adaptive(minimum: 60), spacing: Space.md)]

  var body: some View {
    LazyVGrid(columns: columns, spacing: Space.md) {
      ForEach(AccentColorOption.allCases) { option in
        Button {
          selection = option.rawValue
        } label: {
          VStack(spacing: Space.xs) {
            Circle()
              .fill(option.chromeColor(for: colorScheme))
              .frame(width: 36, height: 36)
              .overlay {
                if selection == option.rawValue {
                  Image(systemName: "checkmark")
                    .appFont(size: 14, weight: .bold)
                    .foregroundStyle(option.onAccentColor(for: colorScheme))
                }
              }
              .shadow(color: option.chromeColor(for: colorScheme).opacity(0.4), radius: 3, y: 1)

            Text(option.displayName)
              .appFont(AppTextRole.caption2)
              .foregroundStyle(selection == option.rawValue ? (colorScheme == .dark ? option.textDarkColor : option.textColor) : .secondary)
          }
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.displayName)
        .accessibilityAddTraits(selection == option.rawValue ? .isSelected : [])
      }
    }
    .padding(.vertical, 8)
  }
}

// MARK: - Preview Components

struct FontPreviewRow: View {
  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text("Font Preview")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(.secondary)
      CompactPostCard(
        avatarURL: nil,
        displayName: "Catbird",
        handle: "catbird.blue",
        text: String(localized: "A preview of Catbird’s post typography, including your text-size and readability choices.", comment: "Sample text shown in the font preview card."),
        did: "did:plc:catbird-font-preview",
        lineLimit: 4
      ) {
        Text(verbatim: "21h")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, Space.sm)
  }
}

struct ColorSchemePreview: View {
  let theme: String
  let darkThemeMode: String
  let systemIsDark: Bool
  var accentColorKey: String = "default"

  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  private var accentOption: AccentColorOption {
    AccentColorOption(rawValue: accentColorKey) ?? .catbird
  }

  var isDarkMode: Bool {
    switch theme {
    case "light":
      return false
    case "dark":
      return true
    default: // "system"
      return systemIsDark
    }
  }

  var isBlackMode: Bool {
    isDarkMode && darkThemeMode == "black"
  }

  /// The app's resolved theme colors for the previewed appearance, dark-mode style, accent palette, and contrast.
  private var previewTheme: CatbirdThemeColors {
    CatbirdThemeColors.resolve(
      colorScheme: isDarkMode ? .dark : .light,
      darkThemeMode: isBlackMode ? .black : .dim,
      accent: accentOption,
      isHighContrast: colorSchemeContrast == .increased
    )
  }

  /// Matches the app's canvas (`Color.dynamicBackground`) for the previewed theme.
  var backgroundColor: Color {
    previewTheme.surface(.canvas)
  }

  var cardBackgroundColor: Color {
    previewTheme.surface(.card)
  }

  var textColor: Color {
    previewTheme.text(.primary)
  }

  private var themeLabel: String {
    if isDarkMode {
      return isBlackMode
        ? String(localized: "True Black", comment: "Dark theme style option.")
        : String(localized: "Dim", comment: "Dark theme style option.")
    }
    return String(localized: "Light", comment: "Light theme option.")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      AppearanceLivePreviewSurface(themeLabel: themeLabel)
        .environment(\.catbirdTheme, previewTheme)
        .environment(\.colorScheme, isDarkMode ? .dark : .light)
        .tint(previewTheme.accentChrome)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
          String(
            localized: "App appearance preview using \(themeLabel) theme and \(accentOption.displayName) accent",
            comment: "Accessibility label summarizing the live appearance preview."
          )
        )

      Text(
        "Current Theme: \(themeLabel) · \(accentOption.displayName)",
        comment: "Theme preview caption — first variable is the localized theme name, second is the accent palette name."
      )
      .appFont(AppTextRole.caption)
      .foregroundStyle(.secondary)
    }
    .padding(.vertical, Space.sm)
  }
}

/// Live preview composed strictly from shared Catbird Kit components so users see how the real app
/// responds to theme, Light/Dim/True Black surfaces, accent palette, and typography settings.
private struct AppearanceLivePreviewSurface: View {
  let themeLabel: String

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      feedChromeHeader
      CatbirdHairline(extent: .fullWidth)
      samplePostRow
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(catbirdTheme.surface(.canvas))
    .catbirdClip(.lg)
    .overlay {
      Radius.lg.shape
        .strokeBorder(
          catbirdTheme.border(catbirdTheme.isHighContrast ? .prominent : .subtle),
          lineWidth: 1
        )
    }
  }

  private var feedChromeHeader: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.sm) {
        CatbirdChip(
          title: Text("Following", comment: "Sample feed chip label in appearance preview."),
          isSelected: true,
          size: .sm
        )
        CatbirdChip(
          title: Text("Discover", comment: "Sample feed chip label in appearance preview."),
          isSelected: false,
          size: .sm
        )
        Spacer(minLength: Space.xs)
        CatbirdBadge(Text(themeLabel), tone: .accent)
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.sm) {
          CatbirdChip(
            title: Text("Following", comment: "Sample feed chip label in appearance preview."),
            isSelected: true,
            size: .sm
          )
          CatbirdBadge(Text(themeLabel), tone: .accent)
        }
        CatbirdChip(
          title: Text("Discover", comment: "Sample feed chip label in appearance preview."),
          isSelected: false,
          size: .sm
        )
      }
    }
  }

  private var samplePostRow: some View {
    HStack(alignment: .top, spacing: Space.md) {
      CatbirdAvatar(
        url: nil,
        displayName: "Catbird",
        handle: "catbird.blue",
        size: AvatarSize.md,
        did: "did:plc:catbird-appearance-preview"
      )

      VStack(alignment: .leading, spacing: Space.sm) {
        authorLine

        postBodyText

        CompactPostCard(
          avatarURL: nil,
          displayName: "Skyline",
          handle: "skyline.bsky.social",
          text: String(
            localized: "Cards, borders, and typography adapt live across Light, Dim, and True Black.",
            comment: "Sample embedded quote text in appearance preview."
          ),
          did: "did:plc:skyline-appearance-preview",
          lineLimit: 2
        ) {
          Text(verbatim: "14m")
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.tertiary))
        }

        engagementBar
        actionButtonsRow
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var authorLine: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.xs) {
        EmbeddedAuthorNameView(name: "Catbird")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
        Text(verbatim: "@catbird.blue")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(1)
        Text(verbatim: "· 2m")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .lineLimit(1)
      }

      VStack(alignment: .leading, spacing: Space.hairline) {
        EmbeddedAuthorNameView(name: "Catbird")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
        Text(verbatim: "@catbird.blue · 2m")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(1)
      }
    }
  }

  private var postBodyText: some View {
    let tag = Text(verbatim: "#Catbird")
      .foregroundStyle(catbirdTheme.accentText)
    return Text(
      "Timeline colors, links like \(tag), and controls update live with your appearance settings.",
      comment: "Sample timeline post body shown inside App Appearance preview."
    )
    .appFont(AppTextRole.body)
    .foregroundStyle(catbirdTheme.text(.primary))
    .fixedSize(horizontal: false, vertical: true)
  }

  private var engagementBar: some View {
    HStack(spacing: Space.lg) {
      engagementStat(systemImage: "bubble.left", count: "12", color: catbirdTheme.text(.secondary))
      engagementStat(systemImage: "arrow.2.squarepath", count: "8", color: catbirdTheme.text(.secondary))
      engagementStat(systemImage: "heart.fill", count: "128", color: catbirdTheme.semantic(.danger))
    }
    .padding(.top, Space.xs)
  }

  private func engagementStat(systemImage: String, count: String, color: Color) -> some View {
    HStack(spacing: Space.xs) {
      Image(systemName: systemImage)
        .catbirdSymbol(.compact)
      Text(verbatim: count)
        .appFont(AppTextRole.footnote)
    }
    .foregroundStyle(color)
  }

  private var actionButtonsRow: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.sm) {
        FollowButton(state: .notFollowing, size: .compact) {}
        Button {
        } label: {
          Text("Reply", comment: "Sample tonal button label in appearance preview.")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        FollowButton(state: .notFollowing, size: .compact) {}
        Button {
        } label: {
          Text("Reply", comment: "Sample tonal button label in appearance preview.")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
      }
    }
  }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    NavigationStack {
      AppearanceSettingsView()
    }
  }
}
#endif
