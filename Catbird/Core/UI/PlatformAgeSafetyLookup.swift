import Foundation
import Petrel

struct PlatformAgeSafetyStatus: Equatable {
  let tone: CatbirdTone
  let message: String
}

struct PlatformAgeSafetyTarget {
  let did: DID
  let post: ComAtprotoRepoStrongRef?
}

struct PlatformAgeSafetyReport: Identifiable {
  let id = UUID()
  let client: ATProtoClient
  let accountDID: String
  let subject: ComAtprotoModerationCreateReport.InputSubjectUnion
  let description: String
}

struct PlatformAgeSafetyAccountContext {
  let accountDID: String
  let revision: UInt64
  let registrationID: UUID
  let client: ATProtoClient
}

enum PlatformAgeSafetyLookup {
  struct ParsedTarget {
    let actor: String
    let recordKey: String?
  }

  static func parseTarget(_ text: String) throws -> ParsedTarget {
    if text.hasPrefix("at://") {
      return try parseATURI(text)
    }
    if text.contains("://") {
      return try parseHTTPSURL(text)
    }
    let actor = text.hasPrefix("@") ? String(text.dropFirst()) : text
    _ = try ATIdentifier(string: actor)
    return ParsedTarget(actor: actor, recordKey: nil)
  }

  @MainActor
  static func resolveDID(for actor: String, client: ATProtoClient) async throws -> DID {
    let didString: String
    if actor.hasPrefix("did:") {
      didString = actor
    } else {
      didString = try await client.resolveHandleToDID(handle: actor)
    }
    return try DID(didString: didString)
  }

  @MainActor
  static func resolvePostReference(
    did: DID,
    recordKey: String,
    client: ATProtoClient
  ) async throws -> ComAtprotoRepoStrongRef? {
    let uri = try ATProtocolURI(uriString: "at://\(did.didString())/app.bsky.feed.post/\(recordKey)")
    let (code, output) = try await client.app.bsky.feed.getPosts(input: .init(uris: [uri]))
    guard (200..<300).contains(code),
      let post = output?.posts.first(where: { $0.uri == uri && $0.author.did == did })
    else {
      return nil
    }
    return ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
  }

  static func makeReport(
    target: PlatformAgeSafetyTarget,
    post: Bool,
    account: PlatformAgeSafetyAccountContext
  ) -> PlatformAgeSafetyReport {
    let subject: ComAtprotoModerationCreateReport.InputSubjectUnion
    if post, let reference = target.post {
      subject = .comAtprotoRepoStrongRef(reference)
    } else {
      subject = .comAtprotoAdminDefsRepoRef(ComAtprotoAdminDefs.RepoRef(did: target.did))
    }
    let didString = target.did.didString()
    let description: String
    if post {
      description = String(
        localized: "Post by \(didString)",
        comment: "Safety report subject description for a post — variable is author DID."
      )
    } else {
      description = String(
        localized: "Account \(didString)",
        comment: "Safety report subject description for an account — variable is account DID."
      )
    }
    return PlatformAgeSafetyReport(
      client: account.client,
      accountDID: account.accountDID,
      subject: subject,
      description: description
    )
  }

  static var unavailablePostNotice: PlatformAgeSafetyStatus {
    PlatformAgeSafetyStatus(
      tone: .info,
      message: String(
        localized: "This post is unavailable. You can still report, block, or mute its account.",
        comment: "Safety tools status when looked-up post cannot be retrieved."
      )
    )
  }

  static func lookupErrorMessage(resolvedAccount: Bool) -> String {
    if resolvedAccount {
      return String(
        localized: "Couldn’t load this post. You can still report, block, or mute its account.",
        comment: "Safety tools error when post lookup fails after resolving account."
      )
    }
    return String(
      localized: "Couldn’t find this account or post. Check the handle or link and try again.",
      comment: "Safety tools error when handle or post link lookup fails."
    )
  }

  static func actionSuccessNotice(blocked: Bool) -> PlatformAgeSafetyStatus {
    if blocked {
      return PlatformAgeSafetyStatus(
        tone: .success,
        message: String(
          localized: "Account blocked. Manage blocked accounts in Moderation Settings.",
          comment: "Confirmation status after blocking an account in safety tools."
        )
      )
    }
    return PlatformAgeSafetyStatus(
      tone: .success,
      message: String(
        localized: "Account muted. Manage muted accounts in Moderation Settings.",
        comment: "Confirmation status after muting an account in safety tools."
      )
    )
  }

  static var actionErrorMessage: String {
    String(
      localized: "This action could not be completed. Try again.",
      comment: "Error message when block or mute fails in safety tools."
    )
  }

  private static func parseATURI(_ text: String) throws -> ParsedTarget {
    let uri = try ATProtocolURI(uriString: text)
    guard uri.collection == "app.bsky.feed.post", let key = uri.recordKey else {
      throw PreferencesManagerError.invalidData
    }
    _ = try ATIdentifier(string: uri.authority)
    return ParsedTarget(actor: uri.authority, recordKey: key)
  }

  private static func parseHTTPSURL(_ text: String) throws -> ParsedTarget {
    guard let url = URLComponents(string: text),
      url.scheme?.lowercased() == "https",
      url.host?.lowercased() == "bsky.app",
      url.user == nil,
      url.password == nil,
      url.port == nil
    else {
      throw PreferencesManagerError.invalidData
    }
    let path = url.path.split(separator: "/").map(String.init)
    guard path.count == 2 || path.count == 4,
      path[0] == "profile",
      path.count == 2 || path[2] == "post"
    else {
      throw PreferencesManagerError.invalidData
    }
    _ = try ATIdentifier(string: path[1])
    return ParsedTarget(actor: path[1], recordKey: path.count == 4 ? path[3] : nil)
  }
}
