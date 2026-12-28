import OSLog
import SwiftData
import SwiftUI

private let repositoryMediaLogger = Logger(subsystem: "blue.catbird", category: "RepositoryMediaGallery")

// MARK: - Media Blob Reference Index

/// Structured index of media blob references parsed from the CAR archive.
struct RepositoryMediaGalleryView: View {
  let repository: RepositoryRecord
  @Binding var searchQuery: String

  @Environment(\.modelContext) private var modelContext
  @Environment(\.catbirdTheme) private var theme
  @State private var viewModel: MediaGalleryViewModel
  @State private var selectedMedia: ParsedMedia?
  @State private var showingMediaAnalytics = false

  init(
    repository: RepositoryRecord,
    searchQuery: Binding<String> = .constant("")
  ) {
    self.repository = repository
    self._searchQuery = searchQuery
    self._viewModel = State(wrappedValue: MediaGalleryViewModel(repositoryID: repository.id))
  }

  var body: some View {
    VStack(spacing: 0) {
      mediaControlsBar
      CatbirdHairline(extent: .fullWidth)

      if viewModel.mediaItems.isEmpty && !viewModel.isLoading {
        emptyMediaView
      } else {
        mediaIndexContent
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

  // MARK: - Inline Controls Bar

  private var mediaControlsBar: some View {
    HStack(spacing: Space.sm) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(MediaTypeFilter.allCases, id: \.self) { filter in
            CatbirdChip(
              title: Text(filter.displayName),
              isSelected: viewModel.mediaTypeFilter == filter,
              size: .sm
            ) {
              viewModel.mediaTypeFilter = filter
            }
          }
        }
        .padding(.leading, Space.screenMargin)
      }

      Menu {
        Button("Refresh", systemImage: "arrow.clockwise") {
          viewModel.loadMediaItems()
        }

        Button("Media Analytics", systemImage: "chart.bar") {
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
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.accentText)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .padding(.trailing, Space.sm)
      .accessibilityLabel(Text("Media Filter and Sort Options"))
    }
    .padding(.vertical, Space.xs)
    .catbirdMeasure(.feed)
  }

  // MARK: - Blob Reference List

  private var mediaIndexContent: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        CatbirdNotice(
          tone: .info,
          message: Text(
            "CAR archives store media blob references (CIDs and metadata) rather than binary image or video files."
          )
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.md)

        RepositoryFolioSectionHeader(
          title: "Blob References (\(viewModel.filteredMediaItems.count.formatted(.number)))",
          trailingActionTitle: viewModel.totalMediaSize > 0
            ? LocalizedStringResource(
              stringLiteral: ByteCountFormatter.string(fromByteCount: viewModel.totalMediaSize, countStyle: .file)
            )
            : nil
        ) {
          showingMediaAnalytics = true
        }
        .padding(.horizontal, Space.screenMargin)

        ForEach(viewModel.filteredMediaItems, id: \.id) { media in
          MediaBlobReferenceRow(media: media) {
            selectedMedia = media
          }

          CatbirdHairline(extent: .contentInset())
        }

        if viewModel.isLoading {
          HStack(spacing: Space.sm) {
            ProgressView()
              .progressViewStyle(CircularProgressViewStyle())
            Text("Loading media references…")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }
          .frame(maxWidth: .infinity)
          .padding(Space.lg)
        }
      }
      .catbirdMeasure(.feed)
    }
    .refreshable {
      viewModel.loadMediaItems()
    }
  }

  // MARK: - Empty Media View

  private var emptyMediaView: some View {
    VStack(spacing: Space.xl) {
      Image(systemName: "photo.stack")
        .appFont(AppTextRole.largeTitle)
        .foregroundStyle(theme.text(.secondary))

      Text("No Media References")
        .appFont(AppTextRole.title2.weight(.semibold))
        .foregroundStyle(theme.text(.primary))

      Text(
        "No media references found in this repository. This could indicate parsing issues or no media attachments in the backup."
      )
      .appFont(AppTextRole.body)
      .multilineTextAlignment(.center)
      .foregroundStyle(theme.text(.secondary))

      Button("Retry Loading") {
        viewModel.loadMediaItems()
      }
      .buttonStyle(.catbird(.tonal))
    }
    .padding(Space.screenMargin)
    .catbirdMeasure(.prose)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    guard let modelContext else { return }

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

// MARK: - Blob Reference Row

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
            .appFont(AppTextRole.subheadline.weight(.medium))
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
              .appFont(AppTextRole.caption)
              .foregroundStyle(CatbirdTone.warning.color(in: theme))
          }
        }

        Text(verbatim: media.blobCID)
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
          .truncationMode(.middle)

        if let altText = media.altText, !altText.isEmpty {
          Text(altText)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        }

        HStack(spacing: Space.sm) {
          Text(verbatim: RepositoryIdentifierFormat.truncatedRecordURI(recordKey: media.recordKey))
            .appFont(AppTextRole.caption2.monospaced())
            .foregroundStyle(theme.text(.tertiary))
            .lineLimit(1)

          Text(verbatim: "·")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.tertiary))
            .accessibilityHidden(true)

          Text(media.discoveredAt, format: .dateTime.month(.abbreviated).day().year())
            .appFont(AppTextRole.caption2.monospacedDigits())
            .foregroundStyle(theme.text(.tertiary))

          Spacer(minLength: 0)

          Text(media.parseConfidence, format: .percent.precision(.fractionLength(0)))
            .appFont(AppTextRole.caption2.monospacedDigits())
            .foregroundStyle(theme.text(.tertiary))
        }
      }
      .padding(.horizontal, Space.screenMargin)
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
    let lowercaseType = type.lowercased()
    Group {
      if lowercaseType.contains("image") {
        Image(systemName: "photo")
          .foregroundStyle(theme.accentText)
      } else if lowercaseType.contains("video") {
        Image(systemName: "video")
          .foregroundStyle(theme.semantic(.warning))
      } else {
        Image(systemName: "doc")
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .appFont(AppTextRole.caption)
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
          CatbirdNotice(
            tone: .info,
            title: Text("Blob Reference Only"),
            message: Text(
              "ATProto CAR backups contain cryptographic blob CIDs and metadata, not binary media payloads."
            )
          )

          VStack(alignment: .leading, spacing: 0) {
            RepositoryFolioSectionHeader(title: "Blob Metadata")

            RepositoryFolioRow(label: "Media Type", value: media.mediaType.capitalized)
            RepositoryFolioRow(
              label: "MIME Type",
              value: media.mimeType
                ?? String(localized: "Unknown", comment: "Fallback label when media MIME type is unknown.")
            )
            RepositoryFolioRow(label: "Size", value: media.formattedSize)
            RepositoryFolioRow(
              label: "Discovered",
              value: media.discoveredAt.formatted(date: .abbreviated, time: .shortened)
            )
            RepositoryFolioRow(
              label: "Confidence",
              value: media.parseConfidence.formatted(.percent.precision(.fractionLength(1)))
            )
            RepositoryFolioRow(
              label: "Parse Status",
              value: media.parseSuccessful
                ? String(localized: "Success", comment: "Record parse status when parsing succeeded.")
                : String(localized: "Failed", comment: "Record parse status when parsing failed."),
              valueTone: media.parseSuccessful ? .success : .danger,
              showsHairline: false
            )
          }

          if let altText = media.altText, !altText.isEmpty {
            VStack(alignment: .leading, spacing: Space.sm) {
              RepositoryFolioSectionHeader(title: "Alt Text")

              Text(altText)
                .appFont(AppTextRole.body)
                .foregroundStyle(theme.text(.primary))
                .textSelection(.enabled)
                .padding(.top, Space.xs)
            }
          }

          VStack(alignment: .leading, spacing: 0) {
            RepositoryFolioSectionHeader(title: "Technical Reference")

            RepositoryFolioRow(label: "Blob CID", value: media.blobCID, isMonospaced: true)
            RepositoryFolioRow(
              label: "Linked Record",
              value: media.recordKey,
              isMonospaced: true,
              showsHairline: media.aspectRatio != nil
            )

            if let aspectRatio = media.aspectRatio {
              RepositoryFolioRow(
                label: "Aspect Ratio",
                value: aspectRatio,
                isMonospaced: true,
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
        .padding(Space.screenMargin)
        .catbirdMeasure(.prose)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Blob Reference")
      .modifier(RepositoryInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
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

  private var averageConfidence: Double {
    guard !viewModel.mediaItems.isEmpty else { return 0 }
    let total = viewModel.mediaItems.reduce(0) { $0 + $1.parseConfidence }
    return total / Double(viewModel.mediaItems.count)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xl) {
          VStack(alignment: .leading, spacing: 0) {
            RepositoryFolioSectionHeader(title: "Summary")

            RepositoryFolioRow(
              label: "Total References",
              value: viewModel.mediaItems.count.formatted(.number)
            )
            RepositoryFolioRow(
              label: "Media Types",
              value: viewModel.mediaByType.count.formatted(.number)
            )
            RepositoryFolioRow(
              label: "Referenced Size",
              value: ByteCountFormatter.string(fromByteCount: viewModel.totalMediaSize, countStyle: .file)
            )
            RepositoryFolioRow(
              label: "Average Confidence",
              value: averageConfidence.formatted(.percent.precision(.fractionLength(1))),
              showsHairline: false
            )
          }

          VStack(alignment: .leading, spacing: 0) {
            RepositoryFolioSectionHeader(title: "Breakdown by Type")

            let sortedTypes = Array(viewModel.mediaByType.keys.sorted())
            ForEach(Array(sortedTypes.enumerated()), id: \.element) { index, type in
              RepositoryFolioRow(
                label: LocalizedStringResource(stringLiteral: type.capitalized),
                value: (viewModel.mediaByType[type] ?? 0).formatted(.number),
                showsHairline: index < sortedTypes.count - 1
              )
            }
          }
        }
        .padding(Space.screenMargin)
        .catbirdMeasure(.prose)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Media Analytics")
      .modifier(RepositoryInlineTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            dismiss()
          }
        }
      }
    }
  }
}

// MARK: - Supporting Types

enum MediaTypeFilter: String, CaseIterable {
  case all = "all"
  case images = "images"
  case videos = "videos"
  case unknown = "unknown"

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
  case size = "size"
  case confidence = "confidence"
  case type = "type"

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
