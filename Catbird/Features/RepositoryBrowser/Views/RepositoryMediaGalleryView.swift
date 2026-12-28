import OSLog
import SwiftData
import SwiftUI

private let repositoryMediaLogger = Logger(subsystem: "blue.catbird", category: "RepositoryMediaGallery")

// MARK: - Media Blob References Browser

/// Single-stack archival list for browsing media blob references parsed from a CAR repository.
struct RepositoryMediaGalleryView: View {
  let repository: RepositoryRecord
  @Binding var searchQuery: String
  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @State private var viewModel: MediaGalleryViewModel
  @State private var selectedMedia: ParsedMedia?
  @State private var showingMediaAnalytics = false

  init(repository: RepositoryRecord, searchQuery: Binding<String> = .constant("")) {
    self.repository = repository
    self._searchQuery = searchQuery
    self._viewModel = State(wrappedValue: MediaGalleryViewModel(repositoryID: repository.id))
  }

  var body: some View {
    VStack(spacing: 0) {
      filterControlsBar

      CatbirdHairline()

      if viewModel.mediaItems.isEmpty && !viewModel.isLoading {
        emptyMediaView
      } else {
        mediaContentView
      }
    }
    .background(theme.surface(.canvas))
    .sheet(isPresented: $showingMediaAnalytics) {
      MediaAnalyticsView(viewModel: viewModel)
    }
    .sheet(item: $selectedMedia) { media in
      MediaDetailView(media: media, repository: repository)
    }
    .onAppear {
      viewModel.setModelContext(modelContext)
      viewModel.searchQuery = searchQuery
      if viewModel.mediaItems.isEmpty {
        viewModel.loadMediaItems()
      }
    }
    .onChange(of: searchQuery) { _, newValue in
      viewModel.searchQuery = newValue
    }
  }

  // MARK: - Inline Filter Controls

  private var filterControlsBar: some View {
    HStack(spacing: Space.sm) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(MediaTypeFilter.allCases, id: \.self) { filter in
            CatbirdChip(
              title: Text(verbatim: filter.displayName),
              isSelected: viewModel.mediaTypeFilter == filter,
              size: .sm
            ) {
              viewModel.mediaTypeFilter = filter
            }
          }
        }
        .padding(.leading, Space.screenMargin)
        .padding(.vertical, Space.xs)
      }

      Menu {
        Button("Refresh", systemImage: "arrow.clockwise") {
          viewModel.loadMediaItems()
        }

        Button("Analytics", systemImage: "chart.bar") {
          showingMediaAnalytics = true
        }

        Picker("Sort Order", selection: $viewModel.sortOrder) {
          ForEach(MediaSortOrder.allCases, id: \.self) { order in
            Label(order.displayName, systemImage: order.systemImage).tag(order)
          }
        }

        Toggle("Show Parse Errors", isOn: $viewModel.showParseErrors)
      } label: {
        Image(systemName: "line.3.horizontal.decrease.circle")
          .catbirdSymbol(.toolbar)
          .foregroundStyle(theme.text(.primary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(Text("Sort and Analytics Options"))
      .padding(.trailing, Space.sm)
    }
  }

  // MARK: - Media Content View

  private var mediaContentView: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Space.xl) {
        CatbirdNotice(
          tone: .info,
          title: Text("Blob References Only"),
          message: Text(
            "CAR archives store ATProto blob CIDs and metadata rather than binary image or video files."
          )
        )

        VStack(alignment: .leading, spacing: 0) {
          ArchivalSectionLabel("Media References") {
            HStack(spacing: Space.sm) {
              Text(viewModel.filteredMediaItems.count, format: .number)
                .appFont(AppTextRole.caption2.monospacedDigits())
                .foregroundStyle(theme.text(.secondary))

              if viewModel.totalMediaSize > 0 {
                Text(verbatim: "·")
                  .appFont(AppTextRole.caption2)
                  .foregroundStyle(theme.text(.secondary))

                Text(
                  verbatim: ByteCountFormatter.string(
                    fromByteCount: viewModel.totalMediaSize,
                    countStyle: .file
                  )
                )
                .appFont(AppTextRole.caption2.monospacedDigits())
                .foregroundStyle(theme.text(.secondary))
              }
            }
          }

          if viewModel.filteredMediaItems.isEmpty && !viewModel.isLoading {
            ArchivalEmptyState(
              systemImage: "magnifyingglass",
              title: "No Matching Media References",
              message: "Try adjusting your search query or media type filter.",
              actionTitle: "Reset Filters"
            ) {
              viewModel.mediaTypeFilter = .all
              viewModel.showParseErrors = false
              searchQuery = ""
            }
          } else {
            ForEach(viewModel.filteredMediaItems, id: \.id) { media in
              MediaBlobReferenceRow(media: media) {
                selectedMedia = media
              }
              CatbirdHairline()
            }
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.lg)
      .catbirdMeasure(.feed)
    }
    .refreshable {
      viewModel.loadMediaItems()
    }
  }

  // MARK: - Empty Media View

  private var emptyMediaView: some View {
    ArchivalEmptyState(
      systemImage: "photo.stack",
      title: "No Media References",
      message:
        "No media references found in this repository. This could indicate parsing issues or no media attachments in the backup.",
      actionTitle: "Retry Loading",
      action: { viewModel.loadMediaItems() }
    )
  }
}

// MARK: - Media Gallery ViewModel

@MainActor
@Observable
final class MediaGalleryViewModel {
  private let repositoryID: UUID
  private var modelContext: ModelContext?

  var mediaItems: [ParsedMedia] = []
  var isLoading = false
  var errorMessage: String?
  var searchQuery = ""
  var sortOrder: MediaSortOrder = .dateDescending
  var mediaTypeFilter: MediaTypeFilter = .all
  var showParseErrors = false

  init(repositoryID: UUID) {
    self.repositoryID = repositoryID
  }

  func setModelContext(_ context: ModelContext) {
    self.modelContext = context
  }

  var filteredMediaItems: [ParsedMedia] {
    var filtered = mediaItems

    if !searchQuery.isEmpty {
      filtered = filtered.filter { media in
        media.altText?.localizedCaseInsensitiveContains(searchQuery) == true
          || media.mimeType?.localizedCaseInsensitiveContains(searchQuery) == true
          || media.blobCID.localizedCaseInsensitiveContains(searchQuery)
          || media.recordKey.localizedCaseInsensitiveContains(searchQuery)
      }
    }

    switch mediaTypeFilter {
    case .all:
      break
    case .images:
      filtered = filtered.filter { $0.mediaType.lowercased().contains("image") }
    case .videos:
      filtered = filtered.filter { $0.mediaType.lowercased().contains("video") }
    case .unknown:
      filtered = filtered.filter {
        !$0.mediaType.lowercased().contains("image") && !$0.mediaType.lowercased().contains("video")
      }
    }

    if !showParseErrors {
      filtered = filtered.filter { $0.parseSuccessful }
    }

    switch sortOrder {
    case .dateAscending:
      filtered.sort { $0.discoveredAt < $1.discoveredAt }
    case .dateDescending:
      filtered.sort { $0.discoveredAt > $1.discoveredAt }
    case .size:
      filtered.sort { ($0.size ?? 0) > ($1.size ?? 0) }
    case .confidence:
      filtered.sort { $0.parseConfidence > $1.parseConfidence }
    case .type:
      filtered.sort { $0.mediaType < $1.mediaType }
    }

    return filtered
  }

  var mediaByType: [String: Int] {
    Dictionary(grouping: filteredMediaItems) { $0.mediaType }
      .mapValues { $0.count }
  }

  var totalMediaSize: Int64 {
    filteredMediaItems.compactMap { $0.size }.reduce(0, +)
  }

  func loadMediaItems() {
    guard let modelContext = modelContext else { return }

    isLoading = true
    errorMessage = nil

    do {
      let descriptor = FetchDescriptor<ParsedMedia>(
        sortBy: [SortDescriptor(\.discoveredAt, order: .reverse)]
      )
      let allMedia = try modelContext.fetch(descriptor)
      mediaItems = allMedia.filter { $0.repositoryRecordID == repositoryID }
    } catch {
      repositoryMediaLogger.error("Failed to load repository media: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(
          localized: "load media",
          comment: "Action phrase for error shown when loading repository media references fails."
        )
      )
    }

    isLoading = false
  }
}

// MARK: - Supporting Views

private struct MediaBlobReferenceRow: View {
  let media: ParsedMedia
  let onTap: () -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: onTap) {
      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
          MediaTypeIcon(type: media.mediaType)

          Text(verbatim: media.mimeType ?? media.mediaType.capitalized)
            .appFont(AppTextRole.footnote.weight(.medium))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)

          Spacer(minLength: Space.sm)

          if media.size != nil {
            Text(verbatim: media.formattedSize)
              .appFont(AppTextRole.caption.monospacedDigits())
              .foregroundStyle(theme.text(.secondary))
          }

          if !media.parseSuccessful {
            Image(systemName: "exclamationmark.triangle.fill")
              .catbirdSymbol(.compact)
              .foregroundStyle(CatbirdTone.warning.color(in: theme))
          }
        }

        Text(verbatim: ArchivalIdentifierFormatter.truncatedHash(media.blobCID))
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)

        if let altText = media.altText, !altText.isEmpty {
          Text(altText)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        }

        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
          Text(verbatim: ArchivalIdentifierFormatter.truncatedRecordURI(recordKey: media.recordKey))
            .appFont(AppTextRole.caption2.monospaced())
            .foregroundStyle(theme.text(.secondary))

          Spacer(minLength: Space.sm)

          Text(media.discoveredAt, format: Date.FormatStyle(date: .abbreviated, time: .omitted))
            .appFont(AppTextRole.caption2.monospacedDigits())
            .foregroundStyle(theme.text(.secondary))
        }
      }
      .padding(.vertical, Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

private struct MediaTypeIcon: View {
  let type: String
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Group {
      let lowercaseType = type.lowercased()
      if lowercaseType.contains("image") {
        Image(systemName: "photo.fill")
          .foregroundStyle(theme.accentText)
      } else if lowercaseType.contains("video") {
        Image(systemName: "video.fill")
          .foregroundStyle(CatbirdTone.info.color(in: theme))
      } else {
        Image(systemName: "doc.fill")
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .catbirdSymbol(.compact)
  }
}

// MARK: - Media Detail View

private struct MediaDetailView: View {
  let media: ParsedMedia
  let repository: RepositoryRecord
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
              MediaTypeIcon(type: media.mediaType)
              Text(verbatim: media.mimeType ?? media.mediaType.capitalized)
                .appFont(AppTextRole.title3.weight(.semibold))
                .foregroundStyle(theme.text(.primary))
              Spacer()
              RepositoryConfidenceBadge(confidence: media.parseConfidence)
            }

            Text(
              "Discovered \(media.discoveredAt.formatted(.relative(presentation: .named)))",
              comment:
                "Relative time label showing when a media reference was discovered, e.g. 'Discovered 2 hours ago'."
            )
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
          }

          CatbirdNotice(
            tone: .info,
            title: Text("Blob Reference"),
            message: Text(
              "Binary media payloads are not embedded in ATProto CAR backups. This record preserves the blob CID, MIME metadata, and alt text."
            )
          )

          if let altText = media.altText, !altText.isEmpty {
            VStack(alignment: .leading, spacing: Space.sm) {
              ArchivalSectionLabel("Alt Text")

              Text(altText)
                .appFont(AppTextRole.body)
                .foregroundStyle(theme.text(.primary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.lg)
                .background(theme.surface(.card))
                .catbirdClip(.sm)
            }
          }

          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Metadata")
            ArchivalKeyValueRow(label: "Media Type", value: media.mediaType)
            ArchivalKeyValueRow(
              label: "MIME Type",
              value: media.mimeType
                ?? String(localized: "Unknown", comment: "Fallback label when media MIME type is unknown.")
            )
            ArchivalKeyValueRow(label: "Size", value: media.formattedSize)
            ArchivalKeyValueRow(
              label: "Confidence",
              value: media.parseConfidence.formatted(.percent.precision(.fractionLength(1)))
            )
            ArchivalKeyValueRow(
              label: "Parse Status",
              value: media.parseSuccessful
                ? String(localized: "Success", comment: "Record parse status when parsing succeeded.")
                : String(localized: "Failed", comment: "Record parse status when parsing failed."),
              tone: media.parseSuccessful ? .success : .danger,
              showsHairline: false
            )
          }

          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Technical Details")
            ArchivalKeyValueRow(label: "Blob CID", value: media.blobCID, isMonospaced: true)
            ArchivalKeyValueRow(
              label: "Record Key",
              value: media.recordKey,
              isMonospaced: true,
              showsHairline: media.aspectRatio != nil
            )
            if let aspectRatio = media.aspectRatio {
              ArchivalKeyValueRow(
                label: "Aspect Ratio",
                value: aspectRatio,
                showsHairline: false
              )
            }
          }

          if !media.parseSuccessful {
            CatbirdNotice(
              tone: .error,
              title: Text("Parse Error"),
              message: Text(
                media.parseErrorMessage
                  ?? String(
                    localized: "Unknown parsing error",
                    comment: "Fallback message when a media record failed to parse without a specific error message."
                  )
              )
            )
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.lg)
        .catbirdMeasure(.feed)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Media Reference")
      .modifier(ArchivalInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .automatic) {
          Button("Close") {
            dismiss()
          }
        }
      }
      .modifier(RepositoryRawDataSheet(rawCBORData: media.rawCBORData))
    }
  }
}

// MARK: - Analytics View

private struct MediaAnalyticsView: View {
  var viewModel: MediaGalleryViewModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Summary")
            ArchivalKeyValueRow(
              label: "Total Media",
              value: viewModel.mediaItems.count.formatted(.number)
            )
            ArchivalKeyValueRow(
              label: "Media Types",
              value: viewModel.mediaByType.count.formatted(.number)
            )
            ArchivalKeyValueRow(
              label: "Total Size",
              value: ByteCountFormatter.string(fromByteCount: viewModel.totalMediaSize, countStyle: .file)
            )
            ArchivalKeyValueRow(
              label: "Avg Confidence",
              value: averageConfidence.formatted(.percent.precision(.fractionLength(1))),
              showsHairline: false
            )
          }

          VStack(alignment: .leading, spacing: 0) {
            ArchivalSectionLabel("Media Types")
            let sortedTypes = Array(viewModel.mediaByType.keys.sorted())
            ForEach(Array(sortedTypes.enumerated()), id: \.element) { index, type in
              ArchivalKeyValueRow(
                label: LocalizedStringResource(stringLiteral: type.capitalized),
                value: (viewModel.mediaByType[type] ?? 0).formatted(.number),
                showsHairline: index < sortedTypes.count - 1
              )
            }
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.lg)
        .catbirdMeasure(.feed)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Analytics")
      .modifier(ArchivalInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .automatic) {
          Button("Done") {
            dismiss()
          }
        }
      }
    }
  }

  private var averageConfidence: Double {
    guard !viewModel.mediaItems.isEmpty else { return 0 }
    let total = viewModel.mediaItems.reduce(0) { $0 + $1.parseConfidence }
    return total / Double(viewModel.mediaItems.count)
  }
}

// MARK: - Supporting Types

enum MediaTypeFilter: String, CaseIterable {
  case all
  case images
  case videos
  case unknown

  var displayName: String {
    switch self {
    case .all:
      return String(localized: "All Types", comment: "Media filter option showing all media types.")
    case .images:
      return String(localized: "Images", comment: "Media filter option showing only images.")
    case .videos:
      return String(localized: "Videos", comment: "Media filter option showing only videos.")
    case .unknown:
      return String(localized: "Unknown", comment: "Media filter option showing unrecognized media types.")
    }
  }
}

enum MediaSortOrder: String, CaseIterable {
  case dateAscending = "date_asc"
  case dateDescending = "date_desc"
  case size
  case confidence
  case type

  var displayName: String {
    switch self {
    case .dateAscending:
      return String(localized: "Oldest First", comment: "Sort order option from oldest to newest.")
    case .dateDescending:
      return String(localized: "Newest First", comment: "Sort order option from newest to oldest.")
    case .size:
      return String(localized: "File Size", comment: "Sort order option by media file size.")
    case .confidence:
      return String(localized: "Parse Confidence", comment: "Sort order option by record parsing confidence score.")
    case .type:
      return String(localized: "Media Type", comment: "Sort order option grouping by media type.")
    }
  }

  var systemImage: String {
    switch self {
    case .dateAscending:
      return "arrow.up"
    case .dateDescending:
      return "arrow.down"
    case .size:
      return "internaldrive"
    case .confidence:
      return "checkmark.circle"
    case .type:
      return "textformat"
    }
  }
}

#if DEBUG
  #Preview {
    let sampleRepository = RepositoryRecord(
      backupRecordID: UUID(),
      userDID: "did:plc:example",
      userHandle: "alice.bsky.social",
      originalCarSize: 1_024_000
    )

    return RepositoryMediaGalleryView(repository: sampleRepository)
      .modelContainer(for: [RepositoryRecord.self, ParsedMedia.self], inMemory: true)
  }
#endif
