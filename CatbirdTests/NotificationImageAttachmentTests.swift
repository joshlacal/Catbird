import Foundation
import Intents
import Testing
import UserNotifications

@testable import Catbird

@Suite("Notification pictures")
struct NotificationImageAttachmentTests {
  private let thumb = "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:a/bafy@jpeg"

  @Test("Only an https Bluesky CDN address is fetched")
  func onlyBlueskyCDNAddressesAreAccepted() {
    #expect(NotificationImageAttachment.imageURL(from: ["imageUrl": thumb])?.absoluteString == thumb)
    #expect(
      NotificationImageAttachment.imageURL(
        from: ["imageUrl": "https://video.bsky.app/watch/x/thumbnail.jpg"]) != nil)

    let refused = [
      "http://cdn.bsky.app/img/x",
      "https://cdn.bsky.app.evil.example/img/x",
      "https://evil.example/cdn.bsky.app/x",
      "https://user@cdn.bsky.app/img/x",
      "https://cdn.bsky.app:8443/img/x",
      "file:///private/var/mobile/x.jpg",
      "https://cdn.bsky.app/" + String(repeating: "a", count: 600),
      ""
    ]
    for address in refused {
      #expect(NotificationImageAttachment.imageURL(from: ["imageUrl": address]) == nil, "\(address)")
    }
    #expect(NotificationImageAttachment.imageURL(from: [:]) == nil)
    #expect(NotificationImageAttachment.imageURL(from: ["imageUrl": 7]) == nil)
  }

  @Test("A CDN address without a format asks for JPEG")
  func cdnAddressAsksForJPEG() {
    let bare = "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:a/bafy"
    #expect(
      NotificationImageAttachment.imageURL(from: ["imageUrl": bare])?.absoluteString == bare + "@jpeg")
    #expect(
      NotificationImageAttachment.imageURL(from: ["imageUrl": bare + "@png"])?.absoluteString
        == bare + "@png")
    let poster = "https://video.bsky.app/watch/x/thumbnail.jpg"
    #expect(NotificationImageAttachment.imageURL(from: ["imageUrl": poster])?.absoluteString == poster)
  }

  @Test("The image type is read from the data")
  func imageTypeComesFromTheData() {
    #expect(NotificationImageAttachment.fileExtension(for: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00])) == "jpg")
    #expect(NotificationImageAttachment.fileExtension(for: Data([0x89, 0x50, 0x4E, 0x47, 0x0D])) == "png")
    #expect(NotificationImageAttachment.fileExtension(for: Data("GIF89a".utf8)) == "gif")
    #expect(NotificationImageAttachment.fileExtension(for: Data("<html>".utf8)) == nil)
    #expect(NotificationImageAttachment.fileExtension(for: Data()) == nil)
  }

  @Test("Only image data within the size limit is written")
  func onlyImagesAreWritten() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("notification-image-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
    let file = try #require(NotificationImageAttachment.writeImage(jpeg, to: directory))
    #expect(file.pathExtension == "jpg")
    #expect(try Data(contentsOf: file) == jpeg)

    #expect(NotificationImageAttachment.writeImage(Data("not an image".utf8), to: directory) == nil)
    var tooLarge = Data([0xFF, 0xD8, 0xFF])
    tooLarge.append(Data(count: NotificationImageAttachment.maxBytes))
    #expect(NotificationImageAttachment.writeImage(tooLarge, to: directory) == nil)
  }

  @Test("A push with no picture is left alone")
  func pushWithoutPictureIsUntouched() async {
    let content = UNMutableNotificationContent()
    content.title = "Robin"
    content.body = "Liked your post"
    await NotificationImageAttachment.attach(to: content, userInfo: ["reason": "like"])
    #expect(content.attachments.isEmpty)
    #expect(content.title == "Robin")
    #expect(content.body == "Liked your post")
  }

  @Test("A Bluesky direct message is presented as a message from its sender")
  func blueskyMessageIntentNamesTheSender() {
    let avatar = Data([0xFF, 0xD8, 0xFF, 0xE0])
    let intent = NotificationService.incomingMessageIntent(
      senderID: "did:plc:robin",
      senderName: "Robin",
      conversationID: "convo-1",
      senderAvatar: avatar
    )
    #expect(intent.sender?.displayName == "Robin")
    #expect(intent.sender?.personHandle?.value == "did:plc:robin")
    #expect(intent.sender?.image != nil)
    #expect(intent.conversationIdentifier == "convo-1")
    #expect(intent.speakableGroupName == nil)
    // The message text stays in the notification body, never in the intent.
    #expect(intent.content == nil)
  }
}
