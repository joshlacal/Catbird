//
//  NotificationImageAttachment.swift
//  NotificationServiceExtension
//
//  The picture on a push notification.
//
//  The gateway (nest `catbird/src/services/push/alert_image.rs`) decides whether a push may
//  show a picture and puts a thumbnail address in `imageUrl`: the post that was liked or
//  reposted, a post from an account the reader follows or subscribed to, or the post a
//  direct message shares. It never sends one for a labeled post, or for a reply, mention or
//  message from someone the reader does not follow.
//
//  This file checks the address again, downloads the picture and attaches it. Anything that
//  goes wrong leaves the notification exactly as it arrived.
//
//  Compiled into the notification extension and the tests.
//

import CatbirdNetGuard
import Foundation
import UserNotifications

enum NotificationImageAttachment {
  /// The key the gateway puts the picture's address under.
  static let userInfoKey = "imageUrl"

  /// The only hosts a push may send this device to. The same list as the gateway's.
  static let allowedHosts: Set<String> = ["cdn.bsky.app", "video.bsky.app"]

  static let maxAddressLength = 512
  static let maxBytes = 8 * 1024 * 1024
  static let maxAvatarBytes = 2 * 1024 * 1024
  static let timeout: TimeInterval = 8

  /// The picture's address, when the push carries one this device is willing to fetch.
  static func imageURL(from userInfo: [AnyHashable: Any]) -> URL? {
    guard let raw = userInfo[userInfoKey] as? String,
          raw.utf8.count <= maxAddressLength,
          let components = URLComponents(string: raw),
          components.scheme == "https",
          let host = components.host,
          allowedHosts.contains(host),
          components.port == nil,
          components.user == nil,
          components.password == nil
    else { return nil }
    return components.url.map(asJPEG)
  }

  /// The image CDN picks the format from an "@jpeg" ending on the address, and serves WebP
  /// without one. A notification can show JPEG, PNG and GIF, so ask for JPEG.
  static func asJPEG(_ url: URL) -> URL {
    guard url.host == "cdn.bsky.app", !url.lastPathComponent.contains("@"),
          let jpeg = URL(string: url.absoluteString + "@jpeg")
    else { return url }
    return jpeg
  }

  /// The file extension for image data iOS can show on a notification, read from the data
  /// itself. The CDN's addresses end in "@jpeg", which iOS cannot read a type from.
  static func fileExtension(for data: Data) -> String? {
    let head = [UInt8](data.prefix(4))
    if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
    if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
    if head.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
    return nil
  }

  /// Writes image data where a notification attachment can take it from. `nil` when the data
  /// is not an image iOS can show, is too large, or cannot be written.
  static func writeImage(_ data: Data, to directory: URL) -> URL? {
    guard !data.isEmpty, data.count <= maxBytes, let ext = fileExtension(for: data) else { return nil }
    let file = directory.appendingPathComponent("\(UUID().uuidString).\(ext)")
    do {
      try data.write(to: file, options: .atomic)
      return file
    } catch {
      return nil
    }
  }

  static func downloadData(
    from rawURL: String?,
    timeout: TimeInterval = 3,
    session: NetGuardBoundedSession? = nil
  ) async -> Data? {
    guard let rawURL,
      let url = imageURL(from: [userInfoKey: rawURL]),
      let data = await download(url, maxBytes: maxAvatarBytes, timeout: timeout, session: session),
      !data.isEmpty,
      data.count <= maxAvatarBytes,
      fileExtension(for: data) != nil
    else { return nil }
    return data
  }

  private static func download(
    _ url: URL,
    maxBytes: Int,
    timeout: TimeInterval = Self.timeout,
    session: NetGuardBoundedSession? = nil
  ) async -> Data? {
    let boundedSession: NetGuardBoundedSession
    let ownsSession: Bool
    if let session {
      boundedSession = session
      ownsSession = false
    } else {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = timeout
      configuration.timeoutIntervalForResource = timeout
      configuration.waitsForConnectivity = false
      boundedSession = NetGuardBoundedSession(configuration: configuration, guards: .system)
      ownsSession = true
    }
    defer {
      if ownsSession {
        boundedSession.invalidateAndCancel()
      }
    }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.httpShouldHandleCookies = false
    request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    request.timeoutInterval = timeout

    let policy = NetGuardHTTPRequestPolicy(
      maximumBytes: maxBytes,
      oversizeBehavior: .fail,
      redirectPolicy: .stopAndReturnResponse,
      requireSuccessStatus: true,
      totalTimeout: timeout
    )
    guard let result = try? await boundedSession.perform(request, policy: policy),
      result.response.statusCode == 200,
      let finalHost = result.finalURL.host?.lowercased(),
      allowedHosts.contains(finalHost)
    else { return nil }
    return result.data
  }

  /// Downloads the push's picture and attaches it to `content`. Does nothing when the push
  /// carries no picture, or when the download fails or is not an image.
  static func attach(
    to content: UNMutableNotificationContent,
    userInfo: [AnyHashable: Any],
    directory: URL = FileManager.default.temporaryDirectory,
    session: NetGuardBoundedSession? = nil
  ) async {
    guard let url = imageURL(from: userInfo),
      let data = await download(url, maxBytes: maxBytes, timeout: Self.timeout, session: session),
      let file = writeImage(data, to: directory),
      let attachment = try? UNNotificationAttachment(identifier: "picture", url: file, options: nil)
    else { return }
    content.attachments = [attachment]
  }
}
