import CatbirdShared
import UIKit
import UniformTypeIdentifiers
import OSLog

private let logger = Logger(subsystem: "blue.catbird", category: "ShareExtension")

final class ShareViewController: UIViewController {
  private var hasStartedProcessing = false

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !hasStartedProcessing else { return }
    hasStartedProcessing = true
    Task { await processItems() }
  }

  private func finish() {
    extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
  }

  private static let activeAccountDIDKey = AppGroupConstants.UserDefaultsKeys.activeAccountDID

  private func userDefaults() -> UserDefaults {
    AppGroupConstants.sharedDefaults ?? .standard
  }

  private func activeAccountDID() -> String? {
    guard let did = userDefaults().string(forKey: Self.activeAccountDIDKey)?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !did.isEmpty else {
      return nil
    }
    return did
  }

  private func sanitizedAccountDirectoryName(for accountDID: String) -> String? {
    let trimmed = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
    let sanitized = trimmed
      .replacingOccurrences(of: ":", with: "_")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "\\", with: "_")
      .replacingOccurrences(of: "#", with: "_")
      .replacingOccurrences(of: "?", with: "_")
      .replacingOccurrences(of: "\0", with: "_")
    guard !sanitized.isEmpty, sanitized != ".", sanitized != ".." else { return nil }
    return sanitized
  }

  private func appGroupContainerURL() -> URL? {
    AppGroupConstants.containerURL
  }

  private func incomingMediaDirectory(for accountDID: String) -> URL? {
    guard let container = appGroupContainerURL(),
          let accountDirectory = sanitizedAccountDirectoryName(for: accountDID) else { return nil }
    let dir = container
      .appendingPathComponent(AppGroupConstants.ContainerPaths.sharedDraftsDirectory, isDirectory: true)
      .appendingPathComponent("Incoming", isDirectory: true)
      .appendingPathComponent(accountDirectory, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func storeDraft(_ data: Data) {
    let defaults = userDefaults()
    defaults.set(data, forKey: AppGroupConstants.UserDefaultsKeys.incomingSharedDraft)
    defaults.synchronize()
  }

  private func decodeURL(_ item: NSSecureCoding?) -> URL? {
    if let url = item as? URL { return url }
    if let str = item as? String { return URL(string: str) }
    if let data = item as? Data {
      if let url = URL(dataRepresentation: data, relativeTo: nil) { return url }
      if let str = String(data: data, encoding: .utf8) { return URL(string: str) }
    }
    return nil
  }

  private func decodeText(_ item: NSSecureCoding?) -> String? {
    if let str = item as? String { return str }
    if let attr = item as? NSAttributedString { return attr.string }
    if let data = item as? Data { return String(data: data, encoding: .utf8) }
    return nil
  }

  private func saveImage(from provider: NSItemProvider, accountDID: String) async -> URL? {
    guard let draftsDir = incomingMediaDirectory(for: accountDID) else { return nil }
    return await SharedImageAttachmentExtractor.saveImage(from: provider, toDirectory: draftsDir)
  }

  private func preferredMovieTypeIdentifier(in provider: NSItemProvider) -> String {
    provider.registeredTypeIdentifiers.first { identifier in
      identifier != UTType.movie.identifier && UTType(identifier)?.conforms(to: .movie) == true
    } ?? UTType.movie.identifier
  }

  private func saveMovie(from provider: NSItemProvider, accountDID: String) async -> URL? {
    guard provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier),
          let draftsDir = incomingMediaDirectory(for: accountDID) else { return nil }

    let typeIdentifier = preferredMovieTypeIdentifier(in: provider)

    // Prefer file representation to avoid loading whole file in memory
    let copiedURL: URL? = await withCheckedContinuation { continuation in
      provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
        guard let tempURL else {
          continuation.resume(returning: nil)
          return
        }
        let ext = tempURL.pathExtension.isEmpty ? "mov" : tempURL.pathExtension.lowercased()
        let destURL = draftsDir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        do {
          try FileManager.default.copyItem(at: tempURL, to: destURL)
          continuation.resume(returning: destURL)
        } catch {
          continuation.resume(returning: nil)
        }
      }
    }
    if let copiedURL { return copiedURL }

    // Fallback: data representation
    let destURL = draftsDir.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
    return await withCheckedContinuation { cont in
      provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
        guard let data, !data.isEmpty else {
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

  private func loadAll(accountDID: String) async -> (String?, [URL], [URL], [URL]) {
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
      let isImageProvider =
        provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
      let isMovieProvider = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)

      if imageURLs.isEmpty && videos.isEmpty && isMovieProvider {
        if let url = await saveMovie(from: provider, accountDID: accountDID) {
          videos.append(url)
          continue
        }
      }
      if videos.isEmpty && imageURLs.count < 4 && isImageProvider {
        if let url = await saveImage(from: provider, accountDID: accountDID) {
          imageURLs.append(url)
        }
      }
    }

    return (text, urls, imageURLs, videos)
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
    guard let data = SharedIPCSerialization.encode(payload, context: "ShareViewController.encodePayload") else {
      return nil
    }
    
    // Validate payload size (max 1MB to avoid UserDefaults issues)
    let maxSize = 1_024 * 1_024 // 1MB
    guard data.count <= maxSize else {
      logger.warning("SharedDraftImporter: Payload too large (\(data.count) bytes), max is \(maxSize)")
      return nil
    }
    
    return data
  }

  private func processItems() async {
    guard let accountDID = activeAccountDID() else {
      logger.warning("SharedDraftImporter: No active account; refusing to stage draft")
      showErrorAndFinish(
        message: String(
          localized: "Sign in to Catbird before sharing content.",
          comment: "Error message in the share extension when no Catbird account is signed in."
        )
      )
      return
    }

    let (text, sharedURLs, images, videos) = await loadAll(accountDID: accountDID)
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
      for fileURL in images + videos {
        try? FileManager.default.removeItem(at: fileURL)
      }
      showErrorAndFinish(
        message: String(
          localized: "Catbird can share text, links, up to 4 images, or 1 video.",
          comment: "Error message when shared content exceeds Catbird's attachment size or count limits."
        )
      )
    }
  }
}

// MARK: - App Handoff & Alerts

extension ShareViewController {
  /// Opens Catbird, which imports the saved draft into the composer when it becomes active.
  fileprivate func openComposerInApp() {
    guard let url = URL(string: "blue.catbird://share") else {
      showSavedAndFinish()
      return
    }
    if let application = hostApplication() {
      application.open(url, options: [:]) { [weak self] opened in
        Task { @MainActor [weak self] in
          guard let self else { return }
          if opened {
            self.finish()
          } else {
            self.openComposerFallback(url: url)
          }
        }
      }
      return
    }
    openComposerFallback(url: url)
  }

  fileprivate func openComposerFallback(url: URL) {
    if let windowScene = view.window?.windowScene {
      windowScene.open(url, options: nil) { [weak self] opened in
        Task { @MainActor [weak self] in
          guard let self else { return }
          if opened {
            self.finish()
          } else {
            self.openComposerViaExtensionContext(url: url)
          }
        }
      }
      return
    }
    openComposerViaExtensionContext(url: url)
  }

  fileprivate func openComposerViaExtensionContext(url: URL) {
    guard let extensionContext else {
      logger.warning("SharedDraftImporter: Catbird did not open; the draft waits for the next launch")
      showSavedAndFinish()
      return
    }
    extensionContext.open(url) { [weak self] opened in
      Task { @MainActor [weak self] in
        guard let self else { return }
        if opened {
          self.finish()
        } else {
          logger.warning("SharedDraftImporter: Catbird did not open; the draft waits for the next launch")
          self.showSavedAndFinish()
        }
      }
    }
  }

  /// Share extensions have no API for launching their app, so the shared UIApplication
  /// is reached through the responder chain that hosts this view controller.
  fileprivate func hostApplication() -> UIApplication? {
    var responder: UIResponder? = self
    while let current = responder {
      if let application = current as? UIApplication { return application }
      responder = current.next
    }
    return nil
  }

  /// When Catbird can't be opened, confirm the save and say where to finish the post.
  fileprivate func showSavedAndFinish() {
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

  fileprivate func showErrorAndFinish(message: String) {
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

  fileprivate func presentMessage(title: String, message: String, buttonTitle: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: buttonTitle, style: .default) { [weak self] _ in
      self?.finish()
    })
    present(alert, animated: true)
  }
}
