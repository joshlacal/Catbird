import SwiftUI
#if os(iOS)
import UIKit
#endif
import OSLog

public enum AppIconChoice: String, CaseIterable, Identifiable {
    case `default` = "Default"
    case classic = "CatbirdClassic"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .default: return String(localized: "Default", comment: "Default Catbird app icon choice.")
        case .classic: return String(localized: "Classic", comment: "Classic Catbird app icon choice.")
        }
    }
    
    public var alternateIconName: String? {
        switch self {
        case .default: return nil
        case .classic: return "CatbirdClassic"
        }
    }

    /// An image set that shows what the icon looks like; app icon sets can't be loaded as images.
    var previewImageName: String {
        switch self {
        case .default: return "AppIconPreviewDefault"
        case .classic: return "AppIconPreviewClassic"
        }
    }

    /// The choice matching the icon currently on the Home Screen.
    @MainActor static var current: AppIconChoice {
        #if os(iOS)
        guard let alternateName = UIApplication.shared.alternateIconName else { return .default }
        return AppIconChoice(rawValue: alternateName) ?? .classic
        #else
        return .default
        #endif
    }
}

struct AppIconSettingsView: View {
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
                            
                            Text(choice.displayName)
                                .appFont(AppTextRole.body)
                                .foregroundStyle(Color.primary)
                            
                            Spacer()
                            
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
                    .accessibilityAddTraits(currentIconChoice == choice ? .isSelected : [])
                }
            } header: {
                Text("Choose App Icon")
            } footer: {
                Text("Choose the icon Catbird uses on this device’s Home Screen.")
            }
        }
        .navigationTitle("App Icon")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            updateCurrentIcon()
        }
    }
    
    @ViewBuilder
    private func iconPreview(for choice: AppIconChoice) -> some View {
        Image(choice.previewImageName)
            .resizable()
            .scaledToFit()
            .frame(width: 48, height: 48)
            .catbirdClip(.sm)
            .overlay(
                Radius.sm.shape
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            )
            .accessibilityHidden(true)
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
                errorMessage = String(localized: "iOS didn’t switch the icon (\(error.localizedDescription)). Your current icon is unchanged. Try again.", comment: "Error when changing the alternate app icon fails; the variable is the system reason.")
            }
        }
        #endif
    }
}
