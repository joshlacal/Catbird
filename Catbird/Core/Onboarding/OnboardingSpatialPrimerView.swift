import Petrel
import PhotosUI
import SwiftUI

/// Pillar 1: 15-second swipeable Liquid Glass spatial primer ("The Perch") with inline optional avatar picker.
public struct OnboardingSpatialPrimerView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var catbirdTheme

  let cohort: OnboardingCohortBranch
  let onContinueToCalibration: () -> Void
  let onSkipToTimeline: () -> Void

  @State private var currentPage: Int = 0
  @State private var focusSliderDetent: Int = 2
  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var avatarPreviewImage: Image?
  @State private var isUploadingAvatar = false
  @Namespace private var glassUnionNamespace

  private var shieldGreen: Color { catbirdTheme.semantic(.encryptionShield) }

  public init(
    cohort: OnboardingCohortBranch,
    onContinueToCalibration: @escaping () -> Void,
    onSkipToTimeline: @escaping () -> Void
  ) {
    self.cohort = cohort
    self.onContinueToCalibration = onContinueToCalibration
    self.onSkipToTimeline = onSkipToTimeline
  }

  private var cardCount: Int {
    cohort.isWarmStart ? 2 : 3
  }

  private var displayHandle: String {
    let raw = appState.currentUserProfile?.handle.description ?? ""
    if !raw.isEmpty { return raw }
    return "friend"
  }

  public var body: some View {
    VStack(spacing: 0) {
      inlineGreetingHeader
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.sm)

      primerDeck
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      bottomActionDock
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.md)
        .padding(.bottom, Space.xl)
    }
    .onChange(of: selectedPhotoItem) { _, newItem in
      guard let newItem else { return }
      Task { await uploadInlineAvatar(from: newItem) }
    }
    .accessibilityIdentifier("onboarding.spatialPrimer")
  }

  // MARK: - Inline Greeting & Optional 36x36 Avatar Picker

  private var inlineGreetingHeader: some View {
    HStack(spacing: Space.md) {
      PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
        ZStack(alignment: .bottomTrailing) {
          Group {
            if let avatarPreviewImage {
              avatarPreviewImage
                .resizable()
                .scaledToFill()
            } else if let urlStr = appState.currentUserProfile?.avatar?.uriString(),
                      let url = URL(string: urlStr) {
              AsyncProfileImage(url: url, size: 36, did: appState.userDID)
            } else {
              Circle()
                .fill(catbirdTheme.surface(.elevated))
                .overlay {
                  Image(systemName: "person.crop.circle.badge.plus")
                    .appFont(AppTextRole.subheadline.weight(.semibold))
                    .foregroundStyle(catbirdTheme.accentChrome)
                }
            }
          }
          .frame(width: 36, height: 36)
          .clipShape(Circle())

          if isUploadingAvatar {
            ProgressView()
              .controlSize(.mini)
              .padding(Space.hairline)
              .catbirdGlass(.regular, in: Circle())
          } else {
            Image(systemName: "camera.circle.fill")
              .appFont(AppTextRole.caption)
              .foregroundStyle(catbirdTheme.onAccent, catbirdTheme.accentChrome)
          }
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Choose profile photo")
      .accessibilityIdentifier("onboarding.inlineAvatarPicker")

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text("Welcome, @\(displayHandle)")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
        Text(cohort.isWarmStart ? "Your follows & feeds are ready" : "Tap photo anytime to add an avatar")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(1)
      }

      Spacer()

      HStack(spacing: Space.sm) {
        ForEach(0..<cardCount, id: \.self) { index in
          Capsule()
            .fill(index == currentPage ? catbirdTheme.accentChrome : catbirdTheme.border(.prominent))
            .frame(width: index == currentPage ? 20 : 8, height: 8)
            .catbirdAnimation(Motion.instant, value: currentPage)
        }
      }
    }
  }

  // MARK: - Horizontal Paging Deck

  @ViewBuilder
  private var primerDeck: some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      GlassEffectContainer(spacing: 16) {
        pagingScrollContent
      }
    } else {
      pagingScrollContent
    }
  }

  private var pagingScrollContent: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(spacing: 0) {
        if cohort.isWarmStart {
          lensCardView
            .containerRelativeFrame(.horizontal)
            .id(0)
          twoRoomsCardView
            .containerRelativeFrame(.horizontal)
            .id(1)
        } else {
          twoRoomsCardView
            .containerRelativeFrame(.horizontal)
            .id(0)
          lensCardView
            .containerRelativeFrame(.horizontal)
            .id(1)
          pocketKeysCardView
            .containerRelativeFrame(.horizontal)
            .id(2)
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.viewAligned)
    .scrollPosition(id: Binding(
      get: { currentPage },
      set: { if let next = $0 { currentPage = next } }
    ))
  }

  // MARK: - Card 1: One @handle, Two Rooms

  private var twoRoomsCardView: some View {
    VStack(alignment: .leading, spacing: Space.xl) {
      Spacer(minLength: 4)

      twoRoomsVisualMiniature

      VStack(alignment: .leading, spacing: Space.sm) {
        Text("One @handle, Two Rooms")
          .appFont(AppTextRole.display)
          .minimumScaleFactor(0.75)
          .lineLimit(2)

        Text("Post openly to all of Bluesky in the Public Square—or step into shielded rooms that not even Catbird can read.")
          .appFont(AppTextRole.body)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(2)
          .minimumScaleFactor(0.85)
      }

      Spacer(minLength: 4)
    }
    .padding(.horizontal, Space.xxl)
    .accessibilityIdentifier("onboarding.primer.twoRooms")
  }

  @ViewBuilder
  private var twoRoomsVisualMiniature: some View {
    HStack(spacing: Space.md) {
      VStack(alignment: .leading, spacing: Space.md) {
        HStack(spacing: Space.sm) {
          Image(systemName: "globe")
            .appFont(AppTextRole.subheadline.weight(.bold))
            .foregroundStyle(catbirdTheme.accentText)
          Text("Public Square")
            .appFont(AppTextRole.caption.weight(.bold))
            .foregroundStyle(catbirdTheme.text(.primary))
        }
        Text("Open posts, quotes, and community scenes across Bluesky.")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(3)
        Spacer(minLength: 0)
        Label("Portable @handle", systemImage: "at")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(catbirdTheme.accentText)
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, minHeight: 148, alignment: .topLeading)
      .modifier(UnionGlassRoomCardModifier(unionID: "two-rooms", namespace: glassUnionNamespace, tint: nil))

      VStack(alignment: .leading, spacing: Space.md) {
        HStack(spacing: Space.sm) {
          Image(systemName: "checkmark.shield.fill")
            .appFont(AppTextRole.subheadline.weight(.bold))
            .foregroundStyle(shieldGreen)
          Text("Shielded Rooms")
            .appFont(AppTextRole.caption.weight(.bold))
            .foregroundStyle(catbirdTheme.text(.primary))
        }
        Text("End-to-end encrypted group chats & private circles.")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(3)
        Spacer(minLength: 0)
        Label("Locked on device", systemImage: "lock.fill")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(shieldGreen)
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, minHeight: 148, alignment: .topLeading)
      .modifier(UnionGlassRoomCardModifier(unionID: "two-rooms", namespace: glassUnionNamespace, tint: shieldGreen))
    }
  }

  // MARK: - Card 2: Your Lens, Not a Slot Machine

  private var lensCardView: some View {
    VStack(alignment: .leading, spacing: Space.xl) {
      Spacer(minLength: 4)

      interactiveLensMiniature

      VStack(alignment: .leading, spacing: Space.sm) {
        Text("Your Lens, Not a Slot Machine")
          .appFont(AppTextRole.display)
          .minimumScaleFactor(0.75)
          .lineLimit(2)

        Text("Catbird Intelligence sorts topics and cuts down on reposts right on your device. You choose how much, and nothing is sold.")
          .appFont(AppTextRole.body)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(2)
          .minimumScaleFactor(0.85)
      }

      Spacer(minLength: 4)
    }
    .padding(.horizontal, Space.xxl)
    .accessibilityIdentifier("onboarding.primer.yourLens")
  }

  private var interactiveLensMiniature: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack {
        Label("Try Optical Focus", systemImage: "camera.aperture")
          .appFont(AppTextRole.caption.weight(.bold))
          .foregroundStyle(catbirdTheme.accentText)
        Spacer()
        Text(focusDetentLabel)
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.secondary))
      }

      // 3-detent miniature Focus Slider
      HStack(spacing: Space.sm) {
        ForEach(0..<3, id: \.self) { level in
          CatbirdChip(
            title: Text(level == 0 ? "Unfiltered" : (level == 1 ? "Balanced" : "Crisp Originals")),
            isSelected: focusSliderDetent == level,
            size: .sm,
            haptic: false
          ) {
            guard focusSliderDetent != level else { return }
            OnboardingHaptics.selection()
            Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
              focusSliderDetent = level
            }
          }
          .frame(maxWidth: .infinity)
        }
      }

      VStack(spacing: Space.sm) {
        ForEach(sampleLensMiniRows) { row in
          HStack(spacing: Space.sm) {
            Circle()
              .fill(row.isOriginal ? catbirdTheme.accentChrome : catbirdTheme.semantic(.warning))
              .frame(width: 8, height: 8)
            Text(row.handle)
              .appFont(AppTextRole.caption2.weight(.bold))
            Text(row.snippet)
              .appFont(AppTextRole.caption2)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .lineLimit(1)
            Spacer()
            Text(row.badge)
              .appFont(AppTextRole.caption2.weight(.semibold))
              .foregroundStyle(row.isOriginal ? catbirdTheme.accentText : catbirdTheme.text(.secondary))
          }
          .padding(.horizontal, Space.md)
          .padding(.vertical, Space.sm)
          .background(catbirdTheme.surface(.grouped), in: Radius.md.shape)
        }
      }
    }
    .padding(Space.md)
    .catbirdGlass(.regular, in: Radius.xl.shape)
  }

  private var focusDetentLabel: String {
    switch focusSliderDetent {
    case 0: "Repost floods visible"
    case 1: "Loud reposts softened"
    default: "100% original craft"
    }
  }

  private struct SampleMiniRow: Identifiable {
    let id: String
    let handle: String
    let snippet: String
    let badge: String
    let isOriginal: Bool
  }

  private var sampleLensMiniRows: [SampleMiniRow] {
    switch focusSliderDetent {
    case 0:
      return [
        .init(id: "r1", handle: "@loud.aggregator", snippet: "Reposted 19 hot-take threads in 10m", badge: "Repost ×19", isOriginal: false),
        .init(id: "o1", handle: "@mira.shaders", snippet: "Metal cloud raymarcher at 120Hz", badge: "Original", isOriginal: true),
        .init(id: "r2", handle: "@viral.dunks", snippet: "Quote-pile argument from cable news", badge: "High Heat", isOriginal: false),
      ]
    case 1:
      return [
        .init(id: "o1", handle: "@mira.shaders", snippet: "Metal cloud raymarcher at 120Hz", badge: "Original", isOriginal: true),
        .init(id: "o2", handle: "@kenji.bakes", snippet: "78% hydration country loaf crumb test", badge: "Original", isOriginal: true),
        .init(id: "r1", handle: "@loud.aggregator", snippet: "Reposts tamed to Originals-Only", badge: "Tamed", isOriginal: true),
      ]
    default:
      return [
        .init(id: "o1", handle: "@mira.shaders", snippet: "Metal cloud raymarcher at 120Hz", badge: "Maker", isOriginal: true),
        .init(id: "o2", handle: "@kenji.bakes", snippet: "78% hydration country loaf crumb test", badge: "Anchor", isOriginal: true),
        .init(id: "o3", handle: "@ava.transit", snippet: "Night-train clockface transfer map", badge: "Maker", isOriginal: true),
      ]
    }
  }

  // MARK: - Card 3: Your Keys Stay With You

  private var pocketKeysCardView: some View {
    VStack(alignment: .leading, spacing: Space.xl) {
      Spacer(minLength: 4)

      HStack(spacing: Space.lg) {
        ZStack {
          Radius.lg.shape
            .fill(catbirdTheme.surface(.elevated))
            .frame(width: AvatarSize.xl, height: AvatarSize.xl)
          Image(systemName: "key.horizontal.fill")
            .appFont(AppTextRole.title2.weight(.bold))
            .foregroundStyle(shieldGreen)
        }

        VStack(alignment: .leading, spacing: Space.xs) {
          Label("Zero Setup Homework Today", systemImage: "checkmark.shield.fill")
            .appFont(AppTextRole.caption.weight(.bold))
            .foregroundStyle(shieldGreen)
          Text("Saved straight to Apple Passwords or handed off with a 6-digit code—only if you use private chat.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .lineLimit(3)
        }
      }
      .padding(Space.lg)
      .frame(maxWidth: .infinity, alignment: .leading)
      .catbirdGlass(.regular, in: Radius.xl.shape)

      VStack(alignment: .leading, spacing: Space.sm) {
        Text("Your Keys Stay With You")
          .appFont(AppTextRole.display)
          .minimumScaleFactor(0.75)
          .lineLimit(2)

        Text("Private rooms lock on your device. When you open your first private chat, we’ll help you save a 1-tap recovery key.")
          .appFont(AppTextRole.body)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(2)
          .minimumScaleFactor(0.85)
      }

      Spacer(minLength: 4)
    }
    .padding(.horizontal, Space.xxl)
    .accessibilityIdentifier("onboarding.primer.pocketKeys")
  }

  // MARK: - Bottom Action Dock

  private var bottomActionDock: some View {
    let isLastCard = currentPage >= cardCount - 1
    let primaryLabel: String = {
      if !isLastCard {
        return "Next"
      }
      return cohort.isWarmStart ? "Tune My Orbit" : "Focus My Lens"
    }()

    return VStack(spacing: Space.md) {
      Button {
        OnboardingHaptics.selection()
        if !isLastCard {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            currentPage += 1
          }
        } else {
          OnboardingTelemetry.emitPrimerCompleted(skipped: false)
          onContinueToCalibration()
        }
      } label: {
        HStack(spacing: Space.sm) {
          Text(primaryLabel)
          Image(systemName: isLastCard ? "sparkles" : "arrow.right")
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.catbird(.primary, size: .lg))
      .accessibilityIdentifier("onboarding.primer.primaryCTA")

      if !isLastCard {
        Button {
          OnboardingHaptics.selection()
          OnboardingTelemetry.emitPrimerCompleted(skipped: false)
          onContinueToCalibration()
        } label: {
          Text(cohort.isWarmStart ? "Jump straight to Tune My Orbit" : "Jump straight to Focus My Lens")
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
      }
    }
  }

  // MARK: - Optional Inline Avatar Upload

  @MainActor
  private func uploadInlineAvatar(from item: PhotosPickerItem) async {
    isUploadingAvatar = true
    defer { isUploadingAvatar = false }
    guard let data = try? await item.loadTransferable(type: Data.self) else { return }
    #if os(iOS)
    if let uiImage = UIImage(data: data) {
      avatarPreviewImage = Image(uiImage: uiImage)
    }
    #elseif os(macOS)
    if let nsImage = NSImage(data: data) {
      avatarPreviewImage = Image(nsImage: nsImage)
    }
    #endif
    guard let client = appState.atProtoClient, !appState.userDID.isEmpty else { return }
    _ = try? await client.com.atproto.repo.uploadBlob(data: data, mimeType: "image/jpeg")
  }
}

private struct UnionGlassRoomCardModifier: ViewModifier {
  let unionID: String
  let namespace: Namespace.ID
  let tint: Color?

  func body(content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      if let tint {
        content
          .glassEffect(.regular.tint(tint), in: Radius.xl.shape)
          .glassEffectUnion(id: unionID, namespace: namespace)
      } else {
        content
          .glassEffect(.regular, in: Radius.xl.shape)
          .glassEffectUnion(id: unionID, namespace: namespace)
      }
    } else {
      content
        .catbirdGlass(.regular, in: Radius.xl.shape)
    }
  }
}
