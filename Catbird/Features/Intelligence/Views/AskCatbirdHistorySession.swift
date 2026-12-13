import Foundation
import OSLog

/// Sheet-scoped history work. Every store boundary validates the captured session
/// before a result can reach the visible conversation or its history menu.
@MainActor
final class AskCatbirdHistorySession {
  struct Identity: Equatable {
    let accountDID: String
    let context: CopilotContext
    let conversationID: UUID
    let generation = UUID()
  }

  struct Store {
    var latestConversation: (String, CopilotContext) async throws -> CopilotConversation?
    var save: (CopilotConversation) async throws -> Void
    var delete: (UUID, String) async throws -> Void
    var clear: (String) async -> Void
    var summaries: (String, CopilotHistoryFilter) async throws -> [CopilotConversationSummary]
    var conversation: (UUID, String) async throws -> CopilotConversation?

    init(
      latestConversation: @escaping (String, CopilotContext) async throws -> CopilotConversation?,
      save: @escaping (CopilotConversation) async throws -> Void,
      delete: @escaping (UUID, String) async throws -> Void,
      clear: @escaping (String) async -> Void,
      summaries: @escaping (String, CopilotHistoryFilter) async throws -> [CopilotConversationSummary] = { _, _ in [] },
      conversation: @escaping (UUID, String) async throws -> CopilotConversation? = { _, _ in nil }
    ) {
      self.latestConversation = latestConversation
      self.save = save
      self.delete = delete
      self.clear = clear
      self.summaries = summaries
      self.conversation = conversation
    }

    static var live: Self {
      Self(
        latestConversation: { try await CopilotHistoryStore.shared.latestConversation(for: $0, matching: $1) },
        save: { try await CopilotHistoryStore.shared.save($0) },
        delete: { try await CopilotHistoryStore.shared.delete(conversationID: $0, accountDID: $1) },
        clear: { await CopilotHistoryStore.shared.clear(accountDID: $0) },
        summaries: { try await CopilotHistoryStore.shared.summaries(for: $0, filter: $1) },
        conversation: { try await CopilotHistoryStore.shared.conversation(id: $0, accountDID: $1) }
      )
    }
  }

  enum Operation {
    case load
    case save(CopilotConversation, isMigration: Bool)
    case delete
    case deleteConversation(UUID)
    case clear
    case loadSummaries(CopilotHistoryFilter)
    case openConversation(UUID)

    var failurePrefix: String {
      switch self {
      case .load: "Failed to load history"
      case .save(_, let migration): migration ? "Failed to migrate conversation" : "Failed to save conversation"
      case .delete, .deleteConversation: "Failed to delete conversation"
      case .clear: "Failed to clear history"
      case .loadSummaries: "Failed to load conversations"
      case .openConversation: "Failed to open conversation"
      }
    }
  }

  enum Outcome {
    case loaded(CopilotConversation?)
    case mutated(resetConversation: Bool)
    case summaries([CopilotConversationSummary])
    case opened(CopilotConversation?)
    case failed(String)
  }

  private(set) var current: Identity?

  func activate(accountDID: String, context: CopilotContext, conversationID: UUID) {
    current = Identity(accountDID: accountDID, context: context, conversationID: conversationID)
  }

  func invalidate() { current = nil }

  func isCurrent(_ identity: Identity, activeAccountDID: String) -> Bool {
    !Task.isCancelled && current == identity && activeAccountDID == identity.accountDID
  }

  func perform(
    _ operation: Operation, identity: Identity, store: Store,
    activeAccountDID: () -> String
  ) async -> Outcome? {
    guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
    do {
      switch operation {
      case .load:
        let fetched = try await store.latestConversation(identity.accountDID, identity.context)
        guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
        let matching = fetched.flatMap { conversation in
          conversation.accountDID == identity.accountDID
            && conversation.context.matchesHistoryContext(identity.context)
            ? conversation
            : nil
        }
        return .loaded(matching)
      case .save(let conversation, _):
        guard conversation.accountDID == identity.accountDID,
          conversation.id == identity.conversationID, conversation.context == identity.context
        else { return nil }
        try await store.save(conversation)
        guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
        return .mutated(resetConversation: false)
      case .delete:
        try await store.delete(identity.conversationID, identity.accountDID)
        guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
        return .mutated(resetConversation: true)
      case .deleteConversation(let targetID):
        try await store.delete(targetID, identity.accountDID)
        guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
        return .mutated(resetConversation: targetID == identity.conversationID)
      case .clear:
        await store.clear(identity.accountDID)
        guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
        return .mutated(resetConversation: true)
      case .loadSummaries(let filter):
        let fetched = try await store.summaries(identity.accountDID, filter)
        guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
        return .summaries(fetched.filter { $0.accountDID == identity.accountDID })
      case .openConversation(let targetID):
        let fetched = try await store.conversation(targetID, identity.accountDID)
        guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
        if let fetched, fetched.accountDID != identity.accountDID {
          return .failed(
            String(
              localized: "Cannot load conversation from a different account.",
              comment: "Error when loading an Ask Catbird conversation belonging to another account."
            )
          )
        }
        return .opened(fetched)
      }
    } catch {
      guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
      Logger(subsystem: "blue.catbird", category: "AskCatbirdHistorySession")
        .error("\(operation.failurePrefix, privacy: .public): \(error.localizedDescription, privacy: .public)")
      guard
        let message = UserFacingError.message(
          for: error,
          action: String(
            localized: "update Ask Catbird history",
            comment: "Action phrase when an Ask Catbird history operation fails")
        )
      else {
        return nil
      }
      return .failed(message)
    }
  }
}
