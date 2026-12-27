import CoreGraphics
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit

@testable import Catbird

@Suite("Atmochi Profile Pet UI, 320pt/AX3, Reduce Motion & Synthetic Screenshots", .serialized)
@MainActor
struct AtmochiProfilePetRenderTests {
  private static func makeVerifiedPet(
    name: String = "Mochi",
    form: AtmochiForm = .partypuff,
    color: AtmochiColor? = .lavender,
    includeSprite: Bool = true
  ) throws -> VerifiedAtmochiPet {
    guard includeSprite else {
      return VerifiedAtmochiPet(
        ownerDID: AtmochiTestFixtures.aliceDID,
        uri: "at://\(AtmochiTestFixtures.aliceDID)/\(AtmochiConstants.collectionNSID)/self",
        recordCID: nil,
        name: name,
        form: form,
        color: color,
        spriteDescriptor: nil,
        decodedSprite: nil
      )
    }

    let sprite = try AtmochiTestFixtures.makeValidSpriteSheetPNG()
    let descriptor = AtmochiSpriteSheetDescriptor(
      blobCID: sprite.cid,
      mimeType: "image/png",
      declaredSize: sprite.data.count,
      width: 72, height: 96, columns: 3, rows: 4, frames: 12, frameWidth: 24, frameHeight: 24,
      animationSpeedMs: 120, updatedAt: "2026-12-26T14:00:00Z"
    )
    let decoded = try AtmochiSpriteValidator.validateAndDecode(pngData: sprite.data, descriptor: descriptor)
    return VerifiedAtmochiPet(
      ownerDID: AtmochiTestFixtures.aliceDID,
      uri: "at://\(AtmochiTestFixtures.aliceDID)/\(AtmochiConstants.collectionNSID)/self",
      recordCID: sprite.cid,
      name: name,
      form: form,
      color: color,
      spriteDescriptor: descriptor,
      decodedSprite: decoded
    )
  }

  @Test("Reduce Motion locks sprite to static idle column 1 while normal motion steps 0, 1, 2, 1")
  func reduceMotionLocksStaticIdleFrameAndNearestNeighborStaysCrisp() async throws {
    for step in [nil, 0, 1, 2, 3, 7] {
      #expect(AtmochiFrameSelection.column(reduceMotion: true, walkStep: step) == 1)
    }
    #expect(AtmochiFrameSelection.column(reduceMotion: false, walkStep: nil) == 1)
    #expect(AtmochiFrameSelection.column(reduceMotion: false, walkStep: 0) == 0)
    #expect(AtmochiFrameSelection.column(reduceMotion: false, walkStep: 1) == 1)
    #expect(AtmochiFrameSelection.column(reduceMotion: false, walkStep: 2) == 2)
    #expect(AtmochiFrameSelection.column(reduceMotion: false, walkStep: 3) == 1)

    let pet = try Self.makeVerifiedPet()
    let sprite = try #require(pet.decodedSprite)
    let frameView = AtmochiSpriteFrameView(
      decodedSprite: sprite,
      facing: .facingDown,
      column: AtmochiConstants.idleColumn,
      framePoints: 48
    )
    let renderer = ImageRenderer(content: frameView)
    renderer.scale = 2.0
    renderer.isOpaque = false
    let cgRendered = try #require(renderer.cgImage)
    #expect(cgRendered.width == 96 && cgRendered.height == 96)

    let expectedIdleFoot = AtmochiTestFixtures.columnFootColor(1)
    let topLeft = try #require(AtmochiTestFixtures.samplePixel(in: cgRendered, posX: 44, posY: 88))
    let center = try #require(AtmochiTestFixtures.samplePixel(in: cgRendered, posX: 45, posY: 89))
    let bottomRight = try #require(AtmochiTestFixtures.samplePixel(in: cgRendered, posX: 47, posY: 91))
    #expect(topLeft == center && center == bottomRight)
    #expect(AtmochiPixelInspection.matchesColor(topLeft, expected: expectedIdleFoot, tolerance: 2))
    #expect(AtmochiTestFixtures.samplePixel(in: cgRendered, posX: 43, posY: 88)?.alpha == 0)
  }

  @Test("Hosted card under Reduce Motion stays on static idle column 1 after the walk window")
  func hostedReduceMotionCardStaysOnIdleFrame() async throws {
    let pet = try Self.makeVerifiedPet()
    let expectedIdleFoot = AtmochiTestFixtures.columnFootColor(1)
    let lightTheme = CatbirdThemeColors.resolve(colorScheme: .light)
    let reduceMotionCard = VStack(alignment: .leading, spacing: 0) {
      AtmochiProfilePetCard(pet: pet, ownerHandle: "alice.bsky.social")
    }
    .padding(Space.sm)
    .frame(width: 402, height: 112, alignment: .topLeading)
    .background(lightTheme.surface(.canvas))
    .environment(\.catbirdAccessibilityPolicy, CatbirdAccessibilityPolicy(reduceMotion: true))
    .environment(\.catbirdTheme, lightTheme)
    .environment(\.colorScheme, .light)
    let hostedSnapshot = try await AtmochiRenderHarness.renderAfterDelay(
      reduceMotionCard,
      size: CGSize(width: 402, height: 112),
      delayMs: 160
    )
    let cardCG = try #require(hostedSnapshot.cgImage)
    try AtmochiRenderHarness.writeEvidenceIfRequested(["atmochi-reduce-motion-hosted.png": hostedSnapshot])
    #expect(AtmochiPixelInspection.containsApproxColor(in: cardCG, target: expectedIdleFoot, tolerance: 4))
    #expect(
      !AtmochiPixelInspection.containsApproxColor(
        in: cardCG,
        target: AtmochiTestFixtures.columnFootColor(0),
        tolerance: 4
      )
    )
  }

  @Test("Exercises live hosted Visit Room button tap and verifies 320pt AX3 32-grapheme stacked layout")
  func liveRoomButtonTapAndNarrowAX3Layout() async throws {
    let petWithLongName = try Self.makeVerifiedPet(
      name: "Princess Mochi Sparklepuff III ✨",
      form: .partypuff,
      color: .lavender,
      includeSprite: true
    )
    #expect(petWithLongName.name.count == 32)

    var openedRoomURL: URL?
    let hostedCard = AtmochiProfilePetCard(
      pet: petWithLongName,
      ownerHandle: "alice.bsky.social",
      onOpenRoom: { url in openedRoomURL = url }
    )
    .environment(\.catbirdTheme, CatbirdThemeColors.resolve(colorScheme: .light))

    let didTriggerTap = try await AtmochiRenderHarness.mountAndTapButton(
      in: hostedCard,
      size: CGSize(width: 402, height: 180)
    )
    #expect(didTriggerTap)
    #expect(openedRoomURL?.absoluteString == "https://atmochi.pet/@alice.bsky.social")

    let compactHeight = AtmochiRenderHarness.measuredFittingHeight(
      for: AtmochiProfilePetCard(pet: try Self.makeVerifiedPet(), ownerHandle: "alice.bsky.social")
        .environment(\.catbirdTheme, CatbirdThemeColors.resolve(colorScheme: .light)),
      width: 402
    )
    let narrowAX3Height = AtmochiRenderHarness.measuredFittingHeight(
      for: AtmochiProfilePetCard(pet: petWithLongName, ownerHandle: "alice.bsky.social")
        .environment(\.catbirdTheme, CatbirdThemeColors.resolve(colorScheme: .light))
        .environment(\.dynamicTypeSize, .accessibility3),
      width: 288
    )
    #expect(narrowAX3Height > compactHeight + 40)
  }

  @Test("Exports actual-size synthetic screenshots across Light, Dim, True Black, and 320pt AX3")
  func exportsActualSizeSyntheticScreenshotsAcrossThemesAndAX3() throws {
    let pet = try Self.makeVerifiedPet(name: "Mochi", form: .partypuff, color: .lavender, includeSprite: true)
    let longPet = try Self.makeVerifiedPet(
      name: "Princess Mochi Sparklepuff III ✨",
      form: .partypuff,
      color: .lavender,
      includeSprite: true
    )
    let fallbackPet = try Self.makeVerifiedPet(
      name: "Sprout",
      form: .unknown("moonmoth"),
      color: .mint,
      includeSprite: false
    )

    let lightTheme = CatbirdThemeColors.resolve(colorScheme: .light)
    let dimTheme = CatbirdThemeColors.resolve(colorScheme: .dark, darkThemeMode: .dim)
    let trueBlackTheme = CatbirdThemeColors.resolve(colorScheme: .dark, darkThemeMode: .black)

    let lightImg = try AtmochiRenderHarness.renderShowcase(
      pet: pet, fallbackPet: fallbackPet, theme: lightTheme,
      title: "Light · Crisp 3×4 24px Sprite (Idle Col 1) · atmochi.pet"
    )
    let dimImg = try AtmochiRenderHarness.renderShowcase(
      pet: pet, fallbackPet: fallbackPet, theme: dimTheme,
      title: "Dim · Reduce Motion Static Frame & Optional Sprite Fallback"
    )
    let trueBlackImg = try AtmochiRenderHarness.renderShowcase(
      pet: pet, fallbackPet: fallbackPet, theme: trueBlackTheme,
      title: "True Black OLED · Semantic Tokens & Hairline Contrast"
    )
    let ax3Img = try AtmochiRenderHarness.renderNarrowAX3(longPet: longPet, theme: lightTheme)
    let cardsImg = try AtmochiRenderHarness.renderCardComparison(pet: pet, fallbackPet: fallbackPet)

    #expect(lightImg.size == CGSize(width: 402, height: 532))
    #expect(dimImg.size == CGSize(width: 402, height: 532))
    #expect(trueBlackImg.size == CGSize(width: 402, height: 532))
    #expect(ax3Img.size == CGSize(width: 320, height: 440))
    #expect(cardsImg.size == CGSize(width: 402, height: 280))

    try AtmochiRenderHarness.writeEvidenceIfRequested([
      "atmochi-profile-light.png": lightImg,
      "atmochi-profile-dim.png": dimImg,
      "atmochi-profile-true-black.png": trueBlackImg,
      "atmochi-profile-320pt-ax3.png": ax3Img,
      "atmochi-cards-actual-size.png": cardsImg
    ])
  }
}
