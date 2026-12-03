import SwiftUI

struct TextReadabilitySettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.colorScheme) private var colorScheme
  var initialFocus: SettingsControlID? = nil

  private var canEdit: Bool { appState.appSettings.canEditPersistedSettings }
  private var palette: AccentColorOption { AccentColorOption(rawValue: appState.appSettings.accentColor) ?? .catbird }
  private var accent: Color { colorScheme == .dark ? palette.darkColor : palette.color }
  private var linkAccent: Color { colorScheme == .dark ? palette.textDarkColor : palette.textColor }

  private func string(_ path: ReferenceWritableKeyPath<AppSettings, String>) -> Binding<String> {
    Binding(get: { appState.appSettings[keyPath: path] }, set: { appState.appSettings[keyPath: path] = $0 })
  }

  private func bool(_ path: ReferenceWritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
    Binding(get: { appState.appSettings[keyPath: path] }, set: { appState.appSettings[keyPath: path] = $0 })
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus, isReady: appState.appSettings.persistenceState != .unavailable) {
      SettingsPersistenceStatusSection(settings: appState.appSettings)
      Section {
        FontPreviewRow()
      } footer: {
        Text("These choices apply to this account in Catbird on this device.")
      }

      Section("Font & Spacing") {
        preferencePicker("Font Style", path: \.fontStyle, choices: [("system", "System"), ("serif", "Serif"), ("rounded", "Rounded"), ("monospaced", "Monospaced")], id: "text.fontStyle")
        preferencePicker("App Text Size", path: \.fontSize, choices: [("small", "Small"), ("default", "Default"), ("large", "Large"), ("extraLarge", "Extra Large")], id: "text.fontSize")
        preferencePicker(
          "Line Spacing", path: \.lineSpacing,
          choices: FontManager.lineSpacingOptions(supportsLineHeight: FontManager.supportsLineHeight).map { ($0.value, $0.title) },
          id: "text.lineSpacing",
          displayedValue: { FontManager.displayedLineSpacing($0, supportsLineHeight: FontManager.supportsLineHeight) })
        preferencePicker("Letter Spacing", path: \.letterSpacing, choices: [("tight", "Tight"), ("normal", "Normal"), ("loose", "Loose")], id: "text.letterSpacing")
      }
      .disabled(!canEdit)

      #if os(iOS) && !targetEnvironment(macCatalyst)
      Section {
        Toggle("Follow Device Text Size", isOn: bool(\.dynamicTypeEnabled))
          .settingsControl(.init(rawValue: "text.dynamicType"))
        if appState.appSettings.dynamicTypeEnabled || initialFocus?.rawValue == "text.maxSize" {
          maximumTextSizePicker
            .disabled(!appState.appSettings.dynamicTypeEnabled)
        }
        if !appState.appSettings.dynamicTypeEnabled {
          Text("Turn on Follow Device Text Size to use your device’s text size setting and choose the largest size Catbird will show.")
            .foregroundStyle(.secondary)
        }
      } header: {
        Text("Device Text Size")
      } footer: {
        Text("With no limit, Catbird follows every device text size, including the larger accessibility sizes. App Text Size above adjusts the font size on top of this choice.")
      }
      .disabled(!canEdit)
      #else
      Section {
        Text("On this platform, Catbird uses App Text Size, Font Style, and spacing. Your device text size choice is saved with this account but isn’t used here.")
          .foregroundStyle(.secondary)
          .settingsControl(.init(rawValue: "text.dynamicType"))
        LabeledContent("Largest Allowed Size") { sizeLimitTitle(appState.appSettings.maxDynamicTypeSize) }
          .settingsControl(.init(rawValue: "text.maxSize"))
      }
      #endif

      Section {
        Toggle("Show Reading Time Estimates", isOn: bool(\.showReadingTimeEstimates))
          .settingsControl(.init(rawValue: "text.readingTime"))
        Toggle("Highlight Links", isOn: bool(\.highlightLinks))
          .settingsControl(.init(rawValue: "text.highlightLinks"))
        preferencePicker("Link Style", path: \.linkStyle, choices: [("color", "Color Only"), ("underline", "Underline Only"), ("both", "Color & Underline")], id: "text.linkStyle")
          .disabled(!appState.appSettings.highlightLinks)
        linkPreview
      } header: {
        Text("Reading Aids")
      } footer: {
        Text("Reading time estimates appear on posts with at least 100 words. Link appearance follows this account’s accent color.")
      }
      .disabled(!canEdit)
    }
    .navigationTitle("Text & Readability")
    .tint(accent)
    .contrastAwareBackground(appState: appState, defaultColor: Color.systemBackground)
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
  }

  /// A menu picker over `choices`. `displayedValue` maps the stored value to the choice shown (for
  /// a stored line spacing this system draws as another); picking a choice stores it. A shown value
  /// that is not a choice appears as "Custom".
  private func preferencePicker(
    _ title: String, path: ReferenceWritableKeyPath<AppSettings, String>, choices: [(String, String)], id: String,
    displayedValue: @escaping (String) -> String = { $0 }
  ) -> some View {
    let selection = Binding(
      get: { displayedValue(appState.appSettings[keyPath: path]) },
      set: { appState.appSettings[keyPath: path] = $0 })
    let shown = selection.wrappedValue
    return Picker(title, selection: selection) {
      ForEach(choices, id: \.0) { choice in Text(LocalizedStringKey(choice.1)).tag(choice.0) }
      if !choices.contains(where: { $0.0 == shown }) {
        Text("Custom").tag(shown)
      }
    }
    .pickerStyle(.menu)
    .settingsControl(.init(rawValue: id))
  }

  private var maximumTextSizePicker: some View {
    Menu {
      Picker("Largest Allowed Size", selection: string(\.maxDynamicTypeSize)) {
        ForEach(AppTextSizeLimit.options, id: \.value) { option in
          sizeLimitTitle(option.value).tag(option.value)
        }
        if !AppTextSizeLimit.options.contains(where: { $0.value == appState.appSettings.maxDynamicTypeSize }) {
          Text("Custom").tag(appState.appSettings.maxDynamicTypeSize)
        }
      }
    } label: {
      HStack(spacing: Space.md) {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text("Largest Allowed Size").foregroundStyle(.primary)
          sizeLimitTitle(appState.appSettings.maxDynamicTypeSize)
            .foregroundStyle(.secondary)
        }
        .appFont(AppTextRole.body)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
      }
    }
    .menuIndicator(.hidden)
    .accessibilityLabel("Largest Allowed Size")
    .accessibilityValue(sizeLimitTitle(appState.appSettings.maxDynamicTypeSize))
    .settingsControl(.init(rawValue: "text.maxSize"))
  }

  /// Plain wording for a stored text-size limit. "system" means no limit; unknown stored values read "Custom".
  private func sizeLimitTitle(_ value: String) -> Text {
    if value == AppTextSizeLimit.fullSystemRange {
      return Text("No Limit (Follow Device)", comment: "Text size limit option: Catbird follows every device text size.")
    }
    guard AppTextSizeLimit.options.contains(where: { $0.value == value }) else {
      return Text("Custom")
    }
    return Text(LocalizedStringKey(AppTextSizeLimit.title(for: value)))
  }

  private var linkPreview: some View {
    let highlights = appState.appSettings.highlightLinks
    let style = appState.appSettings.linkStyle
    let usesColor = highlights && (style == "color" || style == "both")
    let usesUnderline = highlights && (style == "underline" || style == "both")
    return VStack(alignment: .leading, spacing: Space.sm) {
      Text("Link Preview").appFont(AppTextRole.subheadline).foregroundStyle(.secondary)
      Text("Check out this \(Text("example link").foregroundStyle(usesColor ? linkAccent : Color.primary).underline(usesUnderline)) in a post.")
        .appFont(AppTextRole.body)
    }
    .padding(.vertical, Space.sm)
    .accessibilityElement(children: .combine)
  }
}
