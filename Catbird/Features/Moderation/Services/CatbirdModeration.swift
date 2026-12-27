import CatbirdMLSCore
import Foundation
import Petrel

/// Catbird's own moderation service: an Ozone instance the operator runs.
///
/// Encrypted chats and Circles are reported here, never to Bluesky. Like
/// Signal, a report carries ids only: who reported, who sent it, which
/// conversation or Circle, which message or post, when, and a reason category.
/// It never carries message text, post text, media or keys, and the report
/// sheets have no free-text box. The operator acts on accounts: a takedown in
/// Ozone locks the account out of encrypted chat (mls-ds) and Circles
/// (circle-appview). Public Bluesky posts keep going to Bluesky's moderation.
enum CatbirdModeration {
  /// The `moderation.catbird.blue` account, which runs the Ozone labeler at
  /// `ozone.catbird.blue`. Nest forwards private reports to it only when its
  /// `MODERATION_LABELER_DID` setting names the same account.
  static let serviceDID: String? = "did:plc:mft43fafzctumiclpx7l7ux4#atproto_labeler"

  /// Shown at the top of every encrypted chat or Circle report sheet.
  static var whatIsShared: String {
    String(
      localized: "Catbird will see who sent this and when, not what it said. Reports never include message or post content.",
      comment: "Explanation on encrypted chat and Circle report sheets of what a report shares with Catbird."
    )
  }

  static var notConfigured: String {
    String(
      localized: "Reporting isn’t available yet. You can still block this account.",
      comment: "Error on an encrypted chat or Circle report sheet when Catbird's moderation service is not configured."
    )
  }

  static var sent: String {
    String(
      localized: "Report sent to Catbird.",
      comment: "Confirmation after an encrypted chat or Circle report is sent."
    )
  }

  // MARK: - Taken-down accounts

  /// True when encrypted chat or Circles refused this account because Catbird's
  /// moderators took it down in Ozone. mls-ds answers `AccountTakedown`; the
  /// Circle AppView's refusal becomes `CircleError.accountRestricted`.
  static func isAccountRestricted(_ error: any Error) -> Bool {
    if let circleError = error as? CircleError {
      return circleError == .accountRestricted
    }
    if let mlsError = error as? MlsError, case .InvalidState(let message) = mlsError {
      return ChatFailureMessage.serviceRefusalCode(in: message) == "AccountTakedown"
    }
    return false
  }

  static var restrictedTitle: String {
    String(
      localized: "Your account is restricted",
      comment: """
        Title of the notice shown when Catbird's moderators restricted the account from encrypted chat and \
        Circles.
        """
    )
  }

  static var restrictedMessage: String {
    String(
      localized: """
        Catbird’s moderators restricted this account, so it can’t use encrypted chat or Circles. Your Bluesky \
        account isn’t affected.
        """,
      comment: "Notice shown when Catbird's moderators restricted the account from encrypted chat and Circles."
    )
  }

  static var appealExplanation: String {
    String(
      localized: """
        Your appeal goes to Catbird’s moderators with your account name. If they lift the restriction, \
        encrypted chat and Circles work again.
        """,
      comment: "Footer on the appeal sheet for an account restricted by Catbird's moderators."
    )
  }

  static var appealSent: String {
    String(
      localized: """
        Catbird’s moderators will review your appeal. If they lift the restriction, encrypted chat and Circles \
        work again.
        """,
      comment: "Confirmation after an appeal to Catbird's moderators is sent."
    )
  }

  static var alreadyAppealed: String {
    String(
      localized: "You’ve already appealed, and Catbird’s moderators haven’t finished reviewing it yet.",
      comment: "Error when the account already has an open appeal with Catbird's moderators."
    )
  }

  static var appealUnavailable: String {
    String(
      localized: "Appeals aren’t available yet. Try again later.",
      comment: "Error on the appeal sheet when Catbird's moderation service is not configured."
    )
  }

  /// One encrypted chat message, or the whole conversation when no message
  /// is named. Ids only, through the chat lexicon's ref types, which Ozone
  /// stores without fetching anything.
  static func chatSubject(
    senderDID: String, conversationID: String, messageID: String?
  ) throws -> ComAtprotoModerationCreateReport.InputSubjectUnion {
    let did = try DID(didString: senderDID)
    if let messageID, !messageID.isEmpty {
      let ref = ChatBskyConvoDefs.MessageRef(did: did, convoId: conversationID, messageId: messageID)
      return .unexpected(.record(ref))
    }
    let ref = ChatBskyConvoDefs.ConvoRef(did: did, convoId: conversationID)
    return .unexpected(.record(ref))
  }

  /// A Circle post, by URI and CID only.
  static func circlePostSubject(
    uri: ATProtocolURI, cid: CIDString
  ) -> ComAtprotoModerationCreateReport.InputSubjectUnion {
    .comAtprotoRepoStrongRef(ComAtprotoRepoStrongRef(uri: uri, cid: cid))
  }

  /// The report's `reason` field for a Circle post: which Circle, nothing else.
  static func circleReason(space: String) -> String {
    "Catbird Circle report. Circle: \(space)"
  }

  /// The report's `reason` field for an encrypted chat: a fixed label, nothing else.
  static let chatReason = "Catbird encrypted chat report"

  static func reasonType(for reason: CircleReportReason) -> ComAtprotoModerationDefs.ReasonType {
    switch reason {
    case .spam: return .comatprotomoderationdefsreasonspam
    case .abuse: return .comatprotomoderationdefsreasonrude
    case .other: return .comatprotomoderationdefsreasonother
    }
  }
}
