#if DEBUG && os(iOS)
  import Foundation
  import Petrel
  import SwiftUI

  /// The share sheet with fixed chats and no network. Sends only report what they would have done.
  ///
  /// `--share-no-chats` lists nothing, `--share-encrypted-closed` leaves the encrypted session
  /// closed, and `--share-chats-failed` starts with Bluesky chats that didn't load. A message
  /// containing "fail" fails to send, and a search containing "fail" fails.
  @MainActor
  struct PostShareUIFixture: View {
    @State private var model: PostShareModel
    @State private var directory: PostShareDirectory
    @State private var people: ShareRecipientSelectionModel
    private let onQuickAction: (PostShareQuickAction) -> Void
    private let onDone: () -> Void

    init(
      sceneID: UUID,
      report: @escaping @MainActor (String) -> Void,
      onQuickAction: @escaping (PostShareQuickAction) -> Void,
      onDone: @escaping () -> Void
    ) {
      let arguments = ProcessInfo.processInfo.arguments
      let isEncryptedClosed = arguments.contains("--share-encrypted-closed")
      let targets =
        arguments.contains("--share-no-chats")
        ? [] : Self.targets.filter { !isEncryptedClosed || !$0.isEncrypted }
      let directory = PostShareDirectory(targets: targets, encrypted: isEncryptedClosed ? .closed : .ready)
      if arguments.contains("--share-chats-failed") {
        directory.setBluesky([])
        directory.didFailBluesky = true
      }
      _model = State(initialValue: Self.makeModel(report: report))
      _directory = State(initialValue: directory)
      _people = State(
        initialValue: ShareRecipientSelectionModel(
          accountDID: SocialActionsFixtureData.viewerDID,
          originSceneID: sceneID,
          isOriginValid: { true },
          search: { query in
            if query.localizedCaseInsensitiveContains("fail") { throw URLError(.notConnectedToInternet) }
            return [SocialActionsFixtureData.post.author]
          },
          resolve: { _ in "fixture-new-chat" }
        ))
      self.onQuickAction = onQuickAction
      self.onDone = onDone
    }

    var body: some View {
      PostShareSheet(
        model: model,
        directory: directory,
        people: people,
        quickActions: PostShareQuickAction.allCases,
        showEncryptedChats: {
          directory.setEncrypted(Self.targets.filter(\.isEncrypted))
          directory.setEncryptedState(.ready)
        },
        reloadBlueskyChats: {
          directory.setBluesky(Self.targets.filter { !$0.isEncrypted })
          directory.didFailBluesky = false
        },
        onQuickAction: onQuickAction,
        onDone: onDone
      )
    }

    static func makeModel(report: @escaping @MainActor (String) -> Void) -> PostShareModel {
      func attempt(_ note: String) async throws {
        try await Task.sleep(for: .milliseconds(400))
        if note.localizedCaseInsensitiveContains("fail") {
          throw PostShareSendError(message: "Fixture send failed.")
        }
      }
      return PostShareModel(
        services: PostShareModel.Services(
          isOriginValid: { true },
          isOnline: { true },
          sendBluesky: { _, note in try await attempt(note) },
          encryptedBody: { $0 },
          sendEncrypted: { _, _, body in try await attempt(body) },
          resolvePerson: { _ in "fixture-new-chat" },
          failureMessage: { $0.localizedDescription },
          announce: { announcement in
            switch announcement {
            case .sent(let target, _): report("Sent to \(target.title)")
            case .sentBatch(let targets): report("Sent to \(targets.count) chats")
            case .failed(let target, _, _): report("Not sent to \(target.title)")
            case .failedBatch(let failedTargets, _, _, _):
              if failedTargets.count == 1, let target = failedTargets.first {
                report("Not sent to \(target.title)")
              } else {
                report("Not sent to \(failedTargets.count) chats")
              }
            }
          }
        ))
    }

    static let targets: [PostShareTarget] = [
      encrypted("maya", "Maya Okafor"),
      bluesky("theo", "Theo Lindqvist"),
      encryptedGroup("birders", "Saturday Birders", members: ["Ines Duarte", "Sam Whitlock", "Priya Nair"]),
      bluesky("ines", "Ines Duarte"),
      blueskyGroup("zine", "Zine Table", members: ["Theo Lindqvist", "Lou Becker"]),
      bluesky("lou", "Lou Becker"),
      encrypted("sam", "Sam Whitlock"),
      bluesky("priya", "Priya Nair"),
      bluesky("wren", "Wren Castellanos-Abernathy"),
      bluesky("jun", "Jun Mori"),
      encryptedGroup("printshop", "Print Shop", members: ["Lou Becker", "Jun Mori"]),
      bluesky("ada", "Ada Voss")
    ]

    private static func handle(_ name: String) -> String {
      (name.split(separator: " ").first.map(String.init) ?? name).lowercased() + ".test"
    }

    private static func member(_ name: String) -> MLSParticipantViewModel {
      MLSParticipantViewModel(
        id: "did:plc:fixture\(handle(name).dropLast(5))", handle: handle(name), displayName: name, avatarURL: nil)
    }

    private static func bluesky(_ id: String, _ name: String) -> PostShareTarget {
      let member = Self.member(name)
      return PostShareTarget(
        route: .bluesky(conversationID: id), title: name, subtitle: "@\(member.handle)",
        avatar: .person(url: nil, displayName: name, handle: member.handle, did: member.id, labels: nil),
        lastActivity: nil, searchTerms: [member.handle], directRecipientDID: member.id)
    }

    private static func blueskyGroup(_ id: String, _ title: String, members: [String]) -> PostShareTarget {
      PostShareTarget(
        route: .bluesky(conversationID: id), title: title, subtitle: "\(members.count + 1) members",
        avatar: .group(members.map(member), imageData: nil), lastActivity: nil, searchTerms: members)
    }

    private static func encrypted(_ id: String, _ name: String) -> PostShareTarget {
      let member = Self.member(name)
      return PostShareTarget(
        route: .encrypted(conversationID: id), title: name, subtitle: "Encrypted chat",
        avatar: .person(url: nil, displayName: name, handle: member.handle, did: member.id, labels: nil),
        lastActivity: nil, searchTerms: [member.handle])
    }

    private static func encryptedGroup(_ id: String, _ title: String, members: [String]) -> PostShareTarget {
      PostShareTarget(
        route: .encrypted(conversationID: id), title: title, subtitle: "Encrypted group",
        avatar: .group(members.map(member), imageData: nil), lastActivity: nil, searchTerms: members)
    }
  }
#endif
