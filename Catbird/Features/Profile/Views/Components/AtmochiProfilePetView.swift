import CoreGraphics
import Petrel
import SwiftUI

// MARK: - Deterministic Sprite Frame Selection

enum AtmochiFrameSelection {
  /// Number of walk cycles played during a brief local greeting or tap hop (2 cycles = 8 steps).
  static let briefWalkStepCount = AtmochiConstants.walkCycleColumns.count * 2

  /// Resolves the walk column to render, strictly honoring `reduceMotion`.
  static func column(reduceMotion: Bool, walkStep: Int?) -> Int {
    guard !reduceMotion, let walkStep, walkStep >= 0 else {
      return AtmochiConstants.idleColumn
    }
    let cycle = AtmochiConstants.walkCycleColumns
    return cycle[walkStep % cycle.count]
  }
}

// MARK: - Crisp Nearest-Neighbor 24×24 Frame Renderer

struct AtmochiSpriteFrameView: View {
  let decodedSprite: AtmochiDecodedSprite
  var facing: AtmochiFacingRow = .facingDown
  var column: Int = AtmochiConstants.idleColumn
  /// Exact 2× whole-number multiple of the 24×24 px sprite frame (`AvatarSize.lg` = 48 pt).
  var framePoints: CGFloat = AvatarSize.lg

  var body: some View {
    let cgFrame = decodedSprite.frame(row: facing, column: column)
    Image(decorative: cgFrame, scale: 1.0, orientation: .up)
      .interpolation(.none)
      .antialiased(false)
      .resizable()
      .scaledToFit()
      .frame(width: framePoints, height: framePoints)
  }
}

// MARK: - Presentational Card (Responsive 320pt / AX3 & Offline Testable)

struct AtmochiProfilePetCard: View {
  let pet: VerifiedAtmochiPet
  let ownerHandle: String
  var onOpenRoom: ((URL) -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?

  @State private var activeWalkStep: Int?
  @State private var walkAnimationTask: Task<Void, Never>?

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var resolvedColumn: Int {
    AtmochiFrameSelection.column(reduceMotion: effectiveReduceMotion, walkStep: activeWalkStep)
  }

  private var roomDestination: URL? {
    AtmochiConstants.roomURL(handle: ownerHandle, ownerDID: pet.ownerDID)
  }

  private var fallbackHue: CatbirdHue {
    switch pet.color {
    case .lavender: return .thistle
    case .mint: return .laurel
    case .peach: return .cinnamon
    case .sky: return .sky
    case .butter: return .goldenrod
    case .rose: return .rosehip
    case .ink: return .slate
    case .unknown, .none: return .thistle
    }
  }

  var body: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        stackedCardContent
      } else {
        ViewThatFits(in: .horizontal) {
          singleRowUnclippedContent
          stackedCardContent
        }
      }
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .catbirdCard(.embed, radius: .md)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("profile.atmochi.card")
    .onAppear {
      triggerBriefWalkIfAllowed()
    }
    .onChange(of: pet.spriteCID) { _, _ in
      triggerBriefWalkIfAllowed()
    }
    .onChange(of: effectiveReduceMotion) { _, shouldReduce in
      if shouldReduce {
        stopWalkAnimation()
      }
    }
    .onDisappear {
      stopWalkAnimation()
    }
  }

  /// Chosen by `ViewThatFits` only when every grapheme of `pet.name`, `form`, `atmochi.pet`,
  /// and `Visit Room` fits horizontally without truncation.
  private var singleRowUnclippedContent: some View {
    HStack(alignment: .center, spacing: Space.md) {
      leadingVisual

      VStack(alignment: .leading, spacing: Space.hairline) {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
          Text(verbatim: pet.name)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)

          Text(verbatim: "· \(pet.form.displayTitle)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }

        Text(verbatim: AtmochiConstants.attributionDomain)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .accessibilityLabel("Atmochi pet from atmochi.pet")
      }

      Spacer(minLength: Space.sm)

      if let destination = roomDestination {
        visitRoomButton(destination: destination)
          .fixedSize(horizontal: true, vertical: false)
      }
    }
  }

  /// Automatic vertical fallback for narrow 320pt screens, long 32-grapheme pet names, and AX1–AX5.
  private var stackedCardContent: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top, spacing: Space.md) {
        leadingVisual

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(verbatim: pet.name)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)

          Text(verbatim: "\(pet.form.displayTitle) · \(AtmochiConstants.attributionDomain)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("\(pet.form.displayTitle), Atmochi pet from atmochi.pet")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      if let destination = roomDestination {
        visitRoomButton(destination: destination)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func visitRoomButton(destination: URL) -> some View {
    Button {
      openRoom(destination)
    } label: {
      HStack(spacing: Space.xs) {
        Text(
          "Visit Room",
          comment: "Button on a profile pet card opening the owner's room on atmochi.pet."
        )
        Image(systemName: "arrow.up.right")
          .appFont(AppTextRole.caption.weight(.semibold))
          .accessibilityHidden(true)
      }
    }
    .buttonStyle(.catbird(.tonal, size: .sm))
    .accessibilityIdentifier("profile.atmochi.visitRoom")
    .accessibilityLabel(
      Text(
        "Visit \(pet.name)’s room on atmochi.pet",
        comment:
          "Accessibility label for the button opening an Atmochi pet's room on atmochi.pet — %1$@ is the pet's name."
      )
    )
  }

  @ViewBuilder
  private var leadingVisual: some View {
    if let sprite = pet.decodedSprite {
      ZStack {
        Radius.sm.shape
          .fill(theme.surface(.elevated))
        AtmochiSpriteFrameView(
          decodedSprite: sprite,
          facing: .facingDown,
          column: resolvedColumn,
          framePoints: AvatarSize.lg
        )
      }
      .frame(width: AvatarSize.lg + Space.sm, height: AvatarSize.lg + Space.sm)
      .contentShape(Rectangle())
      .onTapGesture {
        triggerBriefWalkIfAllowed()
      }
      .accessibilityHidden(true)
    } else {
      CatbirdKindMark(systemImage: "sparkles", hue: fallbackHue, size: AvatarSize.lg)
    }
  }

  private func openRoom(_ url: URL) {
    if let onOpenRoom {
      onOpenRoom(url)
      return
    }
    if let sceneContext {
      switch sceneContext.urlHandler.outcome(for: url) {
      case .openInSystem:
        PlatformApplication.open(url)
      case .handled, .discarded:
        break
      }
    } else {
      PlatformApplication.open(url)
    }
  }

  private func triggerBriefWalkIfAllowed() {
    stopWalkAnimation()
    guard !effectiveReduceMotion, pet.decodedSprite != nil else { return }
    let stepDelayMs = min(max(pet.animationSpeedMs, 50), 2000)
    walkAnimationTask = Task { @MainActor in
      for step in 0..<AtmochiFrameSelection.briefWalkStepCount {
        guard !Task.isCancelled, !effectiveReduceMotion else {
          activeWalkStep = nil
          return
        }
        activeWalkStep = step
        try? await Task.sleep(for: .milliseconds(stepDelayMs))
      }
      activeWalkStep = nil
    }
  }

  private func stopWalkAnimation() {
    walkAnimationTask?.cancel()
    walkAnimationTask = nil
    activeWalkStep = nil
  }
}

// MARK: - Live Profile Header Integration View

struct AtmochiProfilePetView: View {
  let profile: AppBskyActorDefs.ProfileViewDetailed
  let viewModel: ProfileViewModel
  let isConcealed: Bool
  var refreshToken: UInt64 = 0
  var service: AtmochiPetService = .shared

  @Environment(AppState.self) private var appState
  @Environment(\.moderationPolicy) private var moderationPolicy

  @State private var controller: AtmochiProfilePetController?
  @State private var pullRefreshEpoch: UInt64 = 0

  private struct ActivationKey: Equatable {
    let viewerDID: String
    let ownerDID: String
    let isAllowed: Bool
    let refreshEpoch: UInt64
  }

  private var isAllowedToDisplay: Bool {
    let options = AtmochiVisibilityOptions(
      isAvatarConcealed: isConcealed,
      isLabeler: viewModel.isLabeler,
      allowsGeneralContent: appState.ageAccess.allows(.generalContent),
      restrictsMatureContent: appState.ageAccess.restrictsMatureContent
    )
    return AtmochiProfileVisibility.shouldDisplay(
      profile: profile,
      options: options,
      moderationPolicy: moderationPolicy
    )
  }

  private var activationKey: ActivationKey {
    ActivationKey(
      viewerDID: appState.userDID,
      ownerDID: profile.did.didString(),
      isAllowed: isAllowedToDisplay,
      refreshEpoch: refreshToken &+ pullRefreshEpoch
    )
  }

  var body: some View {
    let ownerDID = profile.did.didString()
    let allowed = isAllowedToDisplay

    Group {
      if let verifiedPet = controller?.visiblePet(for: ownerDID, isAllowed: allowed) {
        AtmochiProfilePetCard(
          pet: verifiedPet,
          ownerHandle: profile.handle.description
        )
        .padding(.top, Space.xs)
      }
    }
    .onChange(of: viewModel.isLoading) { wasLoading, nowLoading in
      if wasLoading && !nowLoading {
        pullRefreshEpoch &+= 1
      }
    }
    .task(id: activationKey) {
      let activeController: AtmochiProfilePetController
      if let existing = controller {
        activeController = existing
      } else {
        let created = AtmochiProfilePetController(service: service)
        controller = created
        activeController = created
      }
      await activeController.load(
        ownerDID: ownerDID,
        isAllowed: allowed,
        client: appState.atProtoClient
      )
    }
    .onDisappear {
      controller?.invalidateInFlight()
    }
  }
}
