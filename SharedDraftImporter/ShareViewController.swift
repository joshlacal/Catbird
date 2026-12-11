import UIKit
import UniformTypeIdentifiers
import OSLog

private let logger = Logger(subsystem: "blue.catbird", category: "ShareExtension")

struct SharedIncomingPayload: Codable {
  let accountDID: String?
  let text: String?
  let urls: [String]
  // Prefer file URLs to avoid large payloads; keep images for backward compat
  let imageURLs: [String]
  let images: [Data]? // legacy
  let videoURLs: [String] // File URLs in app group container
}

final class ShareViewController: UIViewController {
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    Task { await processItems() }
  }

  private func finish() {
    extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
  }

  private func userDefaults() -> UserDefaults {
    UserDefaults(suiteName: "group.blue.catbird.shared") ?? .standard
  }

  private func appGroupContainerURL() -> URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.blue.catbird.shared")
  }

  private func activeAccountDID() -> String? {
    guard let did = userDefaults().string(forKey: "activeAccountDID")?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !did.isEmpty else {
      return nil
    }
    return did
  }

  private nonisolated static func sanitizedIncomingDirectoryName(for accountDID: String) -> String? {
    let trimmed = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
    return trimmed.replacingOccurrences(of: "/", with: "_")
  }

  private func incomingDraftsDirectory(for accountDID: String) -> URL? {
    guard let container = appGroupContainerURL(),
          let dirName = Self.sanitizedIncomingDirectoryName(for: accountDID) else { return nil }
    let dir = container
      .appendingPathComponent("SharedDrafts", isDirectory: true)
      .appendingPathComponent("Incoming", isDirectory: true)
      .appendingPathComponent(dirName, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func storeDraft(_ data: Data) {
    let defaults = userDefaults()
    defaults.set(data, forKey: "incoming_shared_draft")
    defaults.synchronize()
  }

  private func decodeURL(_ item: NSSecureCoding?) -> URL? {
    if let url = item as? URL { return url }
    if let str = item as? String { return URL(string: str) }
    return nil
  }

  private func decodeText(_ item: NSSecureCoding?) -> String? {
    if let str = item as? String { return str }
    return nil
  }

  private func decodeImageData(_ provider: NSItemProvider, completion: @escaping (Data?) -> Void) {
    if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
      provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
        completion(data)
      }
    } else {
      completion(nil)
    }
  }

  private func saveImageData(_ data: Data, accountDID: String) -> URL? {
    guard let draftsDir = incomingDraftsDirectory(for: accountDID) else { return nil }
    let destURL = draftsDir
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("jpg")
    do {
      try data.write(to: destURL, options: .atomic)
      return destURL
    } catch {
      return nil
    }
  }

  private func saveMovie(from provider: NSItemProvider, accountDID: String) async -> URL? {
    guard provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier),
          let draftsDir = incomingDraftsDirectory(for: accountDID) else { return nil }

    // Destination URL
    let destURL = draftsDir
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("mov")

    // Prefer file representation to avoid loading whole file in memory
    var resultURL: URL?
    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
      provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { tempURL, _ in
        defer { cont.resume() }
        guard let tempURL else { return }
        do {
          try FileManager.default.copyItem(at: tempURL, to: destURL)
          resultURL = destURL
        } catch {
          // Fallback to data representation below
        }
      }
    }
    if let u = resultURL { return u }

    // Fallback: data representation
    return await withCheckedContinuation { cont in
      provider.loadDataRepresentation(forTypeIdentifier: UTType.movie.identifier) { data, _ in
        guard let data else {
          cont.resume(returning: nil)
          return
        }
        do {
          try data.write(to: destURL, options: .atomic)
          cont.resume(returning: destURL)
        } catch {
          cont.resume(returning: nil)
        }
      }
    }
  }

  private func collectProviders() -> [NSItemProvider] {
    guard let contextItems = extensionContext?.inputItems as? [NSExtensionItem] else {
      return []
    }
    return contextItems.compactMap { $0.attachments }.flatMap { $0 }
  }

  private func loadAll(for accountDID: String) async -> (String?, [URL], [URL], [URL]) {
    let providers = collectProviders()
    var text: String? = nil
    var urls: [URL] = []
    var imageURLs: [URL] = []
    var videos: [URL] = []

    for provider in providers {
      if text == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
          provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
            text = self.decodeText(item)
            cont.resume()
          }
        }
      }
      if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
          provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
            // Images and videos shared from Files also arrive as file URLs; only web links belong in the post.
            if let u = self.decodeURL(item), let scheme = u.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
              urls.append(u)
            }
            cont.resume()
          }
        }
      }
      if imageURLs.count < 4 && provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
          self.decodeImageData(provider) { data in
            if let d = data, let url = self.saveImageData(d, accountDID: accountDID) {
              imageURLs.append(url)
            }
            cont.resume()
          }
        }
      }
      if videos.isEmpty && provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
        if let url = await saveMovie(from: provider, accountDID: accountDID) {
          videos.append(url)
        }
      }
    }

    return (text, urls, imageURLs, videos)
  }

  private func removeTemporaryFiles(_ urls: [URL]) {
    for url in urls where url.isFileURL {
      try? FileManager.default.removeItem(at: url)
    }
  }

  private func encodePayload(
    accountDID: String,
    text: String?,
    urls: [URL],
    imageURLs: [URL],
    videos: [URL]
  ) -> Data? {
    let payload = SharedIncomingPayload(
      accountDID: accountDID,
      text: text,
      urls: urls.map { $0.absoluteString },
      imageURLs: imageURLs.map { $0.absoluteString },
      images: nil,
      videoURLs: videos.map { $0.absoluteString }
    )
    guard let data = try? JSONEncoder().encode(payload) else { return nil }
    
    // Validate payload size (max 1MB to avoid UserDefaults issues)
    let maxSize = 1_024 * 1_024 // 1MB
    guard data.count <= maxSize else {
      logger.warning("SharedDraftImporter: Payload too large (\(data.count) bytes), max is \(maxSize)")
      return nil
    }
    
    return data
  }

  /// Opens Catbird, which imports the saved draft into the composer when it becomes active.
  private func openComposerInApp() {
    guard let url = URL(string: "blue.catbird://share"), let application = hostApplication() else {
      showSavedAndFinish()
      return
    }
    application.open(url, options: [:]) { [weak self] opened in
      guard let self else { return }
      if opened {
        self.finish()
      } else {
        logger.warning("SharedDraftImporter: Catbird did not open; the draft waits for the next launch")
        self.showSavedAndFinish()
      }
    }
  }

  /// Share extensions have no API for launching their app, so the shared UIApplication
  /// is reached through the responder chain that hosts this view controller.
  private func hostApplication() -> UIApplication? {
    var responder: UIResponder? = self
    while let current = responder {
      if let application = current as? UIApplication { return application }
      responder = current.next
    }
    return nil
  }

  /// When Catbird can't be opened, confirm the save and say where to finish the post.
  private func showSavedAndFinish() {
    presentMessage(
      title: String(
        localized: "Saved to Catbird",
        comment: "Alert title confirming shared content was saved as a draft in Catbird."
      ),
      message: String(
        localized: "Open Catbird to finish your post.",
        comment: "Alert message instructing the user to open Catbird to publish their shared draft."
      ),
      buttonTitle: String(
        localized: "Done",
        comment: "Button dismissing the share extension confirmation alert."
      )
    )
  }

  private func showErrorAndFinish(message: String) {
    presentMessage(
      title: String(
        localized: "Couldn’t Add to Catbird",
        comment: "Alert title when shared content cannot be imported into Catbird."
      ),
      message: message,
      buttonTitle: String(
        localized: "OK",
        comment: "Button dismissing an error alert in the share extension."
      )
    )
  }

  private func presentMessage(title: String, message: String, buttonTitle: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: buttonTitle, style: .default) { [weak self] _ in
      self?.finish()
    })
    present(alert, animated: true)
  }

  private func processItems() async {
    guard let accountDID = activeAccountDID() else {
      logger.warning("SharedDraftImporter: No active account; refusing to stage shared draft")
      showErrorAndFinish(
        message: String(
          localized: "Sign in to Catbird before sharing content.",
          comment: "Error message in the share extension when no Catbird account is signed in."
        )
      )
      return
    }

    let (text, sharedURLs, images, videos) = await loadAll(for: accountDID)
    // Safari and many apps send the link both as text and as a URL; keep one copy.
    let urls = sharedURLs.reduce(into: [URL]()) { kept, url in
      guard !kept.contains(url), !(text?.contains(url.absoluteString) ?? false) else { return }
      kept.append(url)
    }
    let hasText = !(text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    guard hasText || !urls.isEmpty || !images.isEmpty || !videos.isEmpty else {
      logger.warning("SharedDraftImporter: Nothing shareable was found")
      showErrorAndFinish(
        message: String(
          localized: "This item can’t be shared to Catbird.",
          comment: "Error message when a shared item has no supported text, link, image, or video."
        )
      )
      return
    }
    guard activeAccountDID() == accountDID else {
      removeTemporaryFiles(images + videos)
      logger.warning("SharedDraftImporter: Active account changed while staging shared draft")
      showErrorAndFinish(
        message: String(
          localized: "Sign in to Catbird before sharing content.",
          comment: "Error message in the share extension when no Catbird account is signed in."
        )
      )
      return
    }
    if let data = encodePayload(
      accountDID: accountDID,
      text: text,
      urls: urls,
      imageURLs: images,
      videos: videos
    ) {
      storeDraft(data)
      openComposerInApp()
    } else {
      removeTemporaryFiles(images + videos)
      showErrorAndFinish(
        message: String(
          localized: "Catbird can share text, links, up to 4 images, or 1 video.",
          comment: "Error message when shared content exceeds Catbird's attachment size or count limits."
        )
      )
    }
  }
}
