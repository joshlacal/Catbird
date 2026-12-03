import Foundation
import Testing
import UserNotifications

@testable import Catbird

@Suite("Push notification sounds")
struct PushNotificationSoundTests {

  @Test("every notification sound ships in the app bundle", arguments: PushNotificationSound.allCases)
  func soundResourceExists(sound: PushNotificationSound) throws {
    let url = try #require(
      Bundle.main.url(forResource: sound.rawValue, withExtension: "wav"),
      "\(sound.fileName) is missing from the bundle")
    let size = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    #expect(size > 44, "\(sound.fileName) has no audio data")
  }

  /// The gateway names these files in `aps.sound` (nest `services/push/apns.rs`).
  /// Renaming one here without the gateway makes that push fall back to the system sound.
  @Test("the file names are the ones the gateway sends")
  func fileNamesMatchTheGateway() {
    #expect(
      Set(PushNotificationSound.allCases.map(\.fileName)) == [
        "bird-notify-like.wav",
        "bird-notify-repost.wav",
        "bird-notify-follow.wav",
        "bird-notify-reply.wav",
        "bird-notify-post.wav",
        "bird-notify-message.wav",
      ])
  }

  @Test("a notification sound is not an interface sound")
  func separateFromInterfaceSounds() {
    let interface = Set(BirdVoice.Sound.allCases.map(\.rawValue))
    #expect(interface.isDisjoint(with: PushNotificationSound.allCases.map(\.rawValue)))
  }
}
