#if os(iOS)
  import SwiftUI
  import Testing
  @testable import Catbird

  @MainActor
  @Suite("Non-Settings form typography")
  struct AppFormTypographyTests {
    private func verifyFormConformance<T: SettingsFormContent>(_ type: T.Type) {
      #expect(
        T.Section<EmptyView, Text, EmptyView>.self
          == SettingsSection<EmptyView, Text, EmptyView>.self
      )
    }

    @Test("Key non-Settings forms inherit SettingsFormContent section typography")
    func nonSettingsFormsUseSettingsSection() {
      verifyFormConformance(AccessControlView.self)
      verifyFormConformance(AccountSwitcherView.self)
      verifyFormConformance(ActorMetadataView.self)
      verifyFormConformance(ChatReportFormView.self)
      verifyFormConformance(CircleManagementView.self)
      verifyFormConformance(CircleReportView.self)
      verifyFormConformance(CreateCircleView.self)
      verifyFormConformance(CreateListView.self)
      verifyFormConformance(EditListView.self)
      verifyFormConformance(EncryptedChatBackupsHubView.self)
      verifyFormConformance(LabelsOnMeView.self)
      verifyFormConformance(LiveStatusEditorSheet.self)
      verifyFormConformance(MessageContextView.self)
      verifyFormConformance(MLSConversationInfoSheet<EmptyView>.self)
      verifyFormConformance(NewCircleFields.self)
      verifyFormConformance(NewCirclePrivacySection.self)
      verifyFormConformance(PostInteractionSettingsView.self)
      verifyFormConformance(PrivateReportSubmittedView.self)
      verifyFormConformance(RecoveryMethodsView.self)
      verifyFormConformance(ReportFormView.self)
      verifyFormConformance(SaveSearchSheet.self)
      verifyFormConformance(SearchFiltersSheet.self)
      verifyFormConformance(SmartFilterEditorSheet.self)
      verifyFormConformance(StarterPackDetailsStep.self)
    }
  }
#endif
