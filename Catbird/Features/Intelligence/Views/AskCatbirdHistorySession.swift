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
    var conversations: (String) async throws -> [CopilotConversation]
    var save: (CopilotConversation) async throws -> Void
    var delete: (UUID, String) async throws -> Void
    var clear: (String) async -> Void
    var summaries: (String, CopilotHistoryFilter) async throws -> [CopilotConversationSummary]
    var conversation: (UUID, String) async throws -> CopilotConversation?

    init(
      conversations: @escaping (String) async throws -> [CopilotConversation],
      save: @escaping (CopilotConversation) async throws -> Void,
      delete: @escaping (UUID, String) async throws -> Void,
      clear: @escaping (String) async -> Void,
      summaries: @escaping (String, CopilotHistoryFilter) async throws -> [CopilotConversationSummary] = { _, _ in [] },
      conversation: @escaping (UUID, String) async throws -> CopilotConversation? = { _, _ in nil }
    ) {
      self.conversations = conversations
      self.save = save
      self.delete = delete
      self.clear = clear
      self.summaries = summaries
      self.conversation = conversation
    }

    static var live: Self {
      Self(
        conversations: { try await CopilotHistoryStore.shared.conversations(for: $0) },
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

    var actionPhrase: String {
      switch self {
      case .load:
        String(localized: "load history", comment: "Action phrase when loading Ask Catbird history fails")
      case .save(_, let migration):
        migration
          ? String(localized: "migrate this conversation", comment: "Action phrase when migrating an Ask Catbird conversation fails")
          : String(localized: "save this conversation", comment: "Action phrase when saving an Ask Catbird conversation fails")
      case .delete, .deleteConversation:
        String(localized: "delete this conversation", comment: "Action phrase when deleting an Ask Catbird conversation fails")
      case .clear:
        String(localized: "clear history", comment: "Action phrase when clearing Ask Catbird history fails")
      case .loadSummaries:
        String(localized: "load conversations", comment: "Action phrase when loading Ask Catbird conversation summaries fails")
      case .openConversation:
        String(localized: "open this conversation", comment: "Action phrase when opening an Ask Catbird conversation fails")
      }
    }
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "AskCatbirdHistory")

  enum Outcome {
    case loaded([CopilotConversation], resetConversation: Bool)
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
      case .load: break
      case .save(let conversation, _):
        guard conversation.accountDID == identity.accountDID,
          conversation.id == identity.conversationID, conversation.context == identity.context else { return nil }
        try await store.save(conversation)
      case .delete:
        try await store.delete(identity.conversationID, identity.accountDID)
      case .deleteConversation(let targetID):
        try await store.delete(targetID, identity.accountDID)
      case .clear:
        await store.clear(identity.accountDID)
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
      guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
      if case .clear = operation { return .loaded([], resetConversation: true) }
      let all = try await store.conversations(identity.accountDID)
      guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
      let matching = all.filter {
        $0.accountDID == identity.accountDID && $0.context.matchesHistoryContext(identity.context)
      }
      let shouldReset: Bool
      switch operation {
      case .delete:
        shouldReset = true
      case .deleteConversation(let targetID):
        shouldReset = targetID == identity.conversationID
      default:
        shouldReset = false
      }
      return .loaded(matching, resetConversation: shouldReset)
    } catch {
      guard isCurrent(identity, activeAccountDID: activeAccountDID()) else { return nil }
      Self.logger.error("\(operation.failurePrefix, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return UserFacingError.message(for: error, action: operation.actionPhrase).map { .failed($0) }
    }
  }
}
