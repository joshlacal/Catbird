import SwiftUI
import SwiftData
import OSLog
import Petrel

// MARK: - Repository Diagnostics

/// Diagnostics view for troubleshooting repository browser issues
/// This provides detailed debugging information about parsed repository data
struct RepositoryDiagnosticsView: View {
  let repository: RepositoryRecord
  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @State private var diagnosticsResult: DiagnosticsResult?
  @State private var isRunning = false
  @State private var logs: [String] = []
  @State private var logSource: String = "Unknown"

  private let logger = Logger(subsystem: "blue.catbird", category: "RepositoryDiagnostics")

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xxl) {
        // Inline diagnostics action
        VStack(alignment: .leading, spacing: Space.md) {
          Text(
            "Verify SwiftData record integrity and parsing logs for \(RepositoryIdentifierFormat.displayHandle(repository.userHandle))."
          )
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))

          Button(action: runDiagnostics) {
            HStack(spacing: Space.sm) {
              if isRunning {
                ProgressView()
                Text("Running Diagnostics…")
              } else {
                Image(systemName: "stethoscope")
                Text("Run Diagnostics")
              }
            }
            .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
          }
          .buttonStyle(.catbird(.primary))
          .disabled(isRunning)
        }

        // Repository Metadata
        VStack(alignment: .leading, spacing: 0) {
          RepositoryFolioSectionHeader(title: "Archive Metadata")

          RepositoryFolioRow(
            label: "Repository ID",
            value: repository.id.uuidString,
            isMonospaced: true
          )
          RepositoryFolioRow(
            label: "Backup ID",
            value: repository.backupRecordID.uuidString,
            isMonospaced: true
          )
          RepositoryFolioRow(
            label: "User DID",
            value: repository.userDID,
            isMonospaced: true
          )
          RepositoryFolioRow(
            label: "User Handle",
            value: RepositoryIdentifierFormat.displayHandle(repository.userHandle)
          )
          RepositoryFolioRow(
            label: "Parsing Status",
            value: repository.parsingStatus.displayName
          )
          RepositoryFolioRow(
            label: "Confidence",
            value: repository.parsingConfidenceScore.formatted(.percent.precision(.fractionLength(1)))
          )
          RepositoryFolioRow(
            label: "Total Records",
            value: repository.totalRecordCount.formatted(.number)
          )
          RepositoryFolioRow(
            label: "Successfully Parsed",
            value: repository.successfullyParsedCount.formatted(.number)
          )
          RepositoryFolioRow(
            label: "Expected Posts",
            value: repository.postCount.formatted(.number)
          )
          RepositoryFolioRow(
            label: "Expected Connections",
            value: repository.connectionCount.formatted(.number)
          )
          RepositoryFolioRow(
            label: "Expected Media",
            value: repository.mediaCount.formatted(.number)
          )
          RepositoryFolioRow(
            label: "Expected Profiles",
            value: repository.profileCount.formatted(.number),
            showsHairline: false
          )
        }

        // Diagnostics Results
        if let result = diagnosticsResult {
          diagnosticsResultsView(result)
        }

        // Logs Status
        if !logs.isEmpty {
          VStack(alignment: .leading, spacing: Space.md) {
            VStack(alignment: .leading, spacing: 0) {
              RepositoryFolioSectionHeader(title: "Diagnostic Logs")

              RepositoryFolioRow(
                label: "Entries Captured",
                value: logs.count.formatted(.number)
              )
              RepositoryFolioRow(
                label: "Log Source",
                value: logSource,
                showsHairline: false
              )
            }

            if repository.parsingLogFileURL != nil {
              CatbirdNotice(
                tone: .info,
                message: Text("Parsing logs are stored on disk to prevent memory spikes during inspection.")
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
              ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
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
      .padding(Space.screenMargin)
      .catbirdMeasure(.prose)
    }
    .background(theme.surface(.canvas))
  }

  @ViewBuilder
  private func diagnosticsResultsView(_ result: DiagnosticsResult) -> some View {
    VStack(alignment: .leading, spacing: Space.xxl) {
      // Data Access Verification
      VStack(alignment: .leading, spacing: 0) {
        RepositoryFolioSectionHeader(title: "Verification Results")

        DiagnosticCountRow(
          label: "Posts",
          expected: repository.postCount,
          actual: result.actualPostCount
        )
        DiagnosticCountRow(
          label: "Connections",
          expected: repository.connectionCount,
          actual: result.actualConnectionCount
        )
        DiagnosticCountRow(
          label: "Media",
          expected: repository.mediaCount,
          actual: result.actualMediaCount
        )
        DiagnosticCountRow(
          label: "Profiles",
          expected: repository.profileCount,
          actual: result.actualProfileCount,
          showsHairline: false
        )
      }

      // ModelContext Status
      VStack(alignment: .leading, spacing: Space.md) {
        RepositoryFolioSectionHeader(title: "ModelContext Status")

        HStack(spacing: Space.sm) {
          Image(systemName: result.modelContextWorking ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(theme.semantic(result.modelContextWorking ? .success : .danger))
          Text(result.modelContextWorking ? "ModelContext Working" : "ModelContext Issues")
            .appFont(AppTextRole.body.weight(.medium))
            .foregroundStyle(theme.text(.primary))
        }

        if let contextError = result.contextError {
          CatbirdNotice(
            tone: .error,
            title: Text("ModelContext Status"),
            message: Text(verbatim: contextError)
          )
        }
      }

      // Record Type Breakdowns
      if !result.connectionTypeBreakdown.isEmpty || !result.atProtocolTypeBreakdown.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          RepositoryFolioSectionHeader(title: "Record Type Breakdown")

          let connectionEntries = result.connectionTypeBreakdown.sorted { $0.key < $1.key }
          let atProtoEntries = result.atProtocolTypeBreakdown.sorted { $0.key < $1.key }

          ForEach(Array(connectionEntries.enumerated()), id: \.element.key) { index, entry in
            RepositoryFolioRow(
              label: LocalizedStringResource(stringLiteral: entry.key.capitalized),
              value: entry.value.formatted(.number),
              showsHairline: index < connectionEntries.count - 1 || !atProtoEntries.isEmpty
            )
          }

          ForEach(Array(atProtoEntries.enumerated()), id: \.element.key) { index, entry in
            RepositoryFolioRow(
              label: LocalizedStringResource(stringLiteral: entry.key),
              value: entry.value.formatted(.number),
              isMonospaced: true,
              showsHairline: index < atProtoEntries.count - 1
            )
          }
        }
      }

      // Sample Posts
      if !result.samplePosts.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          RepositoryFolioSectionHeader(title: "Sample Posts (First 3)")

          let samples = Array(result.samplePosts.prefix(3))
          ForEach(Array(samples.enumerated()), id: \.element.id) { index, post in
            VStack(alignment: .leading, spacing: Space.xs) {
              HStack(spacing: Space.sm) {
                CatbirdBadge(Text(verbatim: post.postType), tone: .accent)

                Text(post.createdAt, style: .date)
                  .appFont(AppTextRole.caption.monospacedDigits())
                  .foregroundStyle(theme.text(.secondary))

                Spacer()

                Text(post.parseConfidence, format: .percent.precision(.fractionLength(0)))
                  .appFont(AppTextRole.caption.monospacedDigits())
                  .foregroundStyle(theme.semantic(post.parseConfidence > 0.8 ? .success : .warning))
              }

              Text(verbatim: post.textPreview)
                .appFont(AppTextRole.body)
                .foregroundStyle(theme.text(.primary))
                .lineLimit(3)
            }
            .padding(.vertical, Space.md)

            if index < samples.count - 1 {
              CatbirdHairline(extent: .fullWidth)
            }
          }
        }
      }
    }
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
        addLog("🔍 Starting repository diagnostics...")
        addLog("Repository ID: \(repository.id.uuidString)")
        addLog("Expected posts: \(repository.postCount)")
        
        var result = DiagnosticsResult()
        
        do {
            // Test ModelContext
            addLog("🧪 Testing ModelContext access...")
            
            // Test repository record access
            let repositoryIDForRepo = repository.id
            let repoDescriptor = FetchDescriptor<RepositoryRecord>(
                predicate: #Predicate { record in
                    record.id == repositoryIDForRepo
                }
            )
            let repositories = try modelContext.fetch(repoDescriptor)
            
            if repositories.isEmpty {
                addLog("❌ Repository record not found in ModelContext")
                result.modelContextWorking = false
                result.contextError = "Repository record not found"
            } else {
                addLog("✅ Repository record found in ModelContext")
                result.modelContextWorking = true
            }
            
            // Test posts access
            addLog("🧪 Testing posts access...")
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
            
            addLog("📊 Found \(posts.count) posts (expected \(repository.postCount))")
            
            if posts.count != repository.postCount {
                addLog("⚠️ Post count mismatch! Expected \(repository.postCount), found \(posts.count)")
                
                // Check if posts exist with different repository IDs
                let allPostsDescriptor = FetchDescriptor<ParsedPost>()
                let allPosts = try modelContext.fetch(allPostsDescriptor)
                let groupedByRepo = Dictionary(grouping: allPosts) { $0.repositoryRecordID }
                
                addLog("📋 Posts by repository:")
                for (repoID, repoPosts) in groupedByRepo {
                    addLog("  - \(repoID.uuidString): \(repoPosts.count) posts")
                    if let firstPost = repoPosts.first {
                        addLog("    Example: \(firstPost.text.prefix(50))...")
                    }
                }
            }
            
            // Detailed parsing log analysis (with memory safety limits)
            let logContent = await loadParsingLogs()
            if !logContent.isEmpty {
                addLog("📄 Analyzing parsing logs (\(logContent.count) chars)...")
                
                // Note: logContent is already limited by loadParsingLogs() function
                
                let logLines = logContent.split(separator: "\n")
                
                // Count different types of log messages
                let pathLines = logLines.filter { $0.contains("✅ Found record at path:") }
                let blockLines = logLines.filter { $0.contains("🔍 Parsing block CID:") }
                let cborDecodeLines = logLines.filter { $0.contains("✅ Successfully decoded CBOR") }
                let cborFailLines = logLines.filter { $0.contains("❌ Failed to decode CBOR") }
                let postParseLines = logLines.filter { $0.contains("📝 Parsing post record") }
                let postSuccessLines = logLines.filter { $0.contains("✅ Post parsing successful") }
                let postFailLines = logLines.filter { $0.contains("❌ Post parsing failed") }
                let inferredTypeLines = logLines.filter { $0.contains("✅ Inferred as app.bsky.feed.post") }
                
                addLog("📋 Parsing log analysis:")
                addLog("  - Blocks processed: \(blockLines.count)")
                addLog("  - CBOR decode success: \(cborDecodeLines.count)")
                addLog("  - CBOR decode failures: \(cborFailLines.count)")
                addLog("  - Path-based records: \(pathLines.count)")
                addLog("  - Post parsing attempts: \(postParseLines.count)")
                addLog("  - Post parsing successes: \(postSuccessLines.count)")
                addLog("  - Post parsing failures: \(postFailLines.count)")
                addLog("  - Inferred posts: \(inferredTypeLines.count)")
                
                // Show sample log lines for debugging (limited to prevent memory issues)
                if postFailLines.count > 0 {
                    addLog("⚠️ Sample post parsing failures:")
                    for failLine in postFailLines.prefix(3) {
                        let truncatedLine = String(failLine.prefix(200)) // Limit line length
                        addLog("  \(truncatedLine)")
                    }
                }
                
                if blockLines.count > 0 && pathLines.count == 0 {
                    addLog("⚠️ No path-based records found despite processing \(blockLines.count) blocks")
                    addLog("🔍 Sample block processing logs:")
                    for blockLine in blockLines.prefix(3) {
                        let truncatedLine = String(blockLine.prefix(200)) // Limit line length
                        addLog("  \(truncatedLine)")
                    }
                }
            }
            
            // Test connections access with breakdown by type
            addLog("🧪 Testing connections access...")
            let repositoryID2 = repository.id
            let connectionDescriptor = FetchDescriptor<ParsedConnection>(
                predicate: #Predicate { connection in
                    connection.repositoryRecordID == repositoryID2
                }
            )
            
            let connections = try modelContext.fetch(connectionDescriptor)
            result.actualConnectionCount = connections.count
            addLog("🔗 Found \(connections.count) connections (expected \(repository.connectionCount))")
            
            // Break down connections by type
            let connectionsByType = Dictionary(grouping: connections) { $0.connectionType }
            result.connectionTypeBreakdown = connectionsByType.mapValues { $0.count }
            addLog("📊 Connection breakdown:")
            for (type, typeConnections) in connectionsByType.sorted(by: { $0.key < $1.key }) {
                addLog("  - \(type): \(typeConnections.count)")
                if let firstConnection = typeConnections.first {
                    addLog("    Example: \(firstConnection.targetUserDID.prefix(30))...")
                }
            }
            
            // Test media access
            addLog("🧪 Testing media access...")
            let repositoryID3 = repository.id
            let mediaDescriptor = FetchDescriptor<ParsedMedia>(
                predicate: #Predicate { media in
                    media.repositoryRecordID == repositoryID3
                }
            )
            
            let media = try modelContext.fetch(mediaDescriptor)
            result.actualMediaCount = media.count
            addLog("📷 Found \(media.count) media items (expected \(repository.mediaCount))")
            
            // Test profiles access
            addLog("🧪 Testing profiles access...")
            let repositoryID4 = repository.id
            let profileDescriptor = FetchDescriptor<ParsedProfile>(
                predicate: #Predicate { profile in
                    profile.repositoryRecordID == repositoryID4
                }
            )
            
            let profiles = try modelContext.fetch(profileDescriptor)
            result.actualProfileCount = profiles.count
            addLog("👤 Found \(profiles.count) profiles (expected \(repository.profileCount))")
            
            // Check AT Protocol records for additional insights
            addLog("🧪 Testing AT Protocol records access...")
            let atProtoDescriptor = FetchDescriptor<ParsedATProtocolRecord>(
                predicate: #Predicate { record in
                    record.repositoryRecordID == repositoryID
                }
            )
            
            let atProtoRecords = try modelContext.fetch(atProtoDescriptor)
            result.actualATProtocolRecordCount = atProtoRecords.count
            addLog("📦 Found \(atProtoRecords.count) AT Protocol records")
            
            // Break down by collection type
            let recordsByType = Dictionary(grouping: atProtoRecords) { $0.collectionType }
            result.atProtocolTypeBreakdown = recordsByType.mapValues { $0.count }
            addLog("📊 AT Protocol record breakdown:")
            for (type, typeRecords) in recordsByType.sorted(by: { $0.key < $1.key }) {
                addLog("  - \(type): \(typeRecords.count)")
            }
            
            // Check for parsing statistics
            if !repository.parsingStatistics.isEmpty {
                addLog("📈 Parsing statistics available")
                // Could parse the JSON statistics here for more details
            }
            
            addLog("✅ Diagnostics completed successfully")
            
        } catch {
      logger.error("Repository diagnostics failed: \(error.localizedDescription)")
            addLog("❌ Diagnostics failed: \(error.localizedDescription)")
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
    
    /// Load parsing logs from file if available, or fall back to string
    private func loadParsingLogs() async -> String {
        // First try to load from file
        if let logFileURL = repository.parsingLogFileURL {
            do {
                // Check if file exists
                if FileManager.default.fileExists(atPath: logFileURL.path) {
                    // Read file with size limit
                    let fileSize = try FileManager.default.attributesOfItem(atPath: logFileURL.path)[.size] as? UInt64 ?? 0
                    
                    addLog("📁 Found log file (\(fileSize) bytes): \(logFileURL.lastPathComponent)")
                    
                    let maxFileSize = 500_000 // 500KB limit
                    if fileSize > maxFileSize {
                        addLog("⚠️ Log file too large (\(fileSize) bytes), reading first \(maxFileSize) bytes")
                        
                        // Read only the first part of the file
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
                        // Read entire file
                        let content = try String(contentsOf: logFileURL, encoding: .utf8)
                        await MainActor.run {
                            logSource = "File (complete)"
                        }
                        return content
                    }
                } else {
                    addLog("⚠️ Log file not found at: \(logFileURL.path)")
                    await MainActor.run {
                        logSource = "File (not found)"
                    }
                }
            } catch {
                addLog("❌ Failed to read log file: \(error.localizedDescription)")
                await MainActor.run {
                    logSource = "File (read error)"
                }
            }
        }
        
        // Fall back to in-memory logs with size limits
        if !repository.parsingLogs.isEmpty {
            let maxLogSize = 500_000 // 500KB limit
            let logContent = repository.parsingLogs.count > maxLogSize 
                ? String(repository.parsingLogs.prefix(maxLogSize))
                : repository.parsingLogs
            
            if repository.parsingLogs.count > maxLogSize {
                addLog("⚠️ In-memory log truncated to \(maxLogSize) chars (original: \(repository.parsingLogs.count) chars)")
                await MainActor.run {
                    logSource = "Memory (truncated)"
                }
            } else {
                await MainActor.run {
                    logSource = "Memory (complete)"
                }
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
        
        // Aggressively limit individual log message length to prevent text rendering crashes
        let maxMessageLength = 150
        let truncatedMessage = message.count > maxMessageLength 
            ? String(message.prefix(maxMessageLength)) + "..."
            : message
            
        logs.append("[\(timestamp)] \(truncatedMessage)")
        
        // Limit the logs array to prevent memory issues
        if logs.count > 200 {
            logs = Array(logs.suffix(150)) // Keep the last 150 entries when we hit the limit
        }
        
        logger.debug("\(message)")
    }
}

// MARK: - Supporting Views

private struct DiagnosticCountRow: View {
  let label: LocalizedStringResource
  let expected: Int
  let actual: Int
  var showsHairline: Bool = true
  @Environment(\.catbirdTheme) private var theme

  private var isMatch: Bool {
    expected == actual
  }

  private var statusTone: CatbirdSemanticTone {
    if isMatch {
      return .success
    }
    return actual > 0 ? .warning : .danger
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Space.md) {
        Image(systemName: isMatch ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.semantic(statusTone))

        Text(label)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))

        Spacer()

        Text(
          "\(actual.formatted(.number)) / \(expected.formatted(.number))",
          comment: "Diagnostic comparison showing found count versus expected count."
        )
        .appFont(AppTextRole.footnote.weight(.medium).monospacedDigits())
        .foregroundStyle(theme.semantic(statusTone))
      }
      .padding(.vertical, Space.md)

      if showsHairline {
        CatbirdHairline(extent: .fullWidth)
      }
    }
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

    RepositoryDiagnosticsView(repository: sampleRepository)
      .modelContainer(for: [RepositoryRecord.self, ParsedPost.self], inMemory: true)
  }
#endif
