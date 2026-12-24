import SwiftUI

// MARK: - Non-Settings Form Typography

/// Non-Settings forms and grouped lists whose sections should follow the reader's Catbird font
/// settings on iOS via `SettingsFormContent` / `SettingsSection`.
extension AccessControlView: SettingsFormContent {}
extension AccountSwitcherView: SettingsFormContent {}
extension ActorMetadataView: SettingsFormContent {}
extension ChatReportFormView: SettingsFormContent {}
extension CircleManagementView: SettingsFormContent {}
extension CircleReportView: SettingsFormContent {}
extension CreateCircleView: SettingsFormContent {}
extension CreateListView: SettingsFormContent {}
extension EditListView: SettingsFormContent {}
extension EncryptedChatBackupsHubView: SettingsFormContent {}
extension LabelsOnMeView: SettingsFormContent {}
extension LiveStatusEditorSheet: SettingsFormContent {}
extension MessageContextView: SettingsFormContent {}
extension NewCircleFields: SettingsFormContent {}
extension NewCirclePrivacySection: SettingsFormContent {}
extension PostInteractionSettingsView: SettingsFormContent {}
extension RecoveryMethodsView: SettingsFormContent {}
extension ReportFormView: SettingsFormContent {}
extension SaveSearchSheet: SettingsFormContent {}
extension SearchFiltersSheet: SettingsFormContent {}
extension SmartFilterEditorSheet: SettingsFormContent {}
extension StarterPackDetailsStep: SettingsFormContent {}

#if os(iOS)
  extension MLSConversationInfoSheet: SettingsFormContent {}
#endif
