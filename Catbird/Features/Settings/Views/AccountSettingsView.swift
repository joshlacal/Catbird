import SwiftUI

/// Compatibility entry point. The Account page now lives in `AccountSecuritySettingsView`.
struct AccountSettingsView: View {
    let initialFocus: SettingsControlID?

    init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }

    var body: some View {
        AccountSecuritySettingsView(initialFocus: initialFocus)
    }
}
