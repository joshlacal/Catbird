import SwiftUI
#if os(iOS)
import UIKit
#endif
import OSLog

public enum AppIconChoice: String, CaseIterable, Identifiable, Sendable {
    case `default` = "Default"
    case classicGlass = "CatbirdClassicGlass"
    case classic = "CatbirdClassic"
    case midnight = "CatbirdMidnight"
    case sunrise = "CatbirdSunrise"
    case lavender = "CatbirdLavender"
    case chirp = "CatbirdChirp"
    case sleepy = "CatbirdSleepy"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default:
            return String(localized: "Default", comment: "Default Catbird app icon choice.")
        case .classicGlass:
            return String(localized: "Liquid Glass Classic", comment: "Original Liquid Glass Icon Composer Catbird app icon choice.")
        case .classic:
            return String(localized: "Classic", comment: "Classic Catbird app icon choice.")
        case .midnight:
            return String(localized: "Midnight", comment: "Midnight dark 3D Catbird app icon choice.")
        case .sunrise:
            return String(localized: "Sunrise", comment: "Sunrise warm 3D Catbird app icon choice.")
        case .lavender:
            return String(localized: "Lavender", comment: "Lavender twilight 3D Catbird app icon choice.")
        case .chirp:
            return String(localized: "Chirp", comment: "Happy chirping 3D Catbird app icon choice.")
        case .sleepy:
            return String(localized: "Sleepy", comment: "Cozy sleepy 3D Catbird app icon choice.")
        }
    }

    public var subtitle: String {
        switch self {
        case .default:
            return String(localized: "3D Catbird on blue", comment: "Subtitle for the Default Catbird app icon.")
        case .classicGlass:
            return String(localized: "Original Liquid Glass mark", comment: "Subtitle for the Liquid Glass Classic Catbird app icon.")
        case .classic:
            return String(localized: "Original illustrated mark", comment: "Subtitle for the Classic Catbird app icon.")
        case .midnight:
            return String(localized: "Moonlight on deep obsidian", comment: "Subtitle for the Midnight Catbird app icon.")
        case .sunrise:
            return String(localized: "Warm golden-hour glow", comment: "Subtitle for the Sunrise Catbird app icon.")
        case .lavender:
            return String(localized: "Soft twilight violet", comment: "Subtitle for the Lavender Catbird app icon.")
        case .chirp:
            return String(localized: "Happy squint mid-song", comment: "Subtitle for the Chirp Catbird app icon.")
        case .sleepy:
            return String(localized: "Quiet dusk slate", comment: "Subtitle for the Sleepy Catbird app icon.")
        }
    }

    public var alternateIconName: String? {
        switch self {
        case .default: return nil
        case .classicGlass: return "CatbirdClassicGlass"
        case .classic: return "CatbirdClassic"
        case .midnight: return "CatbirdMidnight"
        case .sunrise: return "CatbirdSunrise"
        case .lavender: return "CatbirdLavender"
        case .chirp: return "CatbirdChirp"
        case .sleepy: return "CatbirdSleepy"
        }
    }

    /// An image set that shows what the icon looks like; app icon sets can't be loaded as images.
    var previewImageName: String {
        switch self {
        case .default: return "AppIconPreviewDefault"
        case .classicGlass: return "AppIconPreviewClassicGlass"
        case .classic: return "AppIconPreviewClassic"
        case .midnight: return "AppIconPreviewMidnight"
        case .sunrise: return "AppIconPreviewSunrise"
        case .lavender: return "AppIconPreviewLavender"
        case .chirp: return "AppIconPreviewChirp"
        case .sleepy: return "AppIconPreviewSleepy"
        }
    }

    /// True when the preview image already carries Apple's Icon Composer Liquid Glass squircle mask and specular rim.
    var previewIncludesLiquidGlassMask: Bool {
        self == .classicGlass
    }

    /// The choice matching the icon currently on the Home Screen.
    @MainActor static var current: AppIconChoice {
        #if os(iOS)
        guard let alternateName = UIApplication.shared.alternateIconName else { return .default }
        return AppIconChoice(rawValue: alternateName) ?? .default
        #else
        return .default
        #endif
    }
}

struct AppIconSettingsView: View {
    @Environment(\.catbirdTheme) private var theme
    @State private var currentIconChoice: AppIconChoice = .default
    @State private var errorMessage: String?
    @State private var isSettingIcon = false

    private let logger = Logger(subsystem: "blue.catbird", category: "AppIconSettings")

    var body: some View {
        Form {
            if let errorMessage {
                Section {
                    CatbirdNotice(
                        tone: .danger,
                        title: Text("Couldn’t change the app icon"),
                        message: Text(errorMessage),
                        actionTitle: Text("Dismiss")
                    ) { self.errorMessage = nil }
                }
            }
            Section {
                ForEach(AppIconChoice.allCases) { choice in
                    Button {
                        setIcon(choice)
                    } label: {
                        HStack(spacing: Space.lg) {
                            iconPreview(for: choice)

                            VStack(alignment: .leading, spacing: Space.hairline) {
                                Text(choice.displayName)
                                    .appFont(AppTextRole.body)
                                    .foregroundStyle(Color.primary)
                                Text(choice.subtitle)
                                    .appFont(AppTextRole.caption)
                                    .foregroundStyle(Color.secondary)
                            }

                            Spacer(minLength: Space.sm)

                            if currentIconChoice == choice {
                                Image(systemName: "checkmark")
                                    .appFont(AppTextRole.headline)
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: ControlHeight.minHitTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isSettingIcon)
                    .accessibilityLabel(choice.displayName)
                    .accessibilityValue(choice.subtitle)
                    .accessibilityAddTraits(currentIconChoice == choice ? .isSelected : [])
                }
            } header: {
                Text("Choose App Icon")
            } footer: {
                Text("Choose the icon Catbird uses on this device’s Home Screen.")
            }
        }
        .navigationTitle("App Icon")
        .modifier(AppIconInlineTitleModifier())
        .onAppear {
            updateCurrentIcon()
        }
    }

    @ViewBuilder
    private func iconPreview(for choice: AppIconChoice) -> some View {
        let base = Image(choice.previewImageName)
            .resizable()
            .scaledToFit()
            .frame(width: AvatarSize.lg, height: AvatarSize.lg)

        if choice.previewIncludesLiquidGlassMask {
            base
                .accessibilityHidden(true)
        } else {
            base
                .catbirdClip(.md)
                .overlay(
                    Radius.md.shape
                        .strokeBorder(theme.border(.subtle), lineWidth: 1)
                )
                .accessibilityHidden(true)
        }
    }

    @MainActor
    private func updateCurrentIcon() {
        currentIconChoice = AppIconChoice.current
    }

    @MainActor
    private func setIcon(_ choice: AppIconChoice) {
        #if os(iOS)
        guard UIApplication.shared.supportsAlternateIcons else {
            errorMessage = String(localized: "This device doesn’t support changing the app icon.", comment: "Error when alternate app icons are unsupported.")
            return
        }

        guard choice != currentIconChoice else { return }
        let previousChoice = currentIconChoice
        errorMessage = nil
        isSettingIcon = true

        Task { @MainActor in
            defer { isSettingIcon = false }
            do {
                try await UIApplication.shared.setAlternateIconName(choice.alternateIconName)
                currentIconChoice = choice
                logger.info("Successfully changed alternate app icon to \(choice.rawValue)")
            } catch {
                logger.error("Failed to change alternate app icon: \(error.localizedDescription)")
                currentIconChoice = previousChoice
                if UserFacingError.kind(of: error) != .cancelled {
                    errorMessage = String(localized: "Couldn’t change the app icon. Your current icon is unchanged. Try again.", comment: "Error when changing the alternate app icon fails.")
                }
            }
        }
        #endif
    }
}

private struct AppIconInlineTitleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.navigationBarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}
