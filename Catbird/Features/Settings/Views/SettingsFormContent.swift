import SwiftUI

/// A Settings screen, or a part of one. Inside it, `Section` means `SettingsSection`, so plain rows,
/// headers and footers follow the app's text settings instead of staying in the system font. `Form`
/// and `List` mean `SettingsForm` and `SettingsList`, which take the page color of the app's theme.
///
/// Add new screens to the list below. A private type names this protocol where it is declared.
protocol SettingsFormContent: View {}

extension SettingsFormContent {
  typealias Section = SettingsSection
  typealias Form = SettingsForm
  typealias List = SettingsList
}

extension AccessibilitySettingsView: SettingsFormContent {}
extension AccountDeletionSheet: SettingsFormContent {}
extension AccountSecuritySettingsView: SettingsFormContent {}
extension ActivityPrivacySettingsView: SettingsFormContent {}
extension ActivitySubscriptionsView: SettingsFormContent {}
extension AddLabelerView: SettingsFormContent {}
extension AdvancedSettingsHubView: SettingsFormContent {}
extension AdvancedSettingsView: SettingsFormContent {}
extension AppIconSettingsView: SettingsFormContent {}
extension AppearanceSettingsView: SettingsFormContent {}
extension AskCatbirdAvailabilityBannerSection: SettingsFormContent {}
extension AskCatbirdSettingsView: SettingsFormContent {}
extension AutomationLabelSettingsView: SettingsFormContent {}
extension ChatSettingsView: SettingsFormContent {}
extension ChatTroubleshootingSettingsView: SettingsFormContent {}
extension CommunityExampleResetSection: SettingsFormContent {}
extension DataBackupSettingsView: SettingsFormContent {}
extension DefaultPostInteractionSettingsView: SettingsFormContent {}
extension DeviceLimitNoticeSection: SettingsFormContent {}
extension DeviceManagementListSections: SettingsFormContent {}
extension DeviceManagementView: SettingsFormContent {}
extension DeviceRevocationReceiptSheet: SettingsFormContent {}
extension DiscoverySettingsView: SettingsFormContent {}
extension EncryptedChatAccessSection: SettingsFormContent {}
extension EnhancedContentLanguagesView: SettingsFormContent {}
extension EnhancedLanguageSelectionView: SettingsFormContent {}
extension ExternalMediaPreferencesView: SettingsFormContent {}
extension FeedFilterSettingsView: SettingsFormContent {}
extension FeedLibrarySettingsView: SettingsFormContent {}
extension FeedsDiscoverySettingsView: SettingsFormContent {}
extension HelpAboutSettingsView: SettingsFormContent {}
extension IntelligenceOnboardingHubView: SettingsFormContent {}
extension InterestsSettingsView: SettingsFormContent {}
extension InterfaceLanguageSelectionView: SettingsFormContent {}
extension LabelerSettingsView: SettingsFormContent {}
extension LanguageSettingsView: SettingsFormContent {}
extension MLSChatDiagnosticsView: SettingsFormContent {}
extension MediaLinksSettingsView: SettingsFormContent {}
extension ModeratedAccountsSettingsView: SettingsFormContent {}
extension ModerationServiceSettingsView: SettingsFormContent {}
extension ModerationSettingsView: SettingsFormContent {}
extension MuteWordsSettingsView: SettingsFormContent {}
extension MutedThreadsSettingsView: SettingsFormContent {}
extension NotificationSettingsView: SettingsFormContent {}
extension OpenSourceLicensesView: SettingsFormContent {}
extension OriginalsOnlyAccountsView: SettingsFormContent {}
extension PrivacyInteractionsSettingsView: SettingsFormContent {}
extension PrivacySecuritySettingsView: SettingsFormContent {}
extension SettingsCacheView: SettingsFormContent {}
extension SettingsPersistenceStatusSection: SettingsFormContent {}
extension SettingsScopeSection: SettingsFormContent {}
extension SettingsView: SettingsFormContent {}
extension SmartFiltersManagementView: SettingsFormContent {}
extension SupportCatbirdSection: SettingsFormContent {}
extension TextReadabilitySettingsView: SettingsFormContent {}
extension ThreadSettingsView: SettingsFormContent {}
extension TimelineAccountsView: SettingsFormContent {}
extension VerificationSettingsView: SettingsFormContent {}

#if os(iOS)
  extension FollowingStyleSettings: SettingsFormContent {}
  extension NotificationStyleSettings: SettingsFormContent {}
#endif

#if DEBUG
  extension ContentMediaSettingsView: SettingsFormContent {}
#endif
