import SwiftUI

struct PrivacyInteractionsSettingsView: View {
    let initialFocus: SettingsControlID?
    init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }
    var body: some View {
        SettingsFocusedForm(initialFocus: initialFocus) {
            SettingsScopeSection()
            Section("Who Can Reach You") {
                SettingsLink(screen: .defaultPostInteractions, summary: "Who can reply to or quote new posts", systemImage: "bubble.left.and.bubble.right", family: .privacy)
                    .settingsControl(.init(rawValue: "privacy.defaultPostInteractions"))
                SettingsLink(screen: .activityPrivacy, summary: "Who can turn on alerts for your new posts", systemImage: "person.badge.clock", family: .privacy)
                    .settingsControl(.init(rawValue: "privacy.activitySubscriptions"))
            }
            Section("What Others See") {
                SettingsLink(screen: .visibility, summary: "Signed-out visitors, recommendations, post credit", systemImage: "eye", family: .privacy)
            }
        }
        .navigationTitle("Privacy")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        #endif
    }
}
