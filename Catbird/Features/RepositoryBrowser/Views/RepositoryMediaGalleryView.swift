import SwiftUI
import SwiftData
import OSLog

private let repositoryMediaLogger = Logger(subsystem: "blue.catbird", category: "RepositoryMediaGallery")

// MARK: - Media Gallery

/// Gallery view for browsing media references from repository data
/// This shows parsing results of media attachments and references
struct RepositoryMediaGalleryView: View {
    let repository: RepositoryRecord
    @Environment(\.modelContext) private var modelContext
    @State private var viewModel: MediaGalleryViewModel
    @State private var selectedMedia: ParsedMedia?
    @State private var showingMediaAnalytics = false
    @State private var selectedLayoutMode: MediaLayoutMode = .grid
    
    init(repository: RepositoryRecord) {
        self.repository = repository
        self._viewModel =  State(wrappedValue: MediaGalleryViewModel(repositoryID: repository.id))
    }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Experimental warning header
                RepositoryExperimentalHeader(
                    title: "MEDIA GALLERY",
                    subtitle: Text(
                        "Media references parsed from \(repository.userHandle)'s repository. Actual media files not available.",
                        comment: "Disclaimer header on repository media gallery. Placeholder is the repository owner's handle."
                    ),
                    stats: [
                        RepositoryExperimentalStat(label: "Media Items", value: repository.mediaCount.formatted(.number)),
                        RepositoryExperimentalStat(label: "Success Rate", value: repository.successRate),
                        RepositoryExperimentalStat(label: "Confidence", value: repository.parsingConfidenceScore.formatted(.percent.precision(.fractionLength(0))))
                    ]
                )
                    .background(Color(platformColor: PlatformColor.platformSystemGroupedBackground))
                
                // Main content
                if viewModel.mediaItems.isEmpty && !viewModel.isLoading {
                    emptyMediaView
                } else {
                    mediaContentView
                }
            }
            .navigationTitle("Media Gallery")
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Picker("Layout", selection: $selectedLayoutMode) {
                        ForEach(MediaLayoutMode.allCases, id: \.self) { mode in
                            Label(mode.displayName, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                }
                
                ToolbarItem(placement: .automatic) {
                    Menu {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            viewModel.loadMediaItems()
                        }
                        
                        Button("Analytics", systemImage: "chart.bar") {
                            showingMediaAnalytics = true
                        }
                        
                        Picker("Media Type", selection: $viewModel.mediaTypeFilter) {
                            ForEach(MediaTypeFilter.allCases, id: \.self) { filter in
                                Text(filter.displayName).tag(filter)
                            }
                        }
                        
                        Picker("Sort Order", selection: $viewModel.sortOrder) {
                            ForEach(MediaSortOrder.allCases, id: \.self) { order in
                                Label(order.displayName, systemImage: order.systemImage).tag(order)
                            }
                        }
                        
                        Toggle("Show Parse Errors", isOn: $viewModel.showParseErrors)
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .searchable(text: $viewModel.searchQuery, prompt: "Search media...")
            .sheet(isPresented: $showingMediaAnalytics) {
                MediaAnalyticsView(viewModel: viewModel)
            }
            .sheet(item: $selectedMedia) { media in
                MediaDetailView(media: media, repository: repository)
            }
        }
        .onAppear {
            viewModel.setModelContext(modelContext)
            viewModel.loadMediaItems()
        }
    }
    
    // MARK: - Media Content View
    
    private var mediaContentView: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                // Summary section
                MediaSummaryView(viewModel: viewModel)
                    .padding(.horizontal)
                
                // Media gallery
                switch selectedLayoutMode {
                case .grid:
                    mediaGridView
                case .list:
                    mediaListView
                case .timeline:
                    mediaTimelineView
                }
            }
            .padding(.vertical)
        }
        .refreshable {
            viewModel.loadMediaItems()
        }
    }
    
    // MARK: - Media Grid View
    
    private var mediaGridView: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
            spacing: 8
        ) {
            ForEach(viewModel.filteredMediaItems, id: \.id) { media in
                MediaGridItem(media: media) {
                    selectedMedia = media
                }
            }
        }
        .padding(.horizontal)
    }
    
    // MARK: - Media List View
    
    private var mediaListView: some View {
        LazyVStack(spacing: 8) {
            ForEach(viewModel.filteredMediaItems, id: \.id) { media in
                MediaListItem(media: media) {
                    selectedMedia = media
                }
                .padding(.horizontal)
            }
        }
    }
    
    // MARK: - Media Timeline View
    
    private var mediaTimelineView: some View {
        LazyVStack(spacing: 16) {
            ForEach(viewModel.groupedMediaItems, id: \.date) { group in
                VStack(alignment: .leading, spacing: 12) {
                    // Date header
                    HStack {
                        Text(group.date, style: .date)
                            .appFont(AppTextRole.headline)
                            .fontWeight(.semibold)
                        
                        Spacer()
                        
                        Text("\(group.mediaItems.count) items", comment: "Count of media items for a specific date in the repository media gallery.")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)
                    
                    // Media items for this date
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2),
                        spacing: 8
                    ) {
                        ForEach(group.mediaItems, id: \.id) { media in
                            MediaGridItem(media: media) {
                                selectedMedia = media
                            }
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
    
    // MARK: - Empty Media View
    
    private var emptyMediaView: some View {
        VStack(spacing: 20) {
            Image(systemName: "photo.stack")
                .appFont(size: 64)
                .foregroundStyle(.secondary)
            
            Text("No Media References")
                .appFont(AppTextRole.title2)
                .fontWeight(.semibold)
            
            Text("No media references found in this repository. This could indicate parsing issues or no media attachments in the backup.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            
            Button("Retry Loading") {
                viewModel.loadMediaItems()
            }
            .buttonStyle(.catbird(.tonal))
        }
        .padding()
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
        
        // Apply search filter
        if !searchQuery.isEmpty {
            filtered = filtered.filter { media in
                media.altText?.localizedCaseInsensitiveContains(searchQuery) == true ||
                media.mimeType?.localizedCaseInsensitiveContains(searchQuery) == true ||
                media.recordKey.localizedCaseInsensitiveContains(searchQuery)
            }
        }
        
        // Apply media type filter
        switch mediaTypeFilter {
        case .all:
            break
        case .images:
            filtered = filtered.filter { $0.mediaType.lowercased().contains("image") }
        case .videos:
            filtered = filtered.filter { $0.mediaType.lowercased().contains("video") }
        case .unknown:
            filtered = filtered.filter { !$0.mediaType.lowercased().contains("image") && !$0.mediaType.lowercased().contains("video") }
        }
        
        // Apply parse error filter
        if !showParseErrors {
            filtered = filtered.filter { $0.parseSuccessful }
        }
        
        // Apply sort order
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
    
    var groupedMediaItems: [MediaGroup] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filteredMediaItems) { media in
            calendar.startOfDay(for: media.discoveredAt)
        }
        
        return grouped.map { date, mediaItems in
            MediaGroup(date: date, mediaItems: mediaItems.sorted { $0.discoveredAt > $1.discoveredAt })
        }.sorted { $0.date > $1.date }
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

private struct MediaSummaryView: View {
     var viewModel: MediaGalleryViewModel
    
    var body: some View {
        VStack(spacing: 12) {
            // Type breakdown
            LazyVGrid(columns: [
                GridItem(.flexible()),
                GridItem(.flexible()),
                GridItem(.flexible())
            ], spacing: 12) {
                ForEach(Array(viewModel.mediaByType.keys.sorted()), id: \.self) { type in
                    MediaTypeSummary(
                        type: type,
                        count: viewModel.mediaByType[type] ?? 0
                    )
                }
            }
            
            // Total size
            if viewModel.totalMediaSize > 0 {
                HStack {
                    Text("Total Size:")
                        .appFont(AppTextRole.headline)
                    
                    Spacer()
                    
                    Text(ByteCountFormatter.string(fromByteCount: viewModel.totalMediaSize, countStyle: .file))
                        .appFont(AppTextRole.headline)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.accentColor)
                }
                .padding()
                .background(Color(platformColor: PlatformColor.platformSecondarySystemGroupedBackground))
                .clipShape(Radius.sm.shape)
            }
        }
    }
}

private struct MediaTypeSummary: View {
    let type: String
    let count: Int
    
    private var displayInfo: (name: String, icon: String, color: Color) {
        let lowercaseType = type.lowercased()
        if lowercaseType.contains("image") {
            return (String(localized: "Images", comment: "Media category label for images."), "photo", .blue)
        } else if lowercaseType.contains("video") {
            return (String(localized: "Videos", comment: "Media category label for videos."), "video", .red)
        } else {
            return (type.capitalized, "doc", .gray)
        }
    }
    
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: displayInfo.icon)
                .appFont(AppTextRole.title2)
                .foregroundStyle(displayInfo.color)
            
            Text(count, format: .number)
                .appFont(AppTextRole.title3)
                .fontWeight(.bold)
                .foregroundStyle(displayInfo.color)
            
            Text(displayInfo.name)
                .appFont(AppTextRole.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(displayInfo.color.opacity(0.1))
        .clipShape(Radius.sm.shape)
    }
}

private struct MediaGridItem: View {
    let media: ParsedMedia
    let onTap: () -> Void
    
    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 8) {
                // Media placeholder
                ZStack {
                    Radius.sm.shape
                        .fill(mediaTypeColor.opacity(0.3))
                        .aspectRatio(1, contentMode: .fit)
                    
                    VStack(spacing: 4) {
                        Image(systemName: mediaTypeIcon)
                            .appFont(AppTextRole.title2)
                            .foregroundStyle(mediaTypeColor)
                        
                        if let size = media.size {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .appFont(AppTextRole.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    
                    // Confidence badge in corner
                    VStack {
                        HStack {
                            Spacer()
                            RepositoryConfidenceBadge(confidence: media.parseConfidence)
                        }
                        Spacer()
                    }
                    .padding(4)
                }
                
                // Alt text preview
                if let altText = media.altText, !altText.isEmpty {
                    Text(altText)
                        .appFont(AppTextRole.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    private var mediaTypeIcon: String {
        let lowercaseType = media.mediaType.lowercased()
        if lowercaseType.contains("image") {
            return "photo"
        } else if lowercaseType.contains("video") {
            return "video"
        } else {
            return "doc"
        }
    }
    
    private var mediaTypeColor: Color {
        let lowercaseType = media.mediaType.lowercased()
        if lowercaseType.contains("image") {
            return .blue
        } else if lowercaseType.contains("video") {
            return .red
        } else {
            return .gray
        }
    }
}

private struct MediaListItem: View {
    let media: ParsedMedia
    let onTap: () -> Void
    
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                // Media type icon
                ZStack {
                    Circle()
                        .fill(mediaTypeColor.opacity(0.2))
                        .frame(width: 50, height: 50)
                    
                    Image(systemName: mediaTypeIcon)
                        .appFont(AppTextRole.title3)
                        .foregroundStyle(mediaTypeColor)
                }
                
                // Media info
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: media.mediaType.capitalized)
                        .appFont(AppTextRole.headline)
                        .foregroundStyle(.primary)
                    
                    if let mimeType = media.mimeType {
                        Text(verbatim: mimeType)
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(.secondary)
                    }
                    
                    if let altText = media.altText, !altText.isEmpty {
                        Text(altText)
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                
                Spacer()
                
                // Details
                VStack(alignment: .trailing, spacing: 4) {
                    if let _ = media.size {
                        Text(media.formattedSize)
                            .appFont(AppTextRole.caption)
                            .fontWeight(.medium)
                    }
                    
                    RepositoryConfidenceBadge(confidence: media.parseConfidence)
                    
                    if !media.parseSuccessful {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .appFont(AppTextRole.caption)
                    }
                }
            }
            .padding()
            .background(Color(platformColor: PlatformColor.platformSecondarySystemGroupedBackground))
            .clipShape(Radius.sm.shape)
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    private var mediaTypeIcon: String {
        let lowercaseType = media.mediaType.lowercased()
        if lowercaseType.contains("image") {
            return "photo"
        } else if lowercaseType.contains("video") {
            return "video"
        } else {
            return "doc"
        }
    }
    
    private var mediaTypeColor: Color {
        let lowercaseType = media.mediaType.lowercased()
        if lowercaseType.contains("image") {
            return .blue
        } else if lowercaseType.contains("video") {
            return .red
        } else {
            return .gray
        }
    }
}

// MARK: - Media Detail View

private struct MediaDetailView: View {
    let media: ParsedMedia
    let repository: RepositoryRecord
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Media header
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Media Details")
                                .appFont(AppTextRole.title2)
                                .fontWeight(.bold)
                            
                            Spacer()
                            
                            MediaTypeIcon(type: media.mediaType)
                        }
                        
                        Text(
                            "Discovered \(media.discoveredAt.formatted(.relative(presentation: .named)))",
                            comment: "Relative time label showing when a media reference was discovered, e.g. 'Discovered 2 hours ago'."
                        )
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    
                    Divider()
                    
                    // Media preview placeholder
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Media Preview")
                            .appFont(AppTextRole.headline)
                        
                        ZStack {
                            Radius.md.shape
                                .fill(Color(platformColor: PlatformColor.platformSecondarySystemGroupedBackground))
                                .frame(height: 200)
                            
                            VStack(spacing: 12) {
                                Image(systemName: mediaTypeIcon)
                                    .appFont(size: 48)
                                    .foregroundStyle(.secondary)
                                
                                Text("PREVIEW UNAVAILABLE")
                                    .appFont(AppTextRole.caption)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.orange)
                                
                                Text("Media files not available in repository parsing")
                                    .appFont(AppTextRole.caption2)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    }
                    
                    // Media metadata
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Metadata")
                            .appFont(AppTextRole.headline)
                        
                        MediaMetadataGrid(media: media)
                    }
                    
                    // Technical details
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Technical Details")
                            .appFont(AppTextRole.headline)
                        
                        MediaTechnicalDetailsView(media: media)
                    }
                    
                    if !media.parseSuccessful {
                        VStack(alignment: .leading, spacing: 12) {
                            CatbirdNotice(
                                tone: .error,
                                title: Text("Parse Error"),
                                message: Text(
                                  media.parseErrorMessage
                                    ?? String(localized: "Unknown parsing error", comment: "Fallback message when a media record failed to parse without a specific error message.")))
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Media Detail")
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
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
    
    private var mediaTypeIcon: String {
        let lowercaseType = media.mediaType.lowercased()
        if lowercaseType.contains("image") {
            return "photo"
        } else if lowercaseType.contains("video") {
            return "video"
        } else {
            return "doc"
        }
    }
}

private struct MediaTypeIcon: View {
    let type: String
    
    var body: some View {
        Group {
            let lowercaseType = type.lowercased()
            if lowercaseType.contains("image") {
                Image(systemName: "photo.fill")
                    .foregroundStyle(Color.accentColor)
            } else if lowercaseType.contains("video") {
                Image(systemName: "video.fill")
                    .foregroundStyle(.red)
            } else {
                Image(systemName: "doc.fill")
                    .foregroundStyle(.gray)
            }
        }
        .appFont(AppTextRole.caption)
    }
}

private struct MediaMetadataGrid: View {
    let media: ParsedMedia
    
    var body: some View {
        LazyVGrid(columns: [
            GridItem(.flexible()),
            GridItem(.flexible())
        ], spacing: 12) {
            RepositoryMetadataItem(label: "Media Type", value: media.mediaType)
            RepositoryMetadataItem(
                label: "MIME Type",
                value: media.mimeType ?? String(localized: "Unknown", comment: "Fallback label when media MIME type is unknown.")
            )
            RepositoryMetadataItem(label: "Size", value: media.formattedSize)
            RepositoryMetadataItem(label: "Confidence", value: media.parseConfidence.formatted(.percent.precision(.fractionLength(1))))
            RepositoryMetadataItem(
                label: "Alt Text",
                value: media.altText ?? String(localized: "None", comment: "Fallback label when media has no alt text.")
            )
            RepositoryMetadataItem(
                label: "Parse Status",
                value: media.parseSuccessful
                    ? String(localized: "Success", comment: "Record parse status when parsing succeeded.")
                    : String(localized: "Failed", comment: "Record parse status when parsing failed.")
            )
        }
    }
}

private struct MediaTechnicalDetailsView: View {
    let media: ParsedMedia
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Blob CID:", comment: "Label for the blob Content Identifier (CID) of a media attachment.")
                    .fontWeight(.medium)
                Spacer()
                Text(verbatim: media.blobCID)
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            
            HStack {
                Text("Record Key:")
                    .fontWeight(.medium)
                Spacer()
                Text(verbatim: media.recordKey)
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            
            if let aspectRatio = media.aspectRatio {
                HStack {
                    Text("Aspect Ratio:")
                        .fontWeight(.medium)
                    Spacer()
                    Text(verbatim: aspectRatio)
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(Color(platformColor: PlatformColor.platformSecondarySystemGroupedBackground))
        .clipShape(Radius.sm.shape)
    }
}

// MARK: - Analytics View

private struct MediaAnalyticsView: View {
     var viewModel: MediaGalleryViewModel
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Summary statistics
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Media Analytics")
                            .appFont(AppTextRole.title2)
                            .fontWeight(.bold)
                        
                        LazyVGrid(columns: [
                            GridItem(.flexible()),
                            GridItem(.flexible())
                        ], spacing: 12) {
                            RepositoryAnalyticsCard(
                                title: "Total Media",
                                value: viewModel.mediaItems.count.formatted(.number),
                                icon: "photo.stack",
                                tone: .accent
                            )
                            
                            RepositoryAnalyticsCard(
                                title: "Media Types",
                                value: viewModel.mediaByType.count.formatted(.number),
                                icon: "list.bullet",
                                tone: .success
                            )
                            
                            RepositoryAnalyticsCard(
                                title: "Total Size",
                                value: ByteCountFormatter.string(fromByteCount: viewModel.totalMediaSize, countStyle: .file),
                                icon: "internaldrive",
                                tone: .info
                            )
                            
                            RepositoryAnalyticsCard(
                                title: "Avg Confidence",
                                value: averageConfidence.formatted(.percent.precision(.fractionLength(1))),
                                icon: "chart.bar",
                                tone: .warning
                            )
                        }
                    }
                    
                    // Type breakdown
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Media Types")
                            .appFont(AppTextRole.headline)
                        
                        ForEach(Array(viewModel.mediaByType.keys.sorted()), id: \.self) { type in
                            HStack {
                                MediaTypeIcon(type: type)
                                Text(verbatim: type.capitalized)
                                    .fontWeight(.medium)
                                Spacer()
                                Text(viewModel.mediaByType[type] ?? 0, format: .number)
                                    .fontWeight(.bold)
                            }
                            .padding()
                            .background(Color(platformColor: PlatformColor.platformSecondarySystemGroupedBackground))
                            .clipShape(Radius.sm.shape)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Analytics")
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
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

struct MediaGroup {
    let date: Date
    let mediaItems: [ParsedMedia]
}

enum MediaLayoutMode: String, CaseIterable {
    case grid = "grid"
    case list = "list"
    case timeline = "timeline"
    
    var displayName: String {
        switch self {
        case .grid:
            return String(localized: "Grid", comment: "Media gallery layout option showing a photo grid.")
        case .list:
            return String(localized: "List", comment: "Media gallery layout option showing a vertical list.")
        case .timeline:
            return String(localized: "Timeline", comment: "Media gallery layout option grouped by date.")
        }
    }
    
    var systemImage: String {
        switch self {
        case .grid:
            return "square.grid.3x3"
        case .list:
            return "list.bullet"
        case .timeline:
            return "calendar"
        }
    }
}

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

#Preview {
    let sampleRepository = RepositoryRecord(
        backupRecordID: UUID(),
        userDID: "did:plc:example",
        userHandle: "alice.bsky.social",
        originalCarSize: 1024000
    )
    
    return RepositoryMediaGalleryView(repository: sampleRepository)
        .modelContainer(for: [RepositoryRecord.self, ParsedMedia.self], inMemory: true)
}
