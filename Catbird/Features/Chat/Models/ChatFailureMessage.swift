import CatbirdMLSCore
import Foundation

/// What the user was doing when a chat operation failed.
enum ChatFailureContext: Sendable {
  case startEncryptedChat
  case createEncryptedGroup
  case retryEncryptedGroup
  case cancelEncryptedGroup
  case saveChatDetails
  case leaveChat
  case removeMember
  case addMembers
  case updateHistoryBackup
  case loadMessages
  case loadEncryptedChats
  case markAsRead
  case sendMessage
  case reactToMessage
  case editMessage
  case unsendMessage
  case deleteMessageForMe
  case turnOnEncryptedChat
  case turnOffEncryptedChat
  /// Any other action from a chat's info screen.
  case chatAction
}

/// Plain-language copy for a pending encrypted group creation banner or alert.
struct GroupSetupCopy: Equatable, Sendable {
  let title: String
  let message: String
  /// Allowlisted diagnostic code for collapsed support details, never arbitrary engine text.
  let technicalDetail: String?
}

/// The one place a chat failure becomes text for the user. Error descriptions from the
/// encrypted chat engine are never shown; each failure maps to a plain sentence.
enum ChatFailureMessage {
  static func text(
    for error: Error,
    context: ChatFailureContext,
    pendingStatus: PendingGroupCreationStatus? = nil
  ) -> String {
    if let od1cCopy = WorkspaceOd1cErrorCopy.message(for: error) {
      return od1cCopy
    }
    if let mlsError = error as? MlsError {
      return text(for: mlsError, pendingStatus: pendingStatus) ?? generic(for: context)
    }
    // Bluesky chat errors already carry curated, plain-language descriptions.
    if let chatError = error as? ChatManager.ChatError, let description = chatError.errorDescription {
      return description
    }
    if error is URLError {
      return String(
        localized: "Check your connection and try again.",
        comment: "Error message when a chat operation fails due to network connectivity"
      )
    }
    if let validation = error as? MLSDirectComposeDraftStore.Failure, validation == .invalidText {
      return String(
        localized: "Write a message of up to 1,000 characters.",
        comment: "Validation message when the opening encrypted chat message is empty or exceeds 1,000 characters"
      )
    }
    return generic(for: context)
  }

  /// Text for a person whose encrypted chat capability is not `.capable`, or nil.
  static func text(for capability: MLSChatCapability) -> String? {
    switch capability {
    case .capable: return nil
    case .incapable: return NewConversationKindModel.incapableNotice
    case .unknown: return NewConversationKindModel.unknownNotice
    }
  }

  /// Plain-language fallback copy when an operation fails without an underlying `Error`.
  static func genericText(for context: ChatFailureContext) -> String {
    generic(for: context)
  }

  private static func generic(for context: ChatFailureContext) -> String {
    switch context {
    case .startEncryptedChat:
      return String(
        localized: "Couldn’t start the encrypted chat. Try again.",
        comment: "Generic error when starting a one-to-one encrypted chat fails"
      )
    case .createEncryptedGroup:
      return String(
        localized: "Couldn’t create the encrypted group. Try again.",
        comment: "Generic error when creating an encrypted group chat fails"
      )
    case .retryEncryptedGroup:
      return String(
        localized: "Couldn’t finish setting up the group. Try again.",
        comment: "Generic error when retrying pending encrypted group creation fails"
      )
    case .cancelEncryptedGroup:
      return String(
        localized: "Couldn’t cancel setting up the group. Try again.",
        comment: "Generic error when cancelling pending encrypted group creation fails"
      )
    case .saveChatDetails:
      return String(
        localized: "Couldn’t save the chat’s name and description. Try again.",
        comment: "Generic error when saving an encrypted chat's title or description fails"
      )
    case .leaveChat:
      return String(
        localized: "Couldn’t leave the chat. Try again.",
        comment: "Generic error when leaving an encrypted chat fails"
      )
    case .removeMember:
      return String(
        localized: "Couldn’t remove this person from the group. Only group admins can remove people.",
        comment: "Generic error when removing a member from an encrypted group fails"
      )
    case .addMembers:
      return String(
        localized: "Couldn’t add the selected people to this group. Try again.",
        comment: "Generic error when adding members to an encrypted group fails"
      )
    case .updateHistoryBackup:
      return String(
        localized: "Couldn’t change group history backup. Try again.",
        comment: "Generic error when turning encrypted group history backup on or off fails"
      )
    case .loadMessages:
      return String(
        localized: "Couldn’t load messages. Try again.",
        comment: "Generic error when loading a chat's messages fails"
      )
    case .loadEncryptedChats:
      return String(
        localized: "Couldn’t load encrypted chats. Try again.",
        comment: "Generic error when loading the encrypted conversation list fails"
      )
    case .markAsRead:
      return String(
        localized: "Couldn’t mark the chat as read. Try again.",
        comment: "Generic error when marking an encrypted chat as read fails"
      )
    case .sendMessage:
      return String(
        localized: "Couldn’t send message. Try again.",
        comment: "Generic error when sending an encrypted chat message fails"
      )
    case .reactToMessage:
      return String(
        localized: "Couldn’t update your reaction. Try again.",
        comment: "Generic error when adding or removing a chat message reaction fails"
      )
    case .editMessage:
      return String(
        localized: "Couldn’t edit this message. Try again.",
        comment: "Generic error when editing a sent chat message fails"
      )
    case .unsendMessage:
      return String(
        localized: "Message could not be unsent. Try again.",
        comment: "Generic error when unsending an encrypted chat message fails"
      )
    case .deleteMessageForMe:
      return String(
        localized: "Couldn’t delete this message. Try again.",
        comment: "Generic error when deleting a chat message for the current account fails"
      )
    case .turnOnEncryptedChat:
      return String(
        localized: "Couldn’t turn on encrypted chat. Try again.",
        comment: "Generic error when enabling encrypted chat fails"
      )
    case .turnOffEncryptedChat:
      return String(
        localized: "Couldn’t turn off encrypted chat. Try again.",
        comment: "Generic error when disabling encrypted chat fails"
      )
    case .chatAction:
      return String(
        localized: "Couldn’t finish that. Try again.",
        comment: "Generic error when an action from a chat's info screen fails"
      )
    }
  }

  private static func text(
    for error: MlsError,
    pendingStatus: PendingGroupCreationStatus?
  ) -> String? {
    switch error {
    case .InsufficientPermissions, .RosterUnverified:
      return String(
        localized: "Someone in this chat can’t use encrypted chat yet.",
        comment: "Error when one or more participants lack verified encrypted chat capability"
      )
    case .GroupCreationPending:
      if let pendingStatus {
        return groupSetupCopy(for: pendingStatus).message
      }
      return String(
        localized: "This group is still being set up. You can retry or cancel from the setup banner.",
        comment: "Status message when encrypted group setup is still in progress"
      )
    case .GroupCreationNeedsUserAction:
      if let pendingStatus {
        return groupSetupCopy(for: pendingStatus).message
      }
      return String(
        localized: "This group needs your attention before it can finish setting up. Tap Retry Setup or cancel.",
        comment: "Error when encrypted group setup requires user action"
      )
    case .GroupCreationRejected(let message):
      if let code = trailingErrorCode(in: message),
         let specific = text(forGroupRejectionCode: code)
      {
        return specific
      }
      return String(
        localized: "This group couldn’t be created on the chat server. Try again.",
        comment: "Error when encrypted group setup is rejected"
      )
    case .GroupCreationCancellationUnproven(let message):
      return text(forCancellationUnprovenReason: trailingErrorCode(in: message))
    case .ContextNotInitialized, .ContextClosed, .InvalidContext:
      return String(
        localized: "Encrypted chat isn’t ready on this device yet. Try again in a moment.",
        comment: "Error when the local encrypted chat engine is not initialized yet"
      )
    case .PendingDeviceAccess:
      return pendingDeviceText
    case .InvalidState(let message) where message.contains("ConversationNotAccepted"):
      return String(
        localized: "This chat is waiting to be accepted. You can send messages once it is.",
        comment: "Error when attempting to send into an unaccepted chat request"
      )
    case .InvalidState(let message):
      return serviceRefusalCode(in: message).flatMap { text(forServiceCode: $0) }
    default:
      return nil
    }
  }

  /// Shown when this device has enrolled but another of the account's devices has not
  /// approved it yet. The delivery service refuses every chat this device tries to start.
  static var pendingDeviceText: String {
    String(
      localized: "This device is waiting for approval. On a device that already has your encrypted chats, open Settings > Devices and approve it.",
      comment: "Error when the current device is awaiting approval from another of the account's devices before it can use encrypted chat"
    )
  }

  /// Safe to share in a screenshot. Never show arbitrary engine or server error text.
  static func groupSetupSupportCode(_ code: String?) -> String? {
    switch code {
    case "CreationRequestInFlight", "GroupCreationRetryDeferred",
         "GroupCreationTransportUnavailable", "GroupCreationAdoptionDeferred",
         "CreationStateUnverified", "CreationEntryUnverified",
         "ConversationExistsUnresolved", "CreationAttemptsMayStillCommit",
         "UnverifiableGroupCreationAnswer":
      return code
    default:
      return nil
    }
  }

  /// Extracts a strictly validated refusal token from `PendingGroupCreationStatus.lastServerRefusal`
  /// (e.g. `"401 DeviceNotRegistered"` -> `"DeviceNotRegistered"`, or `"transport"` -> `"transport"`).
  static func serverRefusalCode(in refusal: String?) -> String? {
    guard let raw = refusal?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    if raw == "transport" {
      return "transport"
    }
    let parts = raw.split(separator: " ", omittingEmptySubsequences: true)
    if parts.count == 2,
       parts[0].count == 3,
       parts[0].allSatisfy(\.isASCII),
       parts[0].allSatisfy(\.isNumber),
       let token = validatedPascalCaseCode(String(parts[1]))
    {
      return token
    }
    if parts.count == 1 {
      return validatedPascalCaseCode(String(parts[0]))
    }
    return nil
  }

  /// Translates a pending encrypted group creation status into plain-English copy for the banner
  /// and alert, keeping any allowlisted technical detail tucked behind a disclosure control.
  static func groupSetupCopy(for status: PendingGroupCreationStatus) -> GroupSetupCopy {
    let refusalCode = serverRefusalCode(in: status.lastServerRefusal)
    let errorCode = status.lastErrorCode?.trimmingCharacters(in: .whitespacesAndNewlines)
    let detail = groupSetupTechnicalDetail(for: status)

    // Own-device registration loss: the delivery service refused even checking group state.
    if errorCode == "DeviceNotRegistered" {
      return GroupSetupCopy(
        title: String(
          localized: "This Device Needs to Reconnect",
          comment: "Pending group banner title when this device is not registered with the chat server"
        ),
        message: String(
          localized: "The chat server doesn’t recognize this device right now. Tap Retry Setup to reconnect automatically, or cancel this group.",
          comment: "Pending group banner message when this device is not registered with the chat server"
        ),
        technicalDetail: detail
      )
    }

    if errorCode == "DeviceRevoked" || refusalCode == "DeviceRevoked" || refusalCode == "DeviceTombstoned" {
      return GroupSetupCopy(
        title: String(
          localized: "This Device Was Removed",
          comment: "Pending group banner title when this device was revoked"
        ),
        message: String(
          localized: "This device was removed from your encrypted chats, so it can’t create groups. Cancel this setup and open Settings > Messages > Chat Checkup to set it up again.",
          comment: "Pending group banner message when this device was revoked"
        ),
        technicalDetail: detail
      )
    }

    switch refusalCode {
    case "DevicePendingApproval":
      return GroupSetupCopy(
        title: String(
          localized: "Waiting for Device Approval",
          comment: "Pending group banner title when this device awaits approval"
        ),
        message: String(
          localized: "Approve this device from another one of your devices in Settings > Devices, then tap Retry Setup.",
          comment: "Pending group banner message when this device awaits approval"
        ),
        technicalDetail: detail
      )
    case "DeviceNotRegistered":
      return GroupSetupCopy(
        title: String(
          localized: "Someone Isn’t Ready for Encrypted Chat",
          comment: "Pending group banner title when server reports an unregistered participant or device"
        ),
        message: String(
          localized: "The chat server couldn’t confirm this device or one of the people you invited. Tap Retry Setup to try again, or cancel this group.",
          comment: "Pending group banner message when server reports an unregistered participant or device"
        ),
        technicalDetail: detail
      )
    case "NotAuthorized":
      return GroupSetupCopy(
        title: String(
          localized: "Device Not Allowed Yet",
          comment: "Pending group banner title when this device is not authorized to create groups"
        ),
        message: String(
          localized: "This device isn’t allowed to start encrypted groups yet. Check Settings > Devices, then tap Retry Setup or cancel.",
          comment: "Pending group banner message when this device is not authorized to create groups"
        ),
        technicalDetail: detail
      )
    case "AccountSessionExpired":
      return GroupSetupCopy(
        title: String(
          localized: "Sign In Again to Continue",
          comment: "Pending group banner title when the account session expired"
        ),
        message: String(
          localized: "Your session expired before the group finished setting up. Sign in again, then tap Retry Setup.",
          comment: "Pending group banner message when the account session expired"
        ),
        technicalDetail: detail
      )
    case "BlockedRelationship":
      return GroupSetupCopy(
        title: String(
          localized: "Couldn’t Invite Someone in This Group",
          comment: "Pending group banner title when a block prevents group creation"
        ),
        message: String(
          localized: "Someone you selected can’t be added because of a block setting. Cancel this group and adjust who’s included.",
          comment: "Pending group banner message when a block prevents group creation"
        ),
        technicalDetail: detail
      )
    case "GroupInvitesDisabled", "RequestPolicyDenied":
      return GroupSetupCopy(
        title: String(
          localized: "Someone Isn’t Accepting Group Invites",
          comment: "Pending group banner title when an invitee disabled group invites"
        ),
        message: String(
          localized: "One of the people you selected has encrypted group invites turned off. Cancel this group and adjust who’s included.",
          comment: "Pending group banner message when an invitee disabled group invites"
        ),
        technicalDetail: detail
      )
    case "NotFollowedByRecipient":
      return GroupSetupCopy(
        title: String(
          localized: "Invite Restricted by Privacy Settings",
          comment: "Pending group banner title when an invitee only accepts invites from people they follow"
        ),
        message: String(
          localized: "One of the people you selected only accepts group invites from people they follow. Cancel this group and adjust who’s included.",
          comment: "Pending group banner message when an invitee only accepts invites from people they follow"
        ),
        technicalDetail: detail
      )
    case "RecipientKeysUnavailable":
      return GroupSetupCopy(
        title: String(
          localized: "Someone Isn’t Reachable Right Now",
          comment: "Pending group banner title when a recipient has no active encrypted chat keys"
        ),
        message: String(
          localized: "One of the people you invited doesn’t have a device ready for encrypted chat right now. Try again later or cancel this group.",
          comment: "Pending group banner message when a recipient has no active encrypted chat keys"
        ),
        technicalDetail: detail
      )
    case "CapacityUnavailable", "RateLimited":
      return GroupSetupCopy(
        title: String(
          localized: "Chat Server Is Busy",
          comment: "Pending group banner title when the chat server is busy or rate-limiting"
        ),
        message: String(
          localized: "The encrypted chat server is busy right now. Wait a moment and tap Retry Setup, or cancel.",
          comment: "Pending group banner message when the chat server is busy or rate-limiting"
        ),
        technicalDetail: detail
      )
    case "transport":
      return GroupSetupCopy(
        title: String(
          localized: "Couldn’t Reach the Chat Server",
          comment: "Pending group banner title on network failure"
        ),
        message: String(
          localized: "Check your connection, then tap Retry Setup to finish creating this group or cancel it.",
          comment: "Pending group banner message on network failure"
        ),
        technicalDetail: detail
      )
    default:
      break
    }

    switch errorCode {
    case "GroupCreationTransportUnavailable":
      return GroupSetupCopy(
        title: String(
          localized: "Couldn’t Reach the Chat Server",
          comment: "Pending group banner title when transport is unavailable"
        ),
        message: String(
          localized: "Check your connection, then tap Retry Setup to finish creating this group or cancel it.",
          comment: "Pending group banner message when transport is unavailable"
        ),
        technicalDetail: detail
      )
    case "CreationStateUnverified":
      return GroupSetupCopy(
        title: String(
          localized: "Couldn’t Confirm Group Setup",
          comment: "Pending group banner title when group setup state could not be verified"
        ),
        message: String(
          localized: "Catbird couldn’t confirm with the chat server whether this group was created. Check your connection and tap Retry Setup, or cancel.",
          comment: "Pending group banner message when group setup state could not be verified"
        ),
        technicalDetail: detail
      )
    case "CreationAttemptsMayStillCommit":
      return GroupSetupCopy(
        title: String(
          localized: "Still Waiting on the Chat Server",
          comment: "Pending group banner title when an earlier group creation attempt may still commit"
        ),
        message: String(
          localized: "Your group request may still be finishing on the server. Tap Retry Setup to check again, or wait a few minutes before canceling.",
          comment: "Pending group banner message when an earlier group creation attempt may still commit"
        ),
        technicalDetail: detail
      )
    case "ConversationExistsUnresolved", "CreationEntryUnverified", "UnverifiableGroupCreationAnswer":
      return GroupSetupCopy(
        title: String(
          localized: "Verifying Group Setup",
          comment: "Pending group banner title while verifying server group creation state"
        ),
        message: String(
          localized: "Catbird is checking the server’s response to make sure this group is set up safely. Tap Retry Setup to check again, or cancel.",
          comment: "Pending group banner message while verifying server group creation state"
        ),
        technicalDetail: detail
      )
    default:
      break
    }

    switch status.state {
    case .pendingRetry:
      return GroupSetupCopy(
        title: String(
          localized: "Finishing Group Setup",
          comment: "Pending group banner title when group creation is still retrying"
        ),
        message: String(
          localized: "This encrypted group is still being set up. You can tap Retry Setup now or cancel.",
          comment: "Pending group banner message when group creation is still retrying"
        ),
        technicalDetail: detail
      )
    case .needsUserAction:
      return GroupSetupCopy(
        title: String(
          localized: "Group Setup Needs Attention",
          comment: "Pending group banner title when group setup requires user confirmation"
        ),
        message: String(
          localized: "Catbird couldn’t finish creating this encrypted group automatically. Tap Retry Setup to try again, or cancel.",
          comment: "Pending group banner message when group setup requires user confirmation"
        ),
        technicalDetail: detail
      )
    }
  }

  /// Allowlisted technical summary for collapsed "Details for Support", never raw engine detail.
  private static func groupSetupTechnicalDetail(for status: PendingGroupCreationStatus) -> String? {
    let allowlistedError: String? = {
      guard let raw = status.lastErrorCode?.trimmingCharacters(in: .whitespacesAndNewlines) else {
        return nil
      }
      if let code = groupSetupSupportCode(raw) {
        return code
      }
      return isAllowlistedServiceCode(raw) ? raw : nil
    }()

    let allowlistedRefusal: String? = {
      guard let raw = status.lastServerRefusal?.trimmingCharacters(in: .whitespacesAndNewlines),
            let code = serverRefusalCode(in: raw)
      else {
        return nil
      }
      if code == "transport" {
        return "transport"
      }
      guard isAllowlistedServiceCode(code) else { return nil }
      let parts = raw.split(separator: " ", omittingEmptySubsequences: true)
      if parts.count == 2, parts[0].count == 3, parts[0].allSatisfy(\.isNumber) {
        return "\(parts[0]) \(code)"
      }
      return code
    }()

    switch (allowlistedError, allowlistedRefusal) {
    case let (err?, refusal?):
      return refusal.contains(err) ? refusal : "\(err) (\(refusal))"
    case let (err?, nil):
      return err
    case let (nil, refusal?):
      return refusal
    case (nil, nil):
      return nil
    }
  }

  private static func isAllowlistedServiceCode(_ code: String) -> Bool {
    text(forServiceCode: code) != nil
  }

  private static func validatedPascalCaseCode(_ raw: String) -> String? {
    guard let first = raw.first, first.isUppercase,
          raw.allSatisfy({ $0.isLetter || $0.isNumber })
    else {
      return nil
    }
    return raw
  }

  /// Extracts the trailing PascalCase code from structured engine errors such as
  /// `"group creation <id> rejected: <code>"` or `"cannot cancel group creation <id>: <reason>"`.
  private static func trailingErrorCode(in message: String) -> String? {
    guard let colonRange = message.range(of: ":", options: .backwards) else {
      return nil
    }
    let tail = String(message[colonRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    return validatedPascalCaseCode(tail)
  }

  private static func text(forGroupRejectionCode code: String) -> String? {
    switch code {
    case "DeviceNotRegistered":
      return String(
        localized: "This device or someone you invited isn’t registered for encrypted chat right now. Try again in a moment, or run Settings > Messages > Chat Checkup.",
        comment: "Error when group creation is permanently rejected because a device or invitee is not registered"
      )
    default:
      return text(forServiceCode: code)
    }
  }

  private static func text(forCancellationUnprovenReason reason: String?) -> String {
    switch reason {
    case "CreationAttemptsMayStillCommit":
      return String(
        localized: "Catbird can’t cancel this group yet because the server may still be finishing it. Try canceling again in a few minutes.",
        comment: "Error when canceling group setup is blocked until earlier server attempts expire"
      )
    case "CreationStateUnverified", "UnverifiableGroupCreationAnswer":
      return String(
        localized: "Catbird couldn’t confirm with the server that this group wasn’t created. Check your connection and try canceling again.",
        comment: "Error when canceling group setup could not verify state with the chat server"
      )
    case "DeviceNotRegistered":
      return String(
        localized: "Catbird couldn’t confirm cancellation because the chat server doesn’t recognize this device. Open Settings > Messages > Chat Checkup to reconnect, or try canceling again in a few minutes.",
        comment: "Error when canceling group setup failed because this device is not registered"
      )
    default:
      return String(
        localized: "Catbird couldn’t confirm with the server that this group was canceled yet. Check your connection and try again in a moment.",
        comment: "Generic error when canceling pending group creation could not be proven"
      )
    }
  }

  /// The delivery service's refusal code inside an engine `InvalidState` message.
  ///
  /// The engine passes the service's error name through as the whole message, for example
  /// `Invalid state: RecipientKeysUnavailable`. Anything that is not a single identifier is
  /// engine detail, not a service code.
  static func serviceRefusalCode(in message: String) -> String? {
    var code = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if let range = code.range(of: "Invalid state:") {
      code = String(code[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return validatedPascalCaseCode(code)
  }

  /// Text for a delivery service refusal code, or nil for one the user can do nothing about.
  static func text(forServiceCode code: String) -> String? {
    switch code {
    case "DevicePendingApproval":
      return pendingDeviceText
    case "NotAuthorized":
      return String(
        localized: "This device isn’t allowed to start encrypted chats yet. Check Settings > Devices.",
        comment: "Error when the encrypted chat service refuses this device, usually because it has not been approved yet"
      )
    case "DeviceRevoked":
      return String(
        localized: "This device was removed from your encrypted chats. Open Settings > Messages > Chat Checkup to set it up again.",
        comment: "Error when the current device was revoked from the account's encrypted chat devices"
      )
    case "DeviceTombstoned":
      return String(
        localized: "This device was permanently removed from encrypted chat. Open Settings > Messages > Chat Checkup to set up a fresh device identity.",
        comment: "Error when the current device ID was permanently tombstoned"
      )
    case "DeviceNotRegistered":
      return String(
        localized: "This device isn’t connected to the encrypted chat server right now. Try again in a moment, or open Settings > Messages > Chat Checkup.",
        comment: "Error when the current device is not registered with the encrypted chat service"
      )
    case "DeviceLimitReached":
      return String(
        localized: "You’ve reached the maximum number of encrypted chat devices on this account. Remove an old device in Settings > Devices and try again.",
        comment: "Error when the account has hit the encrypted chat device limit"
      )
    case "AccountSessionExpired":
      return String(
        localized: "Your session expired. Sign in again to use encrypted chat.",
        comment: "Error when the account session used for encrypted chat has expired"
      )
    case "AccountTakedown":
      return String(
        localized: """
          Catbird’s moderators restricted this account, so it can’t use encrypted chat. Your Bluesky account \
          isn’t affected.
          """,
        comment: "Error when Catbird's moderators took the account down and it cannot use encrypted chat"
      )
    case "BlockedRelationship":
      return String(
        localized: "This chat couldn’t be started because of a block setting with someone you selected.",
        comment: "Error when a block relationship prevents starting an encrypted chat or group"
      )
    case "GroupInvitesDisabled":
      return String(
        localized: "Someone you selected has encrypted group invites turned off.",
        comment: "Error when an invitee disabled encrypted group invitations"
      )
    case "NotFollowedByRecipient":
      return String(
        localized: "Someone you selected only accepts invites from people they follow.",
        comment: "Error when an invitee restricts encrypted invites to people they follow"
      )
    case "InvitationLimitReached":
      return String(
        localized: "You’ve reached the limit for pending group invitations. Try again later.",
        comment: "Error when the account has too many pending group invitations"
      )
    case "ForeignConversationCreation":
      return String(
        localized: "That group setup ID was already used on the server. Try creating the group again.",
        comment: "Error when a group creation UUID collides with an existing server conversation"
      )
    case "RecipientKeysUnavailable":
      return String(
        localized: "This person’s encrypted chat isn’t reachable right now. Try again later.",
        comment: "Error when the recipient has no device ready to receive a new encrypted chat"
      )
    case "RecipientNotReady":
      return String(
        localized: "Waiting for another member to join before messages can be sent.",
        comment: "Error when sending to an encrypted chat that does not have another active member device yet"
      )
    case "RequestPolicyDenied":
      return String(
        localized: "This person isn’t accepting encrypted chat requests from you.",
        comment: "Error when the recipient's message settings refuse a new encrypted chat request"
      )
    case "RecipientAuthorityUnsupported":
      return String(
        localized: "This person’s encrypted chat server can’t take requests from yours yet.",
        comment: "Error when the recipient's encrypted chat home server is not supported"
      )
    case "ExistingDirect":
      return String(
        localized: "You already have an encrypted chat with this person.",
        comment: "Error when a one-to-one encrypted chat with this person already exists"
      )
    case "CapacityUnavailable", "RateLimited":
      return String(
        localized: "Encrypted chat is busy right now. Try again in a moment.",
        comment: "Error when the encrypted chat service is temporarily unavailable or rate limiting"
      )
    case "CutoverRequired", "ProtocolUpgradeRequired":
      return String(
        localized: "Encrypted chat requests aren’t available right now. Update Catbird or try again later.",
        comment: "Error when the encrypted chat service is not accepting new chat requests or needs a newer app"
      )
    case "StaleCoordinates":
      return String(
        localized: "This conversation’s membership or encryption state changed. Please wait a moment and try again.",
        comment: "Error when a chat action fails because local conversation coordinates are behind the server"
      )
    case "NotAMember", "MemberRemoved":
      return String(
        localized: "You’re no longer a member of this group.",
        comment: "Error when a chat action fails because the user was removed from the group"
      )
    case "ConversationClosed":
      return String(
        localized: "This conversation is closed.",
        comment: "Error when a chat action fails because the conversation has been closed"
      )
    default:
      return nil
    }
  }

  /// Identifies the delivery service's `RecipientNotReady` refusal, returned when an
  /// encrypted chat has no other active member leaf yet (for example, a solo group or
  /// a group whose invited contacts haven't redeemed their invite link).
  static func isRecipientNotReady(_ error: Error) -> Bool {
    if case let MlsError.InvalidState(message) = error {
      if serviceRefusalCode(in: message) == "RecipientNotReady" {
        return true
      }
      return message.lowercased().contains("recipientnotready")
    }
    return String(describing: error).lowercased().contains("recipientnotready")
  }
}
