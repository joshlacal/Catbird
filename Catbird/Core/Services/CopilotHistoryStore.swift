import CryptoKit
import Foundation
import GRDB
import OSLog

/// Pure Foundation text sanitizer for FTS5 indexing and history list previews.
/// Strips internal `[[catbird-entity:...]]` tokens and Markdown syntax without
/// pulling UI dependencies into the storage actor.
enum CopilotHistoryTextSanitizer {
    static func plainIndexText(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var cleaned = text.replacingOccurrences(
            of: #"\[\[catbird-entity:[^\]]*\]\]"#,
            with: " ",
            options: .regularExpression
        )
        // Markdown links [label](destination) -> label
        cleaned = cleaned.replacingOccurrences(
            of: #"\[([^\]]+)\]\([^)]+\)"#,
            with: "$1",
            options: .regularExpression
        )
        // Code fences and inline code backticks
        cleaned = cleaned.replacingOccurrences(
            of: #"```[^\n]*\n?"#,
            with: " ",
            options: .regularExpression
        )
        cleaned = cleaned.replacingOccurrences(of: "`", with: "")
        // Line-start headings, blockquotes, list markers, and horizontal rules
        cleaned = cleaned.replacingOccurrences(
            of: #"(?m)^\s*(?:#{1,6}\s+|>\s?|[-*+•]\s+|\d+[.)]\s+|[-*_]{3,}\s*$)"#,
            with: "",
            options: .regularExpression
        )
        // Emphasis / strikethrough markers
        cleaned = cleaned.replacingOccurrences(of: "**", with: "")
        cleaned = cleaned.replacingOccurrences(of: "__", with: "")
        cleaned = cleaned.replacingOccurrences(of: "~~", with: "")
        // Collapse whitespace
        cleaned = cleaned.replacingOccurrences(
            of: #"\s+"#,
            with: " ",
            options: .regularExpression
        )
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func truncated(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let idx = text.index(text.startIndex, offsetBy: max(1, limit))
        return String(text[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// Converts arbitrary user search input into a safe FTS5 MATCH expression using
    /// quoted prefix tokens so punctuation and unbalanced quotes never throw SQLite syntax errors.
    static func ftsMatchQuery(for rawQuery: String) -> String? {
        var tokens: [String] = []
        var current = ""
        for scalar in rawQuery.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        guard !tokens.isEmpty else { return nil }
        return tokens.prefix(12).map { "\"\($0)\"*" }.joined(separator: " ")
    }
}

/// Persistent per-account GRDB SQLite store for Ask Catbird conversations.
///
/// Each account DID receives an isolated WAL-mode database under
/// `Application Support/Catbird/CopilotHistory/<sha256Prefix16(did)>.sqlite`
/// with FTS5 full-text search (indexing prompts, assistant plain text, and context
/// titles only — never raw untrusted evidence JSON), a 200-conversation LRU cap,
/// non-latest evidence pruning, and atomic idempotent migration from v1 `UserDefaults`.
actor CopilotHistoryStore {
    static let shared = CopilotHistoryStore()
    static let maximumConversationsPerAccount = 200

    private let logger = Logger(subsystem: "blue.catbird", category: "CopilotHistoryStore")
    private let baseDirectory: URL
    private let ownsTempDirectory: Bool
    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var pools: [String: DatabasePool] = [:]

    init(baseDirectory: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let baseDirectory {
            self.baseDirectory = baseDirectory
            self.ownsTempDirectory = false
        } else if defaults !== UserDefaults.standard {
            // Isolate unit tests that construct CopilotHistoryStore(defaults: customSuite)
            // without an explicit baseDirectory from production Application Support.
            self.baseDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("CatbirdCopilotHistoryTests-\(UUID().uuidString)", isDirectory: true)
            self.ownsTempDirectory = true
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport
                .appendingPathComponent("Catbird", isDirectory: true)
                .appendingPathComponent("CopilotHistory", isDirectory: true)
            self.ownsTempDirectory = false
        }
    }

    deinit {
        for pool in pools.values {
            try? pool.close()
        }
        if ownsTempDirectory {
            try? FileManager.default.removeItem(at: baseDirectory)
        }
    }

    // MARK: - Public API

    func conversations(for accountDID: String) async throws -> [CopilotConversation] {
        guard !accountDID.isEmpty else { return [] }
        try await migrateV1IfNeeded(for: accountDID)
        let pool = try openPool(for: accountDID)
        return try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, account_did, context_json, updated_at
                    FROM copilot_conversations
                    WHERE account_did = ?
                    ORDER BY updated_at DESC, id DESC
                    """,
                arguments: [accountDID]
            )
            let decoder = JSONDecoder()
            return try rows.map { row in
                try Self.decodeConversation(from: row, in: db, decoder: decoder)
            }
        }
    }

    func summaries(
        for accountDID: String,
        filter: CopilotHistoryFilter = .all,
        limit: Int = 200
    ) async throws -> [CopilotConversationSummary] {
        guard !accountDID.isEmpty else { return [] }
        try await migrateV1IfNeeded(for: accountDID)
        let clampedLimit = max(1, min(limit, Self.maximumConversationsPerAccount))
        let pool = try openPool(for: accountDID)

        return try await pool.read { db in
            switch filter {
            case .all:
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, account_did, context_kind, context_title, title, snippet,
                               turn_count, last_route, updated_at
                        FROM copilot_conversations
                        WHERE account_did = ?
                        ORDER BY updated_at DESC, id DESC
                        LIMIT ?
                        """,
                    arguments: [accountDID, clampedLimit]
                )
                return rows.compactMap(Self.decodeSummary(from:))

            case .kind(let kind):
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, account_did, context_kind, context_title, title, snippet,
                               turn_count, last_route, updated_at
                        FROM copilot_conversations
                        WHERE account_did = ? AND context_kind = ?
                        ORDER BY updated_at DESC, id DESC
                        LIMIT ?
                        """,
                    arguments: [accountDID, kind.rawValue, clampedLimit]
                )
                return rows.compactMap(Self.decodeSummary(from:))

            case .matchingContext(let targetContext):
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, account_did, context_kind, context_title, context_json,
                               title, snippet, turn_count, last_route, updated_at
                        FROM copilot_conversations
                        WHERE account_did = ? AND context_kind = ? AND context_key = ?
                        ORDER BY updated_at DESC, id DESC
                        LIMIT ?
                        """,
                    arguments: [accountDID, targetContext.kind.rawValue, targetContext.contextKey, clampedLimit]
                )
                let decoder = JSONDecoder()
                return rows.compactMap { row -> CopilotConversationSummary? in
                    guard let contextData: Data = row["context_json"],
                          let storedContext = try? decoder.decode(CopilotContext.self, from: contextData),
                          storedContext.matchesHistoryContext(targetContext) else {
                        return nil
                    }
                    return Self.decodeSummary(from: row)
                }

            case .search(let rawQuery, let kind):
                let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    let fallbackRows: [Row]
                    if let kind {
                        fallbackRows = try Row.fetchAll(
                            db,
                            sql: """
                                SELECT id, account_did, context_kind, context_title, title, snippet,
                                       turn_count, last_route, updated_at
                                FROM copilot_conversations
                                WHERE account_did = ? AND context_kind = ?
                                ORDER BY updated_at DESC, id DESC
                                LIMIT ?
                                """,
                            arguments: [accountDID, kind.rawValue, clampedLimit]
                        )
                    } else {
                        fallbackRows = try Row.fetchAll(
                            db,
                            sql: """
                                SELECT id, account_did, context_kind, context_title, title, snippet,
                                       turn_count, last_route, updated_at
                                FROM copilot_conversations
                                WHERE account_did = ?
                                ORDER BY updated_at DESC, id DESC
                                LIMIT ?
                                """,
                            arguments: [accountDID, clampedLimit]
                        )
                    }
                    return fallbackRows.compactMap(Self.decodeSummary(from:))
                }

                guard let ftsQuery = CopilotHistoryTextSanitizer.ftsMatchQuery(for: trimmed) else {
                    return []
                }

                let rows: [Row]
                if let kind {
                    rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT c.id, c.account_did, c.context_kind, c.context_title, c.title,
                                   c.snippet, c.turn_count, c.last_route, c.updated_at
                            FROM copilot_conversations c
                            INNER JOIN copilot_search_fts f ON f.conversation_id = c.id
                            WHERE c.account_did = ? AND c.context_kind = ? AND copilot_search_fts MATCH ?
                            ORDER BY c.updated_at DESC, c.id DESC
                            LIMIT ?
                            """,
                        arguments: [accountDID, kind.rawValue, ftsQuery, clampedLimit]
                    )
                } else {
                    rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT c.id, c.account_did, c.context_kind, c.context_title, c.title,
                                   c.snippet, c.turn_count, c.last_route, c.updated_at
                            FROM copilot_conversations c
                            INNER JOIN copilot_search_fts f ON f.conversation_id = c.id
                            WHERE c.account_did = ? AND copilot_search_fts MATCH ?
                            ORDER BY c.updated_at DESC, c.id DESC
                            LIMIT ?
                            """,
                        arguments: [accountDID, ftsQuery, clampedLimit]
                    )
                }
                return rows.compactMap(Self.decodeSummary(from:))
            }
        }
    }

    func conversation(id: UUID, accountDID: String) async throws -> CopilotConversation? {
        guard !accountDID.isEmpty else { return nil }
        try await migrateV1IfNeeded(for: accountDID)
        let pool = try openPool(for: accountDID)
        return try await pool.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT id, account_did, context_json, updated_at
                    FROM copilot_conversations
                    WHERE id = ? AND account_did = ?
                    """,
                arguments: [id.uuidString, accountDID]
            ) else {
                return nil
            }
            return try Self.decodeConversation(from: row, in: db, decoder: JSONDecoder())
        }
    }

    func save(_ conversation: CopilotConversation) async throws {
        guard !conversation.accountDID.isEmpty else { return }
        try await migrateV1IfNeeded(for: conversation.accountDID)
        let compacted = compactForPersistence(conversation)
        let prepared = try prepareWriteRecord(for: compacted)
        let pool = try openPool(for: conversation.accountDID)

        try await pool.write { db in
            try Self.upsertPreparedRecord(prepared, in: db, insertOrIgnore: false)
            try Self.pruneLRU(accountDID: conversation.accountDID, in: db)
        }
    }

    func delete(conversationID: UUID, accountDID: String) async throws {
        guard !accountDID.isEmpty else { return }
        try await migrateV1IfNeeded(for: accountDID)
        let pool = try openPool(for: accountDID)
        let idString = conversationID.uuidString
        try await pool.write { db in
            try db.execute(
                sql: "DELETE FROM copilot_search_fts WHERE conversation_id = ?",
                arguments: [idString]
            )
            try db.execute(
                sql: "DELETE FROM copilot_conversations WHERE id = ? AND account_did = ?",
                arguments: [idString, accountDID]
            )
        }
    }

    func clear(accountDID: String) {
        guard !accountDID.isEmpty else { return }
        if let existing = pools.removeValue(forKey: accountDID) {
            try? existing.close()
        }
        let dbURL = databaseURL(for: accountDID)
        let fileManager = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            let candidate = URL(fileURLWithPath: dbURL.path + suffix)
            if fileManager.fileExists(atPath: candidate.path) {
                try? fileManager.removeItem(at: candidate)
            }
        }
        defaults.removeObject(forKey: legacyKey(accountDID))
        defaults.removeObject(forKey: migratedKey(accountDID))
    }

    // MARK: - v1 -> v2 Migration

    private func migrateV1IfNeeded(for accountDID: String) async throws {
        let sentinelKey = migratedKey(accountDID)
        guard !defaults.bool(forKey: sentinelKey) else { return }
        let v1Key = legacyKey(accountDID)
        guard let legacyData = defaults.data(forKey: v1Key) else { return }

        // Corrupt v1 JSON MUST throw without removing the v1 key or setting the sentinel.
        let legacyConversations = try decoder.decode([CopilotConversation].self, from: legacyData)
        let preparedRecords = try legacyConversations.map { conversation in
            let normalized = CopilotConversation(
                id: conversation.id,
                accountDID: conversation.accountDID.isEmpty ? accountDID : conversation.accountDID,
                context: conversation.context,
                turns: conversation.turns,
                updatedAt: conversation.updatedAt
            )
            return try prepareWriteRecord(for: compactForPersistence(normalized))
        }

        let pool = try openPool(for: accountDID)
        try await pool.write { db in
            for record in preparedRecords {
                try Self.upsertPreparedRecord(record, in: db, insertOrIgnore: true)
            }
            try Self.pruneLRU(accountDID: accountDID, in: db)
        }

        // Only mark migrated and remove v1 blob AFTER SQLite commits cleanly.
        defaults.set(true, forKey: sentinelKey)
        defaults.removeObject(forKey: v1Key)
    }

    // MARK: - Pool Lifecycle & Schema

    private func openPool(for accountDID: String) throws -> DatabasePool {
        if let cached = pools[accountDID] { return cached }
        return try GRDBSuspensionCoordinator.withResumedDatabaseAccess {
            let pool = try createPool(for: accountDID)
            pools[accountDID] = pool
            return pool
        }
    }

    private func createPool(for accountDID: String) throws -> DatabasePool {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }
        applyFileProtection(to: baseDirectory)

        let dbURL = databaseURL(for: accountDID)
        var config = Configuration()
        config.journalMode = .wal
        config.busyMode = .timeout(5)
        config.observesSuspensionNotifications = true
        config.foreignKeysEnabled = true

        let pool = try DatabasePool(path: dbURL.path, configuration: config)
        try pool.write { db in
            try Self.createSchema(in: db)
        }
        applyFileProtection(to: dbURL)
        return pool
    }

    private static func createSchema(in db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS copilot_conversations (
                id TEXT PRIMARY KEY NOT NULL,
                account_did TEXT NOT NULL,
                context_kind TEXT NOT NULL,
                context_key TEXT NOT NULL,
                context_title TEXT NOT NULL,
                context_json BLOB NOT NULL,
                title TEXT NOT NULL,
                snippet TEXT NOT NULL,
                turn_count INTEGER NOT NULL,
                last_route TEXT,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            )
            """)
        try db.execute(sql: """
            CREATE INDEX IF NOT EXISTS idx_copilot_conversations_account_updated
            ON copilot_conversations(account_did, updated_at DESC)
            """)
        try db.execute(sql: """
            CREATE INDEX IF NOT EXISTS idx_copilot_conversations_account_context
            ON copilot_conversations(account_did, context_kind, context_key, updated_at DESC)
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS copilot_turns (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT NOT NULL REFERENCES copilot_conversations(id) ON DELETE CASCADE,
                ordinal INTEGER NOT NULL,
                role TEXT NOT NULL,
                text TEXT NOT NULL,
                created_at REAL NOT NULL,
                route TEXT,
                turn_json BLOB NOT NULL
            )
            """)
        try db.execute(sql: """
            CREATE INDEX IF NOT EXISTS idx_copilot_turns_conv_ordinal
            ON copilot_turns(conversation_id, ordinal ASC)
            """)
        try db.execute(sql: """
            CREATE VIRTUAL TABLE IF NOT EXISTS copilot_search_fts USING fts5(
                conversation_id UNINDEXED,
                title,
                context_title,
                body_text,
                tokenize='unicode61 remove_diacritics 2'
            )
            """)
    }

    // MARK: - Persistence Helpers

    private struct PreparedTurn {
        let id: String
        let ordinal: Int
        let role: String
        let text: String
        let createdAt: Double
        let route: String?
        let turnJSON: Data
    }

    private struct PreparedConversation {
        let id: String
        let accountDID: String
        let contextKind: String
        let contextKey: String
        let contextTitle: String
        let contextJSON: Data
        let title: String
        let snippet: String
        let turnCount: Int
        let lastRoute: String?
        let createdAt: Double
        let updatedAt: Double
        let bodyText: String
        let turns: [PreparedTurn]
    }

    /// Strips `evidence` from every turn except the latest complete user/assistant pair
    /// while preserving `sources`, `proposalOutcome`, and `researchSteps` on all turns.
    private func compactForPersistence(_ conversation: CopilotConversation) -> CopilotConversation {
        let latestPairIDs = Set(CopilotContextBudget.latestPairTurns(in: conversation.turns).map(\.id))
        guard !latestPairIDs.isEmpty else { return conversation }
        let prunedTurns = conversation.turns.map { turn -> CopilotStoredTurn in
            guard !latestPairIDs.contains(turn.id), turn.evidence != nil else { return turn }
            var trimmed = turn
            trimmed.evidence = nil
            return trimmed
        }
        return CopilotConversation(
            id: conversation.id,
            accountDID: conversation.accountDID,
            context: conversation.context,
            turns: prunedTurns,
            updatedAt: conversation.updatedAt
        )
    }

    private func prepareWriteRecord(for conversation: CopilotConversation) throws -> PreparedConversation {
        let contextJSON = try encoder.encode(conversation.context)
        let contextTitle = conversation.context.contextTitle

        let firstUserText = conversation.turns
            .first(where: { $0.role == .user })
            .map { CopilotHistoryTextSanitizer.plainIndexText($0.text) } ?? ""
        let titleSource = firstUserText.isEmpty ? contextTitle : firstUserText
        let title = CopilotHistoryTextSanitizer.truncated(titleSource, limit: 120)

        let snippetSource = conversation.turns
            .last(where: { $0.role == .assistant })
            .map { CopilotHistoryTextSanitizer.plainIndexText($0.text) }
            ?? conversation.turns.last.map { CopilotHistoryTextSanitizer.plainIndexText($0.text) }
            ?? ""
        let snippet = CopilotHistoryTextSanitizer.truncated(snippetSource, limit: 200)

        let lastRoute = conversation.turns
            .last(where: { $0.role == .assistant && $0.route != nil })?
            .route?.rawValue

        let createdAt = conversation.turns.first?.createdAt.timeIntervalSince1970
            ?? conversation.updatedAt.timeIntervalSince1970

        var indexedFragments: [String] = []
        var preparedTurns: [PreparedTurn] = []
        preparedTurns.reserveCapacity(conversation.turns.count)
        for (index, turn) in conversation.turns.enumerated() {
            let plain = CopilotHistoryTextSanitizer.plainIndexText(turn.text)
            if !plain.isEmpty {
                indexedFragments.append(plain)
            }
            let turnData = try encoder.encode(turn)
            preparedTurns.append(PreparedTurn(
                id: turn.id.uuidString,
                ordinal: index,
                role: turn.role.rawValue,
                text: turn.text,
                createdAt: turn.createdAt.timeIntervalSince1970,
                route: turn.route?.rawValue,
                turnJSON: turnData
            ))
        }

        return PreparedConversation(
            id: conversation.id.uuidString,
            accountDID: conversation.accountDID,
            contextKind: conversation.context.kind.rawValue,
            contextKey: conversation.context.contextKey,
            contextTitle: contextTitle,
            contextJSON: contextJSON,
            title: title,
            snippet: snippet,
            turnCount: conversation.turns.count,
            lastRoute: lastRoute,
            createdAt: createdAt,
            updatedAt: conversation.updatedAt.timeIntervalSince1970,
            bodyText: indexedFragments.joined(separator: "\n"),
            turns: preparedTurns
        )
    }

    private static func upsertPreparedRecord(
        _ record: PreparedConversation,
        in db: Database,
        insertOrIgnore: Bool
    ) throws {
        if insertOrIgnore {
            let existing = try Int.fetchOne(
                db,
                sql: "SELECT 1 FROM copilot_conversations WHERE id = ?",
                arguments: [record.id]
            )
            if existing != nil { return }
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO copilot_conversations (
                        id, account_did, context_kind, context_key, context_title, context_json,
                        title, snippet, turn_count, last_route, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    record.id, record.accountDID, record.contextKind, record.contextKey,
                    record.contextTitle, record.contextJSON, record.title, record.snippet,
                    record.turnCount, record.lastRoute, record.createdAt, record.updatedAt
                ]
            )
        } else {
            try db.execute(
                sql: """
                    INSERT INTO copilot_conversations (
                        id, account_did, context_kind, context_key, context_title, context_json,
                        title, snippet, turn_count, last_route, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        account_did = excluded.account_did,
                        context_kind = excluded.context_kind,
                        context_key = excluded.context_key,
                        context_title = excluded.context_title,
                        context_json = excluded.context_json,
                        title = excluded.title,
                        snippet = excluded.snippet,
                        turn_count = excluded.turn_count,
                        last_route = excluded.last_route,
                        updated_at = excluded.updated_at
                    """,
                arguments: [
                    record.id, record.accountDID, record.contextKind, record.contextKey,
                    record.contextTitle, record.contextJSON, record.title, record.snippet,
                    record.turnCount, record.lastRoute, record.createdAt, record.updatedAt
                ]
            )
            try db.execute(
                sql: "DELETE FROM copilot_turns WHERE conversation_id = ?",
                arguments: [record.id]
            )
            try db.execute(
                sql: "DELETE FROM copilot_search_fts WHERE conversation_id = ?",
                arguments: [record.id]
            )
        }

        for turn in record.turns {
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO copilot_turns (
                        id, conversation_id, ordinal, role, text, created_at, route, turn_json
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    turn.id, record.id, turn.ordinal, turn.role,
                    turn.text, turn.createdAt, turn.route, turn.turnJSON
                ]
            )
        }

        try db.execute(
            sql: """
                INSERT INTO copilot_search_fts (conversation_id, title, context_title, body_text)
                VALUES (?, ?, ?, ?)
                """,
            arguments: [record.id, record.title, record.contextTitle, record.bodyText]
        )
    }

    private static func pruneLRU(accountDID: String, in db: Database) throws {
        let evictedIDs = try String.fetchAll(
            db,
            sql: """
                SELECT id FROM copilot_conversations
                WHERE account_did = ?
                ORDER BY updated_at DESC, id DESC
                LIMIT -1 OFFSET ?
                """,
            arguments: [accountDID, maximumConversationsPerAccount]
        )
        for id in evictedIDs {
            try db.execute(
                sql: "DELETE FROM copilot_search_fts WHERE conversation_id = ?",
                arguments: [id]
            )
            try db.execute(
                sql: "DELETE FROM copilot_conversations WHERE id = ?",
                arguments: [id]
            )
        }
    }

    private static func decodeConversation(
        from row: Row,
        in db: Database,
        decoder: JSONDecoder
    ) throws -> CopilotConversation {
        let idString: String = row["id"]
        let id = UUID(uuidString: idString) ?? UUID()
        let accountDID: String = row["account_did"]
        let contextData: Data = row["context_json"]
        let updatedAt: Double = row["updated_at"]
        let context = try decoder.decode(CopilotContext.self, from: contextData)

        let turnRows = try Row.fetchAll(
            db,
            sql: """
                SELECT turn_json
                FROM copilot_turns
                WHERE conversation_id = ?
                ORDER BY ordinal ASC
                """,
            arguments: [idString]
        )
        let turns = try turnRows.map { turnRow -> CopilotStoredTurn in
            let data: Data = turnRow["turn_json"]
            return try decoder.decode(CopilotStoredTurn.self, from: data)
        }
        return CopilotConversation(
            id: id,
            accountDID: accountDID,
            context: context,
            turns: turns,
            updatedAt: Date(timeIntervalSince1970: updatedAt)
        )
    }

    private static func decodeSummary(from row: Row) -> CopilotConversationSummary? {
        guard let idString: String = row["id"],
              let id = UUID(uuidString: idString),
              let accountDID: String = row["account_did"],
              let kindRaw: String = row["context_kind"],
              let contextKind = CopilotContextKind(rawValue: kindRaw),
              let contextTitle: String = row["context_title"],
              let title: String = row["title"],
              let snippet: String = row["snippet"],
              let turnCount: Int = row["turn_count"],
              let updatedAt: Double = row["updated_at"] else {
            return nil
        }
        let routeRaw: String? = row["last_route"]
        return CopilotConversationSummary(
            id: id,
            accountDID: accountDID,
            contextKind: contextKind,
            contextTitle: contextTitle,
            title: title,
            snippet: snippet,
            turnCount: turnCount,
            lastRoute: routeRaw.flatMap(CopilotModelRoute.init(rawValue:)),
            updatedAt: Date(timeIntervalSince1970: updatedAt)
        )
    }

    // MARK: - Path & Keys

    private func databaseURL(for accountDID: String) -> URL {
        baseDirectory.appendingPathComponent("\(Self.sha256Prefix16(accountDID)).sqlite")
    }

    private static func sha256Prefix16(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func applyFileProtection(to url: URL) {
        #if os(iOS)
        do {
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
        } catch {
            logger.debug("Could not apply file protection to \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        #endif
    }

    private func legacyKey(_ accountDID: String) -> String {
        "copilotHistory.v1.\(accountDID)"
    }

    private func migratedKey(_ accountDID: String) -> String {
        "copilotHistory.v2.migrated.\(accountDID)"
    }
}
