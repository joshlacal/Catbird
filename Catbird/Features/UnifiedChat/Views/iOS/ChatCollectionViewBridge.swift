#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

/// Configuration for the chat composer hosted inside ChatCollectionViewController.
/// Pass `nil` to omit the composer (pending requests, chats whose owner shows
/// its own footer); set `unavailableReason` to show the state bar instead.
struct InlineComposerConfig {
  /// What this chat kind's composer offers.
  var capabilities: ChatComposerCapabilities = .encrypted
  var placeholderText: String = String(localized: "Message", comment: "Default placeholder text in the chat composer")
  /// When true the send button is disabled and taps are ignored, leaving the
  /// draft intact (WS-6.5: sends blocked during conversation recovery).
  var isSendBlocked: Bool = false
  /// When set, this chat cannot send at all: a compact state bar with this
  /// plain-language reason takes the composer's place.
  var unavailableReason: String?
  var onSend: (String) -> Void
  var onAttachTapped: () -> Void
  var onFocus: (() -> Void)?
  var onTypingChanged: ((Bool) -> Void)?
  var onPhotoPicker: (() -> Void)?
    var onBluemojiPicker: (() -> Void)?
  var onGifPicker: (() -> Void)?
  var onPostPicker: (() -> Void)?
  /// Image bytes pasted into the text view (only when `capabilities` allows images).
  var onPasteImage: ((Data) -> Void)?
  var attachment: ChatComposerAttachment?
  var onEmbedRemoved: (() -> Void)?

  // Reply (chat kinds whose capabilities allow it)
  var reply: ChatComposerReply?
  var onCancelReply: (() -> Void)?

  /// Text owned by the caller (the Bluesky draft): mirrored into the composer when
  /// it differs, and every edit is reported through `onTextChanged`.
  var boundText: String?
  var onTextChanged: ((String) -> Void)?
  /// Keeps unsent text for this conversation in `ChatComposerDraftStore`.
  var draftKey: ChatComposerDraftKey?

  // Voice recording
  var voiceMode: ComposerMode = .compose
  var voicePreviewURL: URL?
  var voiceRecordingDuration: TimeInterval = 0
  var onVoiceRecordingStarted: (() -> Void)?
  var onVoiceRecordingLocked: (() -> Void)?
  var onVoiceRecordingStopped: (() -> Void)?
  var onVoiceRecordingCancelled: (() -> Void)?
  var onVoicePreviewSend: (() -> Void)?
  var onVoicePreviewDiscard: (() -> Void)?

  var isEditMode: Bool = false
  var editMessageText: String?
  var onCancelEdit: (() -> Void)?

  // One-shot Siri/Shortcuts draft handoff. The owner clears this only after
  // the composer confirms that it applied the text.
  var prefillText: String?
  var onPrefillApplied: (() -> Void)?

  /// A message shown once above the composer (for example a recording error);
  /// `onHintShown` lets the owner clear it.
  var hintMessage: String?
  var onHintShown: (() -> Void)?

  /// The chat the keyboard may read to suggest replies (Smart Reply); nil
  /// gives the keyboard nothing.
  var smartReply: ChatSmartReplyConversation?

    /// `@handle` type-ahead mention source. Encrypted chats supply `.encryptedLocalOnly`
    /// (strictly local roster, zero network calls); Bluesky DMs supply `.bluesky`.
    var mentionSource: ChatMentionSource?
}

struct ChatCollectionViewBridge<DataSource: UnifiedChatDataSource>: View {
  let dataSource: DataSource
    @Binding var navigationPath: CatbirdNavigationPath
  var onMessageLongPress: ((DataSource.Message) -> Void)?
  var onRequestEmojiPicker: ((String) -> Void)?
  var onRetryMessage: ((String) -> Void)?
  var onEditMessage: ((DataSource.Message) -> Void)?
  var onUnsendMessage: ((DataSource.Message) -> Void)?
  var onReply: ((DataSource.Message) -> Void)?
  var composerConfig: InlineComposerConfig?
  var onDeleteMessage: ((DataSource.Message) -> Void)?
  var onReportMessage: ((DataSource.Message) -> Void)?
  var onRestoreFromBackup: (() -> Void)?

  var body: some View {
    ChatCollectionViewRepresentable(
      dataSource: dataSource,
      navigationPath: $navigationPath,
      onMessageLongPress: onMessageLongPress,
      onRequestEmojiPicker: onRequestEmojiPicker,
      onRetryMessage: onRetryMessage,
      onEditMessage: onEditMessage,
      onUnsendMessage: onUnsendMessage,
      onReply: onReply,
      composerConfig: composerConfig,
      onDeleteMessage: onDeleteMessage,
      onReportMessage: onReportMessage,
      onRestoreFromBackup: onRestoreFromBackup
    )
    // Extend the transcript behind the navigation bar and bottom home indicator.
    // ChatCollectionViewController folds view.safeAreaInsets + header overhang +
    // the composer's real position into contentInset so messages flow behind
    // Liquid Glass instead of hard-clipping at the safe area.
    .ignoresSafeArea(.container, edges: [.top, .bottom])
    // One keyboard system: the controller keeps its full-screen bounds and the
    // composer rides `keyboardLayoutGuide`, so keyboard show, hide and the
    // interactive swipe-down move the transcript and composer in the same frames.
    .ignoresSafeArea(.keyboard)
  }
}

private struct ChatCollectionViewRepresentable<DataSource: UnifiedChatDataSource>: UIViewControllerRepresentable {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.chatTranscriptTopInset) private var topOverhangInset
  @Environment(\.chatTranscriptTopBannerInset) private var topBannerInset
  @Environment(\.chatTranscriptBottomInset) private var bottomInset
  #if DEBUG
  @Environment(\.chatPresentationFixtureRecords) private var fixtureRecords
  #endif

  let dataSource: DataSource
    @Binding var navigationPath: CatbirdNavigationPath
  var onMessageLongPress: ((DataSource.Message) -> Void)?
  var onRequestEmojiPicker: ((String) -> Void)?
  var onRetryMessage: ((String) -> Void)?
  var onEditMessage: ((DataSource.Message) -> Void)?
  var onUnsendMessage: ((DataSource.Message) -> Void)?
  var onReply: ((DataSource.Message) -> Void)?
  var composerConfig: InlineComposerConfig?
  var onDeleteMessage: ((DataSource.Message) -> Void)?
  var onReportMessage: ((DataSource.Message) -> Void)?
  var onRestoreFromBackup: (() -> Void)?

  func makeUIViewController(context: Context) -> ChatCollectionViewController<DataSource> {
    let controller = ChatCollectionViewController(
      dataSource: dataSource,
      navigationPath: $navigationPath,
      appState: appState,
      sceneContext: sceneContext
    )
    #if DEBUG
    controller.updateFixtureRecords(fixtureRecords)
    #endif
    controller.updateTranscriptTopInset(max(topOverhangInset, topBannerInset))
    controller.updateTranscriptBottomInset(bottomInset)
    controller.onMessageLongPress = onMessageLongPress
    controller.onRequestEmojiPicker = onRequestEmojiPicker
    controller.onRetryMessage = onRetryMessage
    controller.onEditMessage = onEditMessage
    controller.onUnsendMessage = onUnsendMessage
    controller.onReply = onReply
    controller.updateComposer(config: composerConfig)
    controller.onDeleteMessage = onDeleteMessage
    controller.onReportMessage = onReportMessage
    controller.onRestoreFromBackup = onRestoreFromBackup
    controller.updatePrefetchSceneActivity(isActive: scenePhase == .active)
    return controller
  }

  func updateUIViewController(
    _ controller: ChatCollectionViewController<DataSource>,
    context: Context
  ) {
    controller.updateTranscriptTopInset(max(topOverhangInset, topBannerInset))
    controller.updateTranscriptBottomInset(bottomInset)
    controller.updateNavigationBinding($navigationPath)
    controller.updateAppState(appState)
    controller.updateSceneContext(sceneContext)
    controller.updatePrefetchSceneActivity(isActive: scenePhase == .active)
    #if DEBUG
    controller.updateFixtureRecords(fixtureRecords)
    #endif
    controller.onMessageLongPress = onMessageLongPress
    controller.onRequestEmojiPicker = onRequestEmojiPicker
    controller.onRetryMessage = onRetryMessage
    controller.onEditMessage = onEditMessage
    controller.onUnsendMessage = onUnsendMessage
    controller.onReply = onReply
    controller.updateComposer(config: composerConfig)
    controller.onDeleteMessage = onDeleteMessage
    controller.onReportMessage = onReportMessage
    controller.onRestoreFromBackup = onRestoreFromBackup
  }

  static func dismantleUIViewController(
    _ controller: ChatCollectionViewController<DataSource>,
    coordinator: ()
  ) {
    controller.dismantle()
  }
}
#endif
