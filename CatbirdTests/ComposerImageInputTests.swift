import Foundation
import UniformTypeIdentifiers
import XCTest

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@MainActor
final class ComposerImageInputTests: XCTestCase {
  private static let minimalPNGData = Data([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
    0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
    0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82
  ])

  func testFileURLProviderLoadsImageDataFromURLAndDataRepresentation() async throws {
    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("composer-drop-\(UUID().uuidString)")
      .appendingPathExtension("png")
    try Self.minimalPNGData.write(to: tempURL)
    defer { try? FileManager.default.removeItem(at: tempURL) }

    let dataURLProvider = ComposerImageInput.provider(
      data: tempURL.dataRepresentation,
      typeIdentifier: UTType.fileURL.identifier
    )
    XCTAssertTrue(ComposerImageInput.canAcceptDrop(dataURLProvider))
    let loadedFromDataURL = try await ComposerImageInput.loadImage(from: dataURLProvider)
    XCTAssertEqual(loadedFromDataURL, Self.minimalPNGData)

    let nsURLProvider = NSItemProvider(object: tempURL as NSURL)
    XCTAssertTrue(ComposerImageInput.canAcceptDrop(nsURLProvider))
    let loadedFromNSURL = try await ComposerImageInput.loadImage(from: nsURLProvider)
    XCTAssertEqual(loadedFromNSURL, Self.minimalPNGData)
  }

  func testFileURLProviderRejectsNonImageFiles() async throws {
    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("composer-drop-\(UUID().uuidString)")
      .appendingPathExtension("txt")
    try Data("not an image".utf8).write(to: tempURL)
    defer { try? FileManager.default.removeItem(at: tempURL) }

    let provider = ComposerImageInput.provider(
      data: tempURL.dataRepresentation,
      typeIdentifier: UTType.fileURL.identifier
    )
    do {
      _ = try await ComposerImageInput.loadImage(from: provider)
      XCTFail("Expected non-image file URL to fail loading")
    } catch {
      XCTAssertEqual((error as NSError).code, CocoaError.fileReadUnknown.rawValue)
    }
  }

  func testCanAcceptDropRejectsPlainTextAndWebURLs() {
    XCTAssertFalse(ComposerImageInput.canAcceptDrop(NSItemProvider(object: "hello" as NSString)))
    XCTAssertFalse(ComposerImageInput.canAcceptDrop(NSItemProvider(object: URL(string: "https://bsky.app")! as NSURL)))
  }

  func testDropOverlayCopyReflectsCapacityAndBlockedReason() {
    let empty = ComposerImageDropOverlay.copy(
      canAddMoreMedia: true,
      remainingSlots: 10,
      maxImagesAllowed: 10,
      disabledReason: nil
    )
    XCTAssertEqual(empty.title, "Drop images to attach")
    XCTAssertEqual(empty.subtitle, "Up to 10 images")

    let partial = ComposerImageDropOverlay.copy(
      canAddMoreMedia: true,
      remainingSlots: 3,
      maxImagesAllowed: 10,
      disabledReason: nil
    )
    XCTAssertEqual(partial.title, "Drop images to attach")
    XCTAssertEqual(partial.subtitle, "3 slots remaining")

    let lastSlot = ComposerImageDropOverlay.copy(
      canAddMoreMedia: true,
      remainingSlots: 1,
      maxImagesAllowed: 10,
      disabledReason: nil
    )
    XCTAssertEqual(lastSlot.title, "Drop images to attach")
    XCTAssertEqual(lastSlot.subtitle, "1 slot remaining")

    let blocked = ComposerImageDropOverlay.copy(
      canAddMoreMedia: false,
      remainingSlots: 0,
      maxImagesAllowed: 10,
      disabledReason: "Remove video to add photos"
    )
    XCTAssertEqual(blocked.title, "Can’t attach images")
    XCTAssertEqual(blocked.subtitle, "Remove video to add photos")
  }

  #if os(iOS)
    func testInlineStickerBecomesImageAndPreservesTextLinksAndCaret() async throws {
      let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
      }
      let attachment = NSTextAttachment()
      attachment.image = image
      let text = NSMutableAttributedString(string: "Hi 👋 ")
      text.append(NSAttributedString(attachment: attachment))
      let link = URL(string: "https://bsky.app")!
      text.append(NSAttributedString(string: " link", attributes: [.link: link]))

      let stripped = try XCTUnwrap(
        ComposerImageInput.extractAttachments(
          from: text, selection: NSRange(location: text.length, length: 0)
        ))
      XCTAssertEqual(stripped.text.string, "Hi 👋  link")
      XCTAssertEqual(stripped.selection.location, stripped.text.length)
      XCTAssertEqual(stripped.text.attribute(.link, at: stripped.text.length - 1, effectiveRange: nil) as? URL, link)
      XCTAssertEqual(stripped.providers.count, 1)
      let data = try await ComposerImageInput.loadImage(from: stripped.providers[0])
      XCTAssertEqual(UIImage(data: data)?.cgImage?.width, image.cgImage?.width)
    }

    func testRawImageProvidersAreAcceptedButTextAndLinksStayText() async throws {
      let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }
      let data = try XCTUnwrap(image.pngData())
      let provider = ComposerImageInput.provider(data: data, typeIdentifier: UTType.png.identifier)
      XCTAssertTrue(ComposerImageInput.shouldAttachDirectly(provider))
      let loaded = try await ComposerImageInput.loadImage(from: provider)
      XCTAssertEqual(loaded, data)
      XCTAssertFalse(ComposerImageInput.shouldAttachDirectly(NSItemProvider(object: "hi 👋" as NSString)))
      XCTAssertFalse(
        ComposerImageInput.shouldAttachDirectly(NSItemProvider(object: URL(string: "https://bsky.app")! as NSURL)))
      XCTAssertNil(
        ComposerImageInput.extractAttachments(
          from: NSAttributedString(string: "Hi 👋 :emoji:"), selection: .init(location: 0, length: 0)
        ))
    }

    func testMissingAttachmentNeverLeaksAPlaceholderIntoPostText() throws {
      let result = try XCTUnwrap(
        ComposerImageInput.extractAttachments(
          from: NSAttributedString(string: "\u{FFFC}"), selection: .init(location: 1, length: 0)
        ))
      XCTAssertTrue(result.text.string.isEmpty)
      XCTAssertEqual(result.selection, NSRange(location: 0, length: 0))
      XCTAssertEqual(result.providers.count, 1)
      XCTAssertFalse(ComposerImageInput.shouldAttachDirectly(result.providers[0]))
    }
  #endif
}
