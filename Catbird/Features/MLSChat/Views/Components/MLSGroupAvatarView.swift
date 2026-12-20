import SwiftUI
import ImageIO
import NukeUI
import CatbirdMLSCore

/// Displays a group avatar for MLS group chats.
/// Shows a custom group avatar image (from encrypted metadata) when available,
/// otherwise falls back to a diamond layout of participant avatars.
struct MLSGroupAvatarView: View {
  let participants: [MLSParticipantViewModel]
  let size: CGFloat
  var groupAvatarData: Data? = nil
  var currentUserDID: String? = nil
  @Environment(\.displayScale) private var displayScale
  @State private var decodedAvatar: PlatformImage?

  private struct AvatarDecodeKey: Equatable {
    let data: Data?
    let pixelSize: CGFloat
  }

  // MARK: - Computed Properties

  private var filteredParticipants: [MLSParticipantViewModel] {
    if let did = currentUserDID {
      return participants.filter { $0.id != did }
    }
    return participants
  }

  private var bubbleSize: CGFloat { size * 0.42 }

  private var targetPixelSize: CGFloat {
    max(1, size * displayScale)
  }

  // MARK: - Body

  var body: some View {
    Group {
      if let decodedAvatar {
        platformSwiftUIImage(decodedAvatar)
          .resizable()
          .scaledToFill()
      } else if filteredParticipants.count <= 1 {
        singleAvatar
      } else if filteredParticipants.count == 2 {
        twoParticipantDiagonal
      } else if filteredParticipants.count == 3 {
        threeParticipantLayout
      } else {
        diamondLayout
      }
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
    .overlay(Circle().stroke(Color.gray.opacity(0.1), lineWidth: 1))
    .task(id: AvatarDecodeKey(data: groupAvatarData, pixelSize: targetPixelSize)) {
      guard let avatarData = groupAvatarData, !avatarData.isEmpty else {
        decodedAvatar = nil
        return
      }
      let image = await Self.decodeThumbnailAsync(from: avatarData, pixelSize: targetPixelSize)
      guard !Task.isCancelled else { return }
      decodedAvatar = image
    }
  }

  // MARK: - Single Avatar

  @ViewBuilder
  private var singleAvatar: some View {
    if let participant = filteredParticipants.first {
      LazyImage(url: participant.avatarURL) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else {
          placeholderCircle(for: participant)
        }
      }
      .frame(width: size, height: size)
    } else {
      placeholderCircle(for: nil)
    }
  }

  // MARK: - Two Participant Diagonal

  @ViewBuilder
  private var twoParticipantDiagonal: some View {
    ZStack {
      avatarBubble(filteredParticipants[0])
        .offset(x: size * 0.16, y: -size * 0.16)
      avatarBubble(filteredParticipants[1])
        .offset(x: -size * 0.16, y: size * 0.16)
    }
    .rotationEffect(.degrees(12))
  }

  // MARK: - Three Participant Layout

  @ViewBuilder
  private var threeParticipantLayout: some View {
    ZStack {
      avatarBubble(filteredParticipants[0])
        .offset(x: 0, y: -size * 0.2)
      avatarBubble(filteredParticipants[1])
        .offset(x: -size * 0.18, y: size * 0.14)
      avatarBubble(filteredParticipants[2])
        .offset(x: size * 0.18, y: size * 0.14)
    }
    .rotationEffect(.degrees(12))
  }

  // MARK: - Diamond Layout

  @ViewBuilder
  private var diamondLayout: some View {
    let display = Array(filteredParticipants.prefix(4))
    let overflow = filteredParticipants.count - 3

    ZStack {
      // Top
      avatarBubble(display[0])
        .offset(x: 0, y: -size * 0.22)
      // Right
      avatarBubble(display[1])
        .offset(x: size * 0.22, y: 0)
      // Bottom
      avatarBubble(display[2])
        .offset(x: 0, y: size * 0.22)
      // Left: 4th participant or overflow counter
      if overflow > 1, display.count > 3 {
        overflowBubble(count: overflow)
          .offset(x: -size * 0.22, y: 0)
      } else if display.count > 3 {
        avatarBubble(display[3])
          .offset(x: -size * 0.22, y: 0)
      }
    }
    .rotationEffect(.degrees(12))
  }

  // MARK: - Avatar Bubble

  @ViewBuilder
  private func avatarBubble(_ participant: MLSParticipantViewModel) -> some View {
    LazyImage(url: participant.avatarURL) { state in
      if let image = state.image {
        image
          .resizable()
          .scaledToFill()
      } else {
        ZStack {
          Circle().fill(Color.gray.opacity(0.2))
          Text(initials(for: participant))
            .font(.system(size: bubbleSize * 0.45))
            .foregroundColor(.secondary)
            .rotationEffect(.degrees(-12))
        }
      }
    }
    .frame(width: bubbleSize, height: bubbleSize)
    .clipShape(Circle())
  }

  // MARK: - Overflow Bubble

  @ViewBuilder
  private func overflowBubble(count: Int) -> some View {
    ZStack {
      Circle().fill(Color.gray.opacity(0.25))
      Text(verbatim: "+\(count.formatted())")
        .font(.system(size: bubbleSize * 0.4, weight: .semibold))
        .foregroundColor(.secondary)
        .rotationEffect(.degrees(-12))
    }
    .frame(width: bubbleSize, height: bubbleSize)
  }

  // MARK: - Placeholders

  @ViewBuilder
  private func placeholderCircle(for participant: MLSParticipantViewModel?) -> some View {
    ZStack {
      Circle().fill(Color.gray.opacity(0.2))
      Text(initials(for: participant))
        .font(.system(size: size * 0.4))
        .foregroundColor(.secondary)
    }
  }

  // MARK: - Platform Image Helper

  private func platformSwiftUIImage(_ img: PlatformImage) -> Image {
    #if os(iOS)
    Image(uiImage: img)
    #else
    Image(nsImage: img)
    #endif
  }

  // MARK: - Image Decoding

  nonisolated static func decodeThumbnailAsync(from data: Data, pixelSize: CGFloat) async -> PlatformImage? {
    decodeThumbnail(from: data, pixelSize: pixelSize)
  }

  nonisolated static func decodeThumbnail(from data: Data, pixelSize: CGFloat) -> PlatformImage? {
    guard !data.isEmpty else { return nil }
    guard !Task.isCancelled else { return nil }
    let maxPixelSize = max(1, pixelSize)
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      kCGImageSourceShouldCacheImmediately: true
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else {
      return nil
    }
    #if os(iOS)
    return UIImage(cgImage: cgImage)
    #elseif os(macOS)
    return NSImage(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height))
    #endif
  }

  // MARK: - Helpers

  private func initials(for participant: MLSParticipantViewModel?) -> String {
    guard let participant = participant else { return "?" }

    if let displayName = participant.displayName, !displayName.isEmpty {
      let components = displayName.split(separator: " ")
      if components.count >= 2 {
        let first = components[0].prefix(1)
        let last = components[1].prefix(1)
        return "\(first)\(last)".localizedUppercase
      } else {
        return String(displayName.prefix(2)).localizedUppercase
      }
    }

    let handle = participant.handle.replacingOccurrences(of: "@", with: "")
    return String(handle.prefix(2)).localizedUppercase
  }
}

// MARK: - Preview

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    VStack(spacing: 20) {
      MLSGroupAvatarView(
        participants: [
          MLSParticipantViewModel(
            id: "did:plc:1",
            handle: "alice.bsky.social",
            displayName: "Alice",
            avatarURL: nil
          )
        ],
        size: 50
      )

      MLSGroupAvatarView(
        participants: [
          MLSParticipantViewModel(
            id: "did:plc:1",
            handle: "alice.bsky.social",
            displayName: "Alice",
            avatarURL: nil
          ),
          MLSParticipantViewModel(
            id: "did:plc:2",
            handle: "bob.bsky.social",
            displayName: "Bob",
            avatarURL: nil
          )
        ],
        size: 50
      )

      MLSGroupAvatarView(
        participants: [
          MLSParticipantViewModel(
            id: "did:plc:1",
            handle: "alice.bsky.social",
            displayName: "Alice",
            avatarURL: nil
          ),
          MLSParticipantViewModel(
            id: "did:plc:2",
            handle: "bob.bsky.social",
            displayName: "Bob",
            avatarURL: nil
          ),
          MLSParticipantViewModel(
            id: "did:plc:3",
            handle: "charlie.bsky.social",
            displayName: "Charlie",
            avatarURL: nil
          )
        ],
        size: 50,
        currentUserDID: "did:plc:me"
      )

      MLSGroupAvatarView(
        participants: [
          MLSParticipantViewModel(
            id: "did:plc:1",
            handle: "alice.bsky.social",
            displayName: "Alice",
            avatarURL: nil
          ),
          MLSParticipantViewModel(
            id: "did:plc:2",
            handle: "bob.bsky.social",
            displayName: "Bob",
            avatarURL: nil
          ),
          MLSParticipantViewModel(
            id: "did:plc:3",
            handle: "charlie.bsky.social",
            displayName: "Charlie",
            avatarURL: nil
          ),
          MLSParticipantViewModel(
            id: "did:plc:4",
            handle: "diana.bsky.social",
            displayName: "Diana",
            avatarURL: nil
          ),
          MLSParticipantViewModel(
            id: "did:plc:5",
            handle: "eve.bsky.social",
            displayName: "Eve",
            avatarURL: nil
          ),
          MLSParticipantViewModel(
            id: "did:plc:6",
            handle: "frank.bsky.social",
            displayName: "Frank",
            avatarURL: nil
          )
        ],
        size: 60,
        currentUserDID: "did:plc:me"
      )
    }
    .padding()
  }
}
#endif

