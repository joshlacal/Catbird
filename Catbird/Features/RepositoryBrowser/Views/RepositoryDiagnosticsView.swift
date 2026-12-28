import OSLog
import Petrel
import SwiftData
import SwiftUI

// MARK: - Repository Diagnostics

/// Single-stack archival diagnostics view for verifying SwiftData integrity and parsing logs.
struct RepositoryDiagnosticsView: View {
  let repository: RepositoryRecord
  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @State private var diagnosticsResult: DiagnosticsResult?
  @State private var isRunning = false
  @State private var logs: [String] = []
  @State private var logSource = "Unknown"

  private let logger = Logger(subsystem: "blue.catbird", category: "RepositoryDiagnostics")

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xl) {
        // Inline action button
        Button(action: runDiagnostics) {
          HStack(spacing: Space.sm) {
            if isRunning {
              ProgressView()
                .progressViewStyle(.circular)
              Text("Running Diagnostics…")
            } else {
              Image(systemName: "stethoscope")
                .catbirdSymbol(.inline)
              Text("Run Diagnostics")
            }
          }
        }
        .buttonStyle(.catbird(.primary, fullWidth: true))
        .disabled(isRunning)

        // Diagnostics Results
        if let result = diagnosticsResult {
          diagnosticsResultsView(result)
        }

        // Archive Metadata
        VStack(alignment: .leading, spacing: 0) {
          ArchivalSectionLabel("Archive Metadata")
          ArchivalKeyValueRow(
            label: "Repository ID",
            value: repository.id.uuidString,
            isMonospaced: true
          )
          ArchivalKeyValueRow(
            label: "Backup ID",
            value: repository.backupRecordID.uuidString,
            isMonospaced: true
          )
          ArchivalKeyValueRow(
            label: "User DID",
            value: ArchivalIdentifierFormatter.truncatedDID(repository.userDID),
            isMonospaced: true
          )
          ArchivalKeyValueRow(
            label: "User Handle",
            value: ArchivalIdentifierFormatter.displayHandle(repository.userHandle)
          )
          ArchivalKeyValueRow(
            label: "Parsing Status",
            value: repository.parsingStatus.displayName
          )
          ArchivalKeyValueRow(
            label: "Confidence",
            value: repository.parsingConfidenceScore.formatted(.percent.precision(.fractionLength(1))),
            showsHairline: false
          )
        }

        // Expected Record Counts
        VStack(alignment: .leading, spacing: 0) {
          ArchivalSectionLabel("Expected Record Counts")
          ArchivalKeyValueRow(
            label: "Total Records",
            value: repository.totalRecordCount.formatted(.number)
          )
          ArchivalKeyValueRow(
            label: "Successfully Parsed",
            value: repository.successfullyParsedCount.formatted(.number)
          )
          ArchivalKeyValueRow(
            label: "Expected Posts",
            value: repository.postCount.formatted(.number)
          )
          ArchivalKeyValueRow(
            label: "Expected Connections",
            value: repository.connectionCount.formatted(.number)
          )
          ArchivalKeyValueRow(
            label: "Expected Media",
            value: repository.mediaCount.formatted(.number)
          )
          ArchivalKeyValueRow(
            label: "Expected Profiles",
            value: repository.profileCount.formatted(.number),
            showsHairline: false
          )
        }

        // Logs Status
        if !logs.isEmpty {
          VStack(alignment: .leading, spacing: Space.md) {
            VStack(alignment: .leading, spacing: 0) {
              ArchivalSectionLabel("Diagnostic Logs")
              ArchivalKeyValueRow(
                label: "Captured Entries",
                value: logs.count.formatted(.number)
              )
              ArchivalKeyValueRow(
                label: "Log Source",
                value: logSource,
                showsHairline: false
              )
            }

            if repository.parsingLogFileURL != nil {
              CatbirdNotice(
                tone: .info,
                message: Text(
                  "Parsing logs are stored on disk to prevent memory spikes during large repository imports."
                )
              )
            } else {
              CatbirdNotice(
                tone: .warning,
                message: Text(
                  "Parsing logs are stored in memory. File-based logging is recommended for large repositories."
                )
              )
            }

            VStack(alignment: .leading, spacing: Space.xs) {
              ForEach(Array(logs.prefix(40).enumerated()), id: \.offset) { _, entry in
                Text(verbatim: entry)
                  .appFont(AppTextRole.caption2.monospaced())
                  .foregroundStyle(theme.text(.secondary))
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            }
            .padding(Space.md)
            .background(theme.surface(.card))
            .catbirdClip(.sm)
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.lg)
      .catbirdMeasure(.feed)
    }
    .background(theme.surface(.canvas))
  }

  @ViewBuilder
  private func diagnosticsResultsView(_ result: DiagnosticsResult) -> some View {
    VStack(alignment: .leading, spacing: Space.xl) {
      VStack(alignment: .leading, spacing: 0) {
        ArchivalSectionLabel("Verification Results")

        ArchivalKeyValueRow(
          label: "ModelContext Status",
          value: result.modelContextWorking
            ? String(
              localized: "Working",
              comment: "Diagnostic status when SwiftData ModelContext is healthy."
            )
            : String(
              localized: "Issues Detected",
              comment: "Diagnostic status when SwiftData ModelContext has errors."
            ),
          tone: result.modelContextWorking ? .success : .danger
        )

        ArchivalKeyValueRow(
          label: "Posts Found / Expected",
          value: "\(result.actualPostCount.formatted(.number)) / \(repository.postCount.formatted(.number))",
          tone: countTone(expected: repository.postCount, actual: result.actualPostCount)
        )

        ArchivalKeyValueRow(
          label: "Connections Found / Expected",
          value:
            "\(result.actualConnectionCount.formatted(.number)) / \(repository.connectionCount.formatted(.number))",
          tone: countTone(expected: repository.connectionCount, actual: result.actualConnectionCount)
        )

        ArchivalKeyValueRow(
          label: "Media Found / Expected",
          value: "\(result.actualMediaCount.formatted(.number)) / \(repository.mediaCount.formatted(.number))",
          tone: countTone(expected: repository.mediaCount, actual: result.actualMediaCount)
        )

        ArchivalKeyValueRow(
          label: "Profiles Found / Expected",
          value: "\(result.actualProfileCount.formatted(.number)) / \(repository.profileCount.formatted(.number))",
          tone: countTone(expected: repository.profileCount, actual: result.actualProfileCount),
          showsHairline: false
        )
      }

      if let contextError = result.contextError {
        CatbirdNotice(
          tone: .error,
          title: Text("ModelContext Error"),
          message: Text(verbatim: contextError)
        )
      }

      if !result.samplePosts.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ArchivalSectionLabel("Sample Posts")

          ForEach(Array(result.samplePosts.prefix(3)), id: \.id) { post in
            VStack(alignment: .leading, spacing: Space.xs) {
              HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Text(verbatim: post.postType)
                  .appFont(AppTextRole.caption2.weight(.semibold))
                  .foregroundStyle(theme.accentText)

                Text(post.createdAt, style: .date)
                  .appFont(AppTextRole.caption2.monospacedDigits())
                  .foregroundStyle(theme.text(.secondary))

                Spacer(minLength: Space.sm)

                Text(post.parseConfidence, format: .percent.precision(.fractionLength(0)))
                  .appFont(AppTextRole.caption2.monospacedDigits())
                  .foregroundStyle(
                    theme.semantic(post.parseConfidence > 0.8 ? .success : .warning)
                  )
              }

              Text(verbatim: post.textPreview)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(theme.text(.primary))
                .lineLimit(3)
            }
            .padding(.vertical, Space.md)

            CatbirdHairline()
          }
        }
      }

      if !result.connectionTypeBreakdown.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ArchivalSectionLabel("Connection Types")
          let sortedConnections = result.connectionTypeBreakdown.sorted(by: { $0.key < $1.key })
          ForEach(Array(sortedConnections.enumerated()), id: \.element.key) { index, entry in
            ArchivalKeyValueRow(
              label: LocalizedStringResource(stringLiteral: entry.key.capitalized),
              value: entry.value.formatted(.number),
              showsHairline: index < sortedConnections.count - 1
            )
          }
        }
      }

      if !result.atProtocolTypeBreakdown.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ArchivalSectionLabel("AT Protocol Record Types")
          let sortedRecords = result.atProtocolTypeBreakdown.sorted(by: { $0.key < $1.key })
          ForEach(Array(sortedRecords.enumerated()), id: \.element.key) { index, entry in
            ArchivalKeyValueRow(
              label: LocalizedStringResource(stringLiteral: entry.key),
              value: entry.value.formatted(.number),
              showsHairline: index < sortedRecords.count - 1
            )
          }
        }
      }
    }
  }

  private func countTone(expected: Int, actual: Int) -> CatbirdTone {
    if expected == actual {
      return .success
    }
    return actual > 0 ? .warning : .danger
  }

  private func runDiagnostics() {
    isRunning = true
    logs.removeAll()
    diagnosticsResult = nil

    Task {
      await performDiagnostics()
    }
  }

  @MainActor
  private func performDiagnostics() async {
    addLog("Starting repository diagnostics")
    addLog("Repository ID: \(repository.id.uuidString)")
    addLog("Expected posts: \(repository.postCount)")

    var result = DiagnosticsResult()

    do {
      addLog("Testing ModelContext access")

      let repositoryIDForRepo = repository.id
      let repoDescriptor = FetchDescriptor<RepositoryRecord>(
        predicate: #Predicate { record in
          record.id == repositoryIDForRepo
        }
      )
      let repositories = try modelContext.fetch(repoDescriptor)

      if repositories.isEmpty {
        addLog("Repository record not found in ModelContext")
        result.modelContextWorking = false
        result.contextError = "Repository record not found"
      } else {
        addLog("Repository record found in ModelContext")
        result.modelContextWorking = true
      }

      addLog("Testing posts access")
      let repositoryID = repository.id
      let postDescriptor = FetchDescriptor<ParsedPost>(
        predicate: #Predicate { post in
          post.repositoryRecordID == repositoryID
        },
        sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
      )

      let posts = try modelContext.fetch(postDescriptor)
      result.actualPostCount = posts.count
      result.samplePosts = Array(posts.prefix(5))

      addLog("Found \(posts.count) posts (expected \(repository.postCount))")

      if posts.count != repository.postCount {
        addLog("Post count mismatch: expected \(repository.postCount), found \(posts.count)")
        let allPostsDescriptor = FetchDescriptor<ParsedPost>()
        let allPosts = try modelContext.fetch(allPostsDescriptor)
        let groupedByRepo = Dictionary(grouping: allPosts) { $0.repositoryRecordID }
        for (repoID, repoPosts) in groupedByRepo {
          addLog("  - \(repoID.uuidString): \(repoPosts.count) posts")
        }
      }

      let logContent = await loadParsingLogs()
      if !logContent.isEmpty {
        addLog("Analyzing parsing logs (\(logContent.count) chars)")
        let logLines = logContent.split(separator: "\n")
        let pathLines = logLines.filter { $0.contains("Found record at path:") }
        let blockLines = logLines.filter { $0.contains("Parsing block CID:") }
        let cborDecodeLines = logLines.filter { $0.contains("Successfully decoded CBOR") }
        let cborFailLines = logLines.filter { $0.contains("Failed to decode CBOR") }
        let postParseLines = logLines.filter { $0.contains("Parsing post record") }
        let postSuccessLines = logLines.filter { $0.contains("Post parsing successful") }
        let postFailLines = logLines.filter { $0.contains("Post parsing failed") }
        let inferredTypeLines = logLines.filter { $0.contains("Inferred as app.bsky.feed.post") }

        addLog("Blocks processed: \(blockLines.count)")
        addLog("CBOR decode success: \(cborDecodeLines.count), failures: \(cborFailLines.count)")
        addLog("Path-based records: \(pathLines.count)")
        addLog(
          "Post attempts: \(postParseLines.count), success: \(postSuccessLines.count), fail: \(postFailLines.count)"
        )
        addLog("Inferred posts: \(inferredTypeLines.count)")
      }

      let repositoryID2 = repository.id
      let connectionDescriptor = FetchDescriptor<ParsedConnection>(
        predicate: #Predicate { connection in
          connection.repositoryRecordID == repositoryID2
        }
      )
      let connections = try modelContext.fetch(connectionDescriptor)
      result.actualConnectionCount = connections.count
      result.connectionTypeBreakdown = Dictionary(grouping: connections) { $0.connectionType }
        .mapValues { $0.count }
      addLog("Found \(connections.count) connections (expected \(repository.connectionCount))")

      let repositoryID3 = repository.id
      let mediaDescriptor = FetchDescriptor<ParsedMedia>(
        predicate: #Predicate { media in
          media.repositoryRecordID == repositoryID3
        }
      )
      let media = try modelContext.fetch(mediaDescriptor)
      result.actualMediaCount = media.count
      addLog("Found \(media.count) media items (expected \(repository.mediaCount))")

      let repositoryID4 = repository.id
      let profileDescriptor = FetchDescriptor<ParsedProfile>(
        predicate: #Predicate { profile in
          profile.repositoryRecordID == repositoryID4
        }
      )
      let profiles = try modelContext.fetch(profileDescriptor)
      result.actualProfileCount = profiles.count
      addLog("Found \(profiles.count) profiles (expected \(repository.profileCount))")

      let atProtoDescriptor = FetchDescriptor<ParsedATProtocolRecord>(
        predicate: #Predicate { record in
          record.repositoryRecordID == repositoryID
        }
      )
      let atProtoRecords = try modelContext.fetch(atProtoDescriptor)
      result.actualATProtocolRecordCount = atProtoRecords.count
      result.atProtocolTypeBreakdown = Dictionary(grouping: atProtoRecords) { $0.collectionType }
        .mapValues { $0.count }
      addLog("Found \(atProtoRecords.count) AT Protocol records")

      addLog("Diagnostics completed successfully")
    } catch {
      logger.error("Repository diagnostics failed: \(error.localizedDescription)")
      addLog("Diagnostics failed: \(error.localizedDescription)")
      result.modelContextWorking = false
      result.contextError = UserFacingError.message(
        for: error,
        action: String(
          localized: "run repository diagnostics",
          comment: "Action phrase for error shown when repository diagnostics fail."
        )
      )
    }

    diagnosticsResult = result
    isRunning = false
  }

  private func loadParsingLogs() async -> String {
    if let logFileURL = repository.parsingLogFileURL {
      do {
        if FileManager.default.fileExists(atPath: logFileURL.path) {
          let fileSize =
            try FileManager.default.attributesOfItem(atPath: logFileURL.path)[.size] as? UInt64 ?? 0
          addLog("Found log file (\(fileSize) bytes): \(logFileURL.lastPathComponent)")

          let maxFileSize = 500_000
          if fileSize > maxFileSize {
            let fileHandle = try FileHandle(forReadingFrom: logFileURL)
            defer { fileHandle.closeFile() }

            let data = fileHandle.readData(ofLength: maxFileSize)
            if let content = String(data: data, encoding: .utf8) {
              await MainActor.run {
                logSource = "File (partial)"
              }
              return content
            }
          } else {
            let content = try String(contentsOf: logFileURL, encoding: .utf8)
            await MainActor.run {
              logSource = "File (complete)"
            }
            return content
          }
        } else {
          await MainActor.run {
            logSource = "File (not found)"
          }
        }
      } catch {
        addLog("Failed to read log file: \(error.localizedDescription)")
        await MainActor.run {
          logSource = "File (read error)"
        }
      }
    }

    if !repository.parsingLogs.isEmpty {
      let maxLogSize = 500_000
      let logContent =
        repository.parsingLogs.count > maxLogSize
        ? String(repository.parsingLogs.prefix(maxLogSize))
        : repository.parsingLogs

      await MainActor.run {
        logSource = repository.parsingLogs.count > maxLogSize ? "Memory (truncated)" : "Memory (complete)"
      }
      return logContent
    }

    await MainActor.run {
      logSource = "No logs available"
    }
    return ""
  }

  private func addLog(_ message: String) {
    let timestamp = Date().formatted(date: .omitted, time: .standard)
    let maxMessageLength = 150
    let truncatedMessage =
      message.count > maxMessageLength
      ? String(message.prefix(maxMessageLength)) + "…"
      : message

    logs.append("[\(timestamp)] \(truncatedMessage)")

    if logs.count > 200 {
      logs = Array(logs.suffix(150))
    }

    logger.debug("\(message)")
  }
}

// MARK: - Data Models

private struct DiagnosticsResult {
  var modelContextWorking = false
  var contextError: String?
  var actualPostCount = 0
  var actualConnectionCount = 0
  var actualMediaCount = 0
  var actualProfileCount = 0
  var actualATProtocolRecordCount = 0
  var connectionTypeBreakdown: [String: Int] = [:]
  var atProtocolTypeBreakdown: [String: Int] = [:]
  var samplePosts: [ParsedPost] = []
}

#if DEBUG
  #Preview {
    let sampleRepository = RepositoryRecord(
      backupRecordID: UUID(),
      userDID: "did:plc:example",
      userHandle: "alice.bsky.social",
      originalCarSize: 1_024_000
    )

    return RepositoryDiagnosticsView(repository: sampleRepository)
      .modelContainer(for: [RepositoryRecord.self, ParsedPost.self], inMemory: true)
  }
#endif
