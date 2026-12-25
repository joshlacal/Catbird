import Foundation
import Observation
import OSLog

@Observable
@MainActor
final class ExternalURLIntentPresenter {
    private let logger = Logger(subsystem: "blue.catbird", category: "ExternalURLIntentPresenter")

    var activeIntent: ExternalURLIntent?
    var pendingIntent: ExternalURLIntent?
    var lastDeliveredURL: String?
    /// The same URL can arrive twice in quick succession (scene `onOpenURL` plus `URLHandler`).
    /// Only that burst is ignored; tapping the same link again later opens it again.
    private var lastDeliveredAt: Date?
    private let duplicateDeliveryWindow: TimeInterval = 1

    init() {}

    func handleIntent(_ intent: ExternalURLIntent, from url: URL, appState: AppState?) {
        let urlString = url.absoluteString
        let now = Date()
        if lastDeliveredURL == urlString,
           let lastDeliveredAt,
           now.timeIntervalSince(lastDeliveredAt) < duplicateDeliveryWindow {
            logger.info("Ignoring duplicate external intent delivery: \(intent.logKind, privacy: .public)")
            return
        }
        lastDeliveredURL = urlString
        lastDeliveredAt = now

        guard let appState = appState, appState.isAuthenticated else {
            logger.info("User not authenticated; retaining pending intent: \(intent.logKind, privacy: .public)")
            pendingIntent = intent
            return
        }

        logger.info("Presenting active intent: \(intent.logKind, privacy: .public)")
        activeIntent = intent
    }

    func flushPendingIntent(with appState: AppState) {
        guard let pending = pendingIntent, appState.isAuthenticated else { return }
        logger.info("Flushing pending intent after authentication: \(pending.logKind, privacy: .public)")
        pendingIntent = nil
        activeIntent = pending
    }

    func clearActiveIntent() {
        activeIntent = nil
        lastDeliveredURL = nil
        lastDeliveredAt = nil
    }
}
