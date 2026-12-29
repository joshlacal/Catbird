import SwiftUI

// MARK: - Non-Settings Form Typography

/// Non-Settings forms and grouped lists whose sections should follow the reader's Catbird font
/// settings on iOS via `SettingsFormContent` / `SettingsSection`.
extension AccessControlView: SettingsFormContent {}
extension AccountSwitcherView: SettingsFormContent {}
extension ActorMetadataView: SettingsFormContent {}
extension AddToListSheet: SettingsFormContent {}
extension BlockAccountView: SettingsFormContent {}
extension ChatReportFormView: SettingsFormContent {}
extension CircleAddMembersSheet: SettingsFormContent {}
extension CircleConfirmMembersSheet: SettingsFormContent {}
extension CircleManagementView: SettingsFormContent {}
extension CircleMemberPickerView: SettingsFormContent {}
extension CircleReportView: SettingsFormContent {}
extension ContactSearchList: SettingsFormContent {}
extension ContextualSuggestedFollowsSheet: SettingsFormContent {}
extension ConversationManagementView: SettingsFormContent {}
extension CreateCircleView: SettingsFormContent {}
extension CreateListView: SettingsFormContent {}
extension EditListView: SettingsFormContent {}
extension EncryptedChatBackupsHubView: SettingsFormContent {}
extension GroupConfigView: SettingsFormContent {}
extension HashtagFilterView: SettingsFormContent {}
extension LabelsOnMeView: SettingsFormContent {}
extension LanguagePickerSheet: SettingsFormContent {}
extension ListMemberManagementView: SettingsFormContent {}
extension LiveStatusEditorSheet: SettingsFormContent {}
extension MLSOptionalGroupIntroductionSection: SettingsFormContent {}
extension MessageContextView: SettingsFormContent {}
extension MessageRequestsScreen: SettingsFormContent {}
extension ModerationActionDetailView: SettingsFormContent {}
extension ModerationReportDetailView: SettingsFormContent {}
extension ModerationSubjectContextSection: SettingsFormContent {}
extension NewCircleFields: SettingsFormContent {}
extension NewCirclePrivacySection: SettingsFormContent {}
extension PostInteractionSettingsView: SettingsFormContent {}
extension PrivateReportSubmittedView: SettingsFormContent {}
extension RecoveryMethodsView: SettingsFormContent {}
extension ReportFormView: SettingsFormContent {}
extension SaveSearchSheet: SettingsFormContent {}
extension SearchFiltersSheet: SettingsFormContent {}
extension SmartFilterEditorSheet: SettingsFormContent {}
extension StarterPackDetailsStep: SettingsFormContent {}
extension StarterPackFeedsStep: SettingsFormContent {}
extension StarterPackProfilesStep: SettingsFormContent {}
extension VideoCaptionEditorView: SettingsFormContent {}

#if os(iOS)
  extension MLSConversationInfoSheet: SettingsFormContent {}
#endif
