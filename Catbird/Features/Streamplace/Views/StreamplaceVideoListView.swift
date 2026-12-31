import Petrel
import SwiftUI

struct StreamplaceVideoListView: View {
  let userDID: String
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var service: StreamplaceService?
  @State private var selectedVideo: StreamplaceService.VideoRecord?
  @State private var activePreviewVideoID: String?
  @Namespace private var videoTransition

  var body: some View {
    Group {
      if let service {
        if service.isLoading && service.videos.isEmpty {
          ProgressView("Loading videos…")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError = service.loadError, service.videos.isEmpty {
          ErrorStateView(
            error: loadError,
            title: String(
              localized: "Couldn’t Load Videos", comment: "Error state title when Streamplace videos fail to load"),
            retryAction: {
              Task {
                service.reset()
                await service.loadVideos(forDID: userDID)
              }
            }
          )
        } else if let errorMessage = service.errorMessage, service.videos.isEmpty {
          ErrorStateView(
            message: errorMessage,
            title: String(localized: "Couldn’t Load Videos", comment: "Error state title when Streamplace videos fail to load"),
            style: .fullScreen,
            retryAction: {
              Task {
                service.reset()
                await service.loadVideos(forDID: userDID)
              }
            }
          )
        } else if service.videos.isEmpty {
          emptyState
        } else {
          videoList(service: service)
        }
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle("Streamplace Videos")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .task {
      guard service == nil, let client = appState.atProtoClient else { return }
    
      let svc = StreamplaceService(client: client)
      service = svc
      await svc.loadVideos(forDID: userDID)
    }
    .refreshable {
      activePreviewVideoID = nil
      guard let service else { return }
      service.reset()
      await service.loadVideos(forDID: userDID)
    }
    .onChange(of: selectedVideo) { _, newValue in
      if newValue != nil {
        activePreviewVideoID = nil
      }
    }
    .onDisappear {
      activePreviewVideoID = nil
    }
    #if os(iOS)
    .fullScreenCover(item: $selectedVideo) { video in
      StreamplaceVideoPlayerView(video: video)
        .navigationTransition(.zoom(sourceID: video.id, in: videoTransition))
    }
    #else
    .sheet(item: $selectedVideo) { video in
      StreamplaceVideoPlayerView(video: video)
    }
    #endif
  }

  @ViewBuilder
  private func videoList(service: StreamplaceService) -> some View {
    List {
      ForEach(service.videos) { video in
        StreamplaceVideoCard(
          video: video,
          thumbnail: service.thumbnails[video.id],
          activePreviewVideoID: $activePreviewVideoID
        )
        .contentShape(Rectangle())
        .onTapGesture {
          activePreviewVideoID = nil
          selectedVideo = video
        }
        .matchedTransitionSource(id: video.id, in: videoTransition)
        .listRowInsets(
          EdgeInsets(
            top: Space.sm,
            leading: Space.screenMargin,
            bottom: Space.sm,
            trailing: Space.screenMargin
          )
        )
        .listRowBackground(Color.clear)
        .onAppear {
          if video == service.videos.last && service.hasMore && !service.isLoading {
            Task { await service.loadVideos(forDID: userDID) }
          }
        }
      }

      if service.isLoading {
        ProgressView()
          .frame(maxWidth: .infinity)
          .padding()
          .listRowSeparator(.hidden)
          .listRowBackground(Color.clear)
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
  }

  private var emptyState: some View {
    VStack(spacing: Space.lg) {
      Spacer()
      Image(systemName: "play.rectangle.fill")
        .appFont(size: 48)
        .foregroundStyle(theme.text(.secondary))
      Text("No Videos")
        .appFont(AppTextRole.title3.weight(.semibold))
        .foregroundStyle(theme.text(.primary))
      Text("This user hasn't published any videos yet.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
        .padding(.horizontal, Space.screenMargin)
      Spacer()
    }
    .frame(maxWidth: .infinity, minHeight: 300)
  }
}
