//
//  PushNotificationSound.swift
//  Catbird
//
//  The bird's calls for push notifications: the in-app sounds, rendered louder
//  by `tools/bird-voice/generate.py` so they carry from a pocket.
//
//  The gateway names one of these files in `aps.sound` for the pushes it words
//  itself (likes, follows, replies, Bluesky chat): nest
//  `catbird/src/services/push/apns.rs`. Keep the two lists the same. iOS plays
//  its default sound when a push names a file this build does not have, so the
//  app and the gateway can ship in either order.
//
//  Encrypted chat pushes carry no sound, so the notification extension and the
//  app set `.message` themselves.
//
//  Compiled into the app, the notification extension and the tests.
//

import Foundation
import UserNotifications

enum PushNotificationSound: String, CaseIterable, Sendable {
  case like = "bird-notify-like"
  case repost = "bird-notify-repost"
  case follow = "bird-notify-follow"
  /// A reply, a mention or a quote.
  case reply = "bird-notify-reply"
  /// Someone the reader subscribed to posted.
  case post = "bird-notify-post"
  /// A chat message, encrypted or not.
  case message = "bird-notify-message"

  /// The name a push or a local notification refers to the sound by.
  var fileName: String { rawValue + ".wav" }

  var notificationSound: UNNotificationSound {
    UNNotificationSound(named: UNNotificationSoundName(fileName))
  }
}
