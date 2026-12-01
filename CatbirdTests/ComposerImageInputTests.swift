#if os(iOS)
import XCTest
import UIKit
import UniformTypeIdentifiers
@testable import Catbird

@MainActor
final class ComposerImageInputTests: XCTestCase {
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

    let stripped = try XCTUnwrap(ComposerImageInput.extractAttachments(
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
    XCTAssertFalse(ComposerImageInput.shouldAttachDirectly(NSItemProvider(object: URL(string: "https://bsky.app")! as NSURL)))
    XCTAssertNil(ComposerImageInput.extractAttachments(
      from: NSAttributedString(string: "Hi 👋 :emoji:"), selection: .init(location: 0, length: 0)
    ))
  }

  func testMissingAttachmentNeverLeaksAPlaceholderIntoPostText() throws {
    let result = try XCTUnwrap(ComposerImageInput.extractAttachments(
      from: NSAttributedString(string: "\u{FFFC}"), selection: .init(location: 1, length: 0)
    ))
    XCTAssertTrue(result.text.string.isEmpty)
    XCTAssertEqual(result.selection, NSRange(location: 0, length: 0))
    XCTAssertEqual(result.providers.count, 1)
    XCTAssertFalse(ComposerImageInput.shouldAttachDirectly(result.providers[0]))
  }
}
#endif
