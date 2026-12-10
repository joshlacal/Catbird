import SwiftUI
import WebKit

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ExternalMediaWebView: Equatable {
    let url: URL
    let htmlString: String?
    let shouldBlur: Bool
    @Binding var isLoading: Bool
    @Binding var hasError: Bool
    private let pipCoordinator: ExternalMediaPiPCoordinator

    init(
        url: URL,
        shouldBlur: Bool,
        isLoading: Binding<Bool>,
        hasError: Binding<Bool>,
        htmlString: String? = nil,
        pipCoordinator: ExternalMediaPiPCoordinator = .shared
    ) {
        self.url = url
        self.htmlString = htmlString
        self.shouldBlur = shouldBlur
        self._isLoading = isLoading
        self._hasError = hasError
        self.pipCoordinator = pipCoordinator
    }

    // Add equatable conformance to prevent unnecessary recreation
    static func == (lhs: ExternalMediaWebView, rhs: ExternalMediaWebView) -> Bool {
        return lhs.url == rhs.url && lhs.shouldBlur == rhs.shouldBlur
    }

    @MainActor
    static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        #if os(iOS)
        // Configure for embedded content with better interactivity and PiP support
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #endif
        configuration.suppressesIncrementalRendering = false
        ExternalMediaPresentationObserver.installUserScript(on: configuration.userContentController)
        return configuration
    }
}

// MARK: - Media Presentation Observation & PiP Lifecycle

#if os(iOS)
typealias PlatformExternalMediaWebView = AutoPausingWKWebView
#elseif os(macOS)
typealias PlatformExternalMediaWebView = MacExternalMediaWKWebView
#endif

private enum ExternalMediaPresentationObserver {
    static let messageName = "catbirdMediaPresentation"

    static let userScriptSource = """
    (() => {
      if (window.__catbirdMediaPresentationInstalled) return;
      window.__catbirdMediaPresentationInstalled = true;
      const frameId = (typeof crypto !== 'undefined' && crypto.randomUUID)
        ? crypto.randomUUID()
        : String(Math.random()) + '-' + String(Date.now());
      let lastPip = null;
      let lastFullscreen = null;
      const post = (pip, fullscreen) => {
        if (pip === lastPip && fullscreen === lastFullscreen) return;
        lastPip = pip;
        lastFullscreen = fullscreen;
        try {
          window.webkit?.messageHandlers?.catbirdMediaPresentation?.postMessage({
            frameId: frameId,
            pip: pip,
            fullscreen: fullscreen
          });
        } catch (_) {}
      };
      const checkVideo = (v, eventType) => {
        if (!v) return { pip: false, fullscreen: false };
        let pip = v.webkitPresentationMode === 'picture-in-picture';
        let fullscreen = v.webkitPresentationMode === 'fullscreen' || v.webkitDisplayingFullscreen === true;
        if (eventType === 'enterpictureinpicture') pip = true;
        if (eventType === 'webkitbeginfullscreen') fullscreen = true;
        return { pip, fullscreen };
      };
      const readState = (event) => {
        const eventType = event && event.type ? event.type : '';
        let pip = Boolean(document.pictureInPictureElement);
        let fullscreen = Boolean(document.fullscreenElement || document.webkitFullscreenElement);
        if (event && event.target && event.target.tagName === 'VIDEO') {
          const targetState = checkVideo(event.target, eventType);
          if (targetState.pip) pip = true;
          if (targetState.fullscreen) fullscreen = true;
        }
        const videos = document.querySelectorAll('video');
        for (let i = 0; i < videos.length; i += 1) {
          const state = checkVideo(videos[i], '');
          if (state.pip) pip = true;
          if (state.fullscreen) fullscreen = true;
        }
        post(pip, fullscreen);
      };
      const events = [
        'webkitpresentationmodechanged',
        'enterpictureinpicture',
        'leavepictureinpicture',
        'webkitbeginfullscreen',
        'webkitendfullscreen',
        'fullscreenchange',
        'webkitfullscreenchange',
        'loadedmetadata',
        'play',
        'emptied'
      ];
      for (let i = 0; i < events.length; i += 1) {
        window.addEventListener(events[i], readState, true);
      }
      window.addEventListener('pagehide', () => {
        post(false, false);
      }, true);
    })();
    """

    @MainActor
    static func installUserScript(on controller: WKUserContentController) {
        let script = WKUserScript(
            source: userScriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        )
        controller.addUserScript(script)
    }

    @MainActor
    static func attachMessageHandler(to webView: PlatformExternalMediaWebView) {
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: messageName, contentWorld: .defaultClient)
        controller.add(WeakMediaPresentationScriptHandler(webView: webView), contentWorld: .defaultClient, name: messageName)
    }

    @MainActor
    static func detachMessageHandler(from webView: PlatformExternalMediaWebView) {
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: messageName,
            contentWorld: .defaultClient
        )
    }
}

private final class WeakMediaPresentationScriptHandler: NSObject, WKScriptMessageHandler {
    weak var webView: PlatformExternalMediaWebView?

    init(webView: PlatformExternalMediaWebView) {
        self.webView = webView
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let webView,
              let body = message.body as? [String: Any],
              let frameID = body["frameId"] as? String else {
            return
        }
        let isPiP = body["pip"] as? Bool ?? false
        let isFullscreen = body["fullscreen"] as? Bool ?? false
        webView.updateFramePresentationState(frameID: frameID, isPiP: isPiP, isFullscreen: isFullscreen)
    }
}

private final class ParkedExternalMediaDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(ExternalMediaWebViewNavigationPolicy.handleNavigationAction(navigationAction))
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        ExternalMediaWebViewNavigationPolicy.handlePopupAction(navigationAction)
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let externalWebView = webView as? PlatformExternalMediaWebView {
            externalWebView.resetPresentationState()
        }
    }
}

@MainActor
final class ExternalMediaPiPCoordinator {
    static let shared = ExternalMediaPiPCoordinator()

    let audioSession: any VideoPlaybackAudioSession
    private var activeAudioLeases: Set<UUID> = []
    private var retainedWebViews: [URL: PlatformExternalMediaWebView] = [:]
    private let parkedDelegate = ParkedExternalMediaDelegate()
    #if os(iOS)
    private weak var parkingHostView: UIView?
    #endif

    var retainedWebViewCount: Int {
        retainedWebViews.count
    }

    init(audioSession: any VideoPlaybackAudioSession = AudioSessionManager.shared) {
        self.audioSession = audioSession
    }

    func pictureInPictureStateDidChange(for webView: PlatformExternalMediaWebView, isActive: Bool) {
        if isActive {
            acquireAudioLease(for: webView)
            #if os(iOS)
            if webView.window == nil {
                scheduleParkingIfNeeded(for: webView)
            }
            #endif
            return
        }

        releaseAudioLease(for: webView)

        #if os(iOS)
        if let container = webView.hostContainer {
            // If the user closed PiP while on another tab, pause immediately so audio cannot
            // continue invisibly offscreen, then return the webView to its container.
            if container.window == nil {
                webView.pauseEmbeddedMediaPlayback()
                webView.withDetachedPauseSuppressed {
                    container.attach(webView)
                }
            } else {
                container.attach(webView)
            }
            pruneParkingHostIfEmpty()
            return
        }
        #endif

        if let url = removeRetainedEntry(for: webView) {
            _ = url
            teardownWebView(webView)
        } else if webView.superview != nil {
            #if os(iOS)
            if webView.superview === parkingHostView {
                teardownWebView(webView)
            }
            #endif
        }
    }

    func handleDismantle(webView: PlatformExternalMediaWebView, url: URL) {
        if webView.isPictureInPictureActive {
            #if os(iOS)
            webView.hostContainer = nil
            #endif
            if let existing = retainedWebViews[url], existing !== webView, !existing.isPictureInPictureActive {
                retainedWebViews.removeValue(forKey: url)
                teardownWebView(existing)
            }
            webView.navigationDelegate = parkedDelegate
            webView.uiDelegate = parkedDelegate
            retainedWebViews[url] = webView
            #if os(iOS)
            parkWebView(webView)
            #endif
        } else {
            _ = removeRetainedEntry(for: webView)
            teardownWebView(webView)
        }
    }

    func claimRetainedWebView(for url: URL) -> PlatformExternalMediaWebView? {
        guard let webView = retainedWebViews.removeValue(forKey: url) else {
            return nil
        }
        guard webView.isPictureInPictureActive else {
            teardownWebView(webView)
            return nil
        }
        return webView
    }

    #if os(iOS)
    func scheduleParkingIfNeeded(for webView: AutoPausingWKWebView) {
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            guard webView.window == nil,
                  webView.isPictureInPictureActive,
                  webView.fullscreenState == .notInFullscreen else {
                return
            }
            self.parkWebView(webView)
        }
    }

    func restoreToHostContainer(_ webView: AutoPausingWKWebView) {
        guard let container = webView.hostContainer else { return }
        container.attach(webView)
        pruneParkingHostIfEmpty()
    }

    private func parkWebView(_ webView: AutoPausingWKWebView) {
        guard let window = resolveParkingWindow(for: webView) else { return }
        let host = ensureParkingHostView(in: window, minimumSize: webView.bounds.size)
        if webView.superview !== host {
            let targetSize = CGSize(
                width: max(webView.bounds.width, host.bounds.width, 320),
                height: max(webView.bounds.height, host.bounds.height, 200)
            )
            host.frame = CGRect(x: -10000, y: -10000, width: targetSize.width, height: targetSize.height)
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.frame = host.bounds
            host.addSubview(webView)
        }
    }

    private func ensureParkingHostView(in window: UIWindow, minimumSize: CGSize) -> UIView {
        if let parkingHostView, parkingHostView.window === window {
            return parkingHostView
        }
        let width = max(minimumSize.width, 320)
        let height = max(minimumSize.height, 200)
        let host = UIView(frame: CGRect(x: -10000, y: -10000, width: width, height: height))
        host.clipsToBounds = true
        host.isUserInteractionEnabled = false
        host.isAccessibilityElement = false
        host.accessibilityElementsHidden = true
        window.addSubview(host)
        parkingHostView = host
        return host
    }

    private func pruneParkingHostIfEmpty() {
        guard let parkingHostView, parkingHostView.subviews.isEmpty else { return }
        parkingHostView.removeFromSuperview()
        self.parkingHostView = nil
    }

    private func resolveParkingWindow(for webView: AutoPausingWKWebView) -> UIWindow? {
        if let lastKnown = webView.lastKnownWindow,
           !lastKnown.isHidden,
           lastKnown.windowScene != nil {
            return lastKnown
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScenes = scenes.filter {
            $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
        }
        let candidateWindows = (activeScenes.isEmpty ? scenes : activeScenes).flatMap(\.windows)
        return candidateWindows.first(where: { $0.isKeyWindow && !$0.isHidden && $0.windowLevel == .normal })
            ?? candidateWindows.first(where: { !$0.isHidden && $0.windowLevel == .normal })
            ?? candidateWindows.first(where: { !$0.isHidden })
    }
    #endif

    private func acquireAudioLease(for webView: PlatformExternalMediaWebView) {
        let owner = webView.pipAudioOwner
        guard activeAudioLeases.insert(owner).inserted else { return }
        audioSession.acquireVideoPlayback(owner: owner)
    }

    private func releaseAudioLease(for webView: PlatformExternalMediaWebView) {
        let owner = webView.pipAudioOwner
        guard activeAudioLeases.remove(owner) != nil else { return }
        audioSession.releaseVideoPlayback(owner: owner)
    }

    @discardableResult
    private func removeRetainedEntry(for webView: PlatformExternalMediaWebView) -> URL? {
        if let url = webView.sessionURL, retainedWebViews[url] === webView {
            retainedWebViews.removeValue(forKey: url)
            return url
        }
        if let entry = retainedWebViews.first(where: { $0.value === webView }) {
            retainedWebViews.removeValue(forKey: entry.key)
            return entry.key
        }
        return nil
    }

    private func teardownWebView(_ webView: PlatformExternalMediaWebView) {
        releaseAudioLease(for: webView)
        webView.markTornDown()
        webView.resetPresentationState()
        webView.pauseEmbeddedMediaPlayback()
        webView.stopEmbeddedLoading()
        ExternalMediaPresentationObserver.detachMessageHandler(from: webView)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        #if os(iOS)
        pruneParkingHostIfEmpty()
        #endif
    }
}

// MARK: - Platform-specific conformances

#if os(iOS)
/// Subclass that pauses media when detached from the window unless PiP or fullscreen
/// transitions own the session (P282).
final class AutoPausingWKWebView: WKWebView {
    weak var pipCoordinator: ExternalMediaPiPCoordinator? = ExternalMediaPiPCoordinator.shared
    weak var hostContainer: ExternalMediaWebViewContainer?
    weak var lastKnownWindow: UIWindow?
    let pipAudioOwner = UUID()
    var sessionURL: URL?

    private(set) var pipActiveFrameIDs: Set<String> = []
    private(set) var fullscreenActiveFrameIDs: Set<String> = []
    private(set) var pauseAllMediaCallCount = 0
    private(set) var stopLoadingCallCount = 0

    private var fullscreenExitGraceDeadline: ContinuousClock.Instant?
    private var fullscreenObservation: NSKeyValueObservation?
    private var pendingGracePauseTask: Task<Void, Never>?
    private var wasPictureInPictureActive = false
    private var suppressDetachedPause = false
    private var isTornDown = false

    var isPictureInPictureActive: Bool {
        !pipActiveFrameIDs.isEmpty
    }

    var isFullscreenActive: Bool {
        !fullscreenActiveFrameIDs.isEmpty || fullscreenState != .notInFullscreen
    }

    var isInFullscreenExitGraceWindow: Bool {
        guard let deadline = fullscreenExitGraceDeadline else { return false }
        return ContinuousClock.now < deadline
    }

    var shouldPreservePlaybackWhenDetached: Bool {
        isPictureInPictureActive || isFullscreenActive || isInFullscreenExitGraceWindow
    }

    private var resolvedPiPCoordinator: ExternalMediaPiPCoordinator {
        pipCoordinator ?? .shared
    }

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        ExternalMediaPresentationObserver.attachMessageHandler(to: self)
        fullscreenObservation = observe(\.fullscreenState, options: [.old, .new]) { [weak self] _, change in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let oldState = change.oldValue ?? .notInFullscreen
                let newState = change.newValue ?? self.fullscreenState
                if oldState != .notInFullscreen && newState == .notInFullscreen {
                    self.armFullscreenExitGraceWindow()
                }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        fullscreenObservation?.invalidate()
        pendingGracePauseTask?.cancel()
    }

    @MainActor
    func updateFramePresentationState(frameID: String, isPiP: Bool, isFullscreen: Bool) {
        let wasFullscreen = !fullscreenActiveFrameIDs.isEmpty
        if isPiP {
            pipActiveFrameIDs.insert(frameID)
        } else {
            pipActiveFrameIDs.remove(frameID)
        }
        if isFullscreen {
            fullscreenActiveFrameIDs.insert(frameID)
        } else {
            fullscreenActiveFrameIDs.remove(frameID)
        }
        let nowFullscreen = !fullscreenActiveFrameIDs.isEmpty
        if wasFullscreen && !nowFullscreen {
            armFullscreenExitGraceWindow()
        }

        let nowPiP = isPictureInPictureActive
        if nowPiP != wasPictureInPictureActive {
            wasPictureInPictureActive = nowPiP
            resolvedPiPCoordinator.pictureInPictureStateDidChange(for: self, isActive: nowPiP)
        }
    }

    @MainActor
    func resetPresentationState() {
        pendingGracePauseTask?.cancel()
        pendingGracePauseTask = nil
        fullscreenExitGraceDeadline = nil
        pipActiveFrameIDs.removeAll()
        fullscreenActiveFrameIDs.removeAll()
        if wasPictureInPictureActive {
            wasPictureInPictureActive = false
            resolvedPiPCoordinator.pictureInPictureStateDidChange(for: self, isActive: false)
        }
    }

    @MainActor
    func pauseEmbeddedMediaPlayback() {
        pauseAllMediaCallCount += 1
        pauseAllMediaPlayback()
    }

    @MainActor
    func stopEmbeddedLoading() {
        stopLoadingCallCount += 1
        stopLoading()
    }

    @MainActor
    func markTornDown() {
        isTornDown = true
        pendingGracePauseTask?.cancel()
        pendingGracePauseTask = nil
    }

    @MainActor
    func withDetachedPauseSuppressed(_ body: () -> Void) {
        let previous = suppressDetachedPause
        suppressDetachedPause = true
        defer { suppressDetachedPause = previous }
        body()
    }

    private func armFullscreenExitGraceWindow() {
        fullscreenExitGraceDeadline = ContinuousClock.now.advanced(by: .milliseconds(500))
    }

    private func scheduleGracePauseCheck() {
        pendingGracePauseTask?.cancel()
        pendingGracePauseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard let self, !Task.isCancelled else { return }
            if self.window == nil && !self.shouldPreservePlaybackWhenDetached {
                self.pauseEmbeddedMediaPlayback()
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            let windowClassName = String(describing: type(of: window))
            if !windowClassName.contains("FullScreen") || lastKnownWindow == nil {
                lastKnownWindow = window
            }
            pendingGracePauseTask?.cancel()
            pendingGracePauseTask = nil
            return
        }

        if isTornDown || suppressDetachedPause {
            return
        }

        if shouldPreservePlaybackWhenDetached {
            if isPictureInPictureActive {
                resolvedPiPCoordinator.scheduleParkingIfNeeded(for: self)
            } else {
                scheduleGracePauseCheck()
            }
        } else {
            pauseEmbeddedMediaPlayback()
        }
    }
}

final class ExternalMediaWebViewContainer: UIView {
    private(set) weak var webView: AutoPausingWKWebView?

    func attach(_ webView: AutoPausingWKWebView) {
        self.webView = webView
        webView.hostContainer = self
        if webView.superview !== self {
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.frame = bounds
            addSubview(webView)
        } else if webView.frame != bounds {
            webView.frame = bounds
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let webView, webView.superview === self, webView.frame != bounds {
            webView.frame = bounds
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil,
              let webView,
              webView.hostContainer === self,
              webView.superview !== self else {
            return
        }
        (webView.pipCoordinator ?? .shared).restoreToHostContainer(webView)
    }
}

extension ExternalMediaWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> ExternalMediaWebViewContainer {
        let container = ExternalMediaWebViewContainer(frame: .zero)

        if let reclaimed = pipCoordinator.claimRetainedWebView(for: url) {
            reclaimed.pipCoordinator = pipCoordinator
            reclaimed.navigationDelegate = context.coordinator
            reclaimed.uiDelegate = context.coordinator
            context.coordinator.parent = self
            context.coordinator.loadedURL = url
            container.attach(reclaimed)
            DispatchQueue.main.async {
                self.isLoading = false
                self.hasError = false
            }
            return container
        }

        let configuration = Self.makeConfiguration()
        let webView = AutoPausingWKWebView(frame: .zero, configuration: configuration)
        webView.pipCoordinator = pipCoordinator
        webView.sessionURL = url
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = UIColor.clear
        webView.scrollView.backgroundColor = UIColor.clear

        // Enable user interaction and touch events
        webView.isUserInteractionEnabled = true
        webView.scrollView.isUserInteractionEnabled = true

        container.attach(webView)

        // Load content once at creation
        if let html = htmlString {
            webView.loadHTMLString(html, baseURL: url)
        } else {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.loadedURL = url

        return container
    }

    func updateUIView(_ container: ExternalMediaWebViewContainer, context: Context) {
        context.coordinator.parent = self
        guard let webView = container.webView else { return }
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        webView.sessionURL = url
        webView.resetPresentationState()
        if let html = htmlString {
            webView.loadHTMLString(html, baseURL: url)
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    static func dismantleUIView(_ container: ExternalMediaWebViewContainer, coordinator: Coordinator) {
        guard let webView = container.webView else { return }
        let url = coordinator.loadedURL ?? coordinator.parent.url
        (webView.pipCoordinator ?? .shared).handleDismantle(webView: webView, url: url)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
}
#elseif os(macOS)
final class MacExternalMediaWKWebView: WKWebView {
    weak var pipCoordinator: ExternalMediaPiPCoordinator? = ExternalMediaPiPCoordinator.shared
    let pipAudioOwner = UUID()
    var sessionURL: URL?

    private(set) var pipActiveFrameIDs: Set<String> = []
    private(set) var fullscreenActiveFrameIDs: Set<String> = []
    private(set) var pauseAllMediaCallCount = 0
    private(set) var stopLoadingCallCount = 0
    private var wasPictureInPictureActive = false

    var isPictureInPictureActive: Bool {
        !pipActiveFrameIDs.isEmpty
    }

    private var resolvedPiPCoordinator: ExternalMediaPiPCoordinator {
        pipCoordinator ?? .shared
    }

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        ExternalMediaPresentationObserver.attachMessageHandler(to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @MainActor
    func updateFramePresentationState(frameID: String, isPiP: Bool, isFullscreen: Bool) {
        if isPiP {
            pipActiveFrameIDs.insert(frameID)
        } else {
            pipActiveFrameIDs.remove(frameID)
        }
        if isFullscreen {
            fullscreenActiveFrameIDs.insert(frameID)
        } else {
            fullscreenActiveFrameIDs.remove(frameID)
        }
        let nowPiP = isPictureInPictureActive
        if nowPiP != wasPictureInPictureActive {
            wasPictureInPictureActive = nowPiP
            resolvedPiPCoordinator.pictureInPictureStateDidChange(for: self, isActive: nowPiP)
        }
    }

    @MainActor
    func resetPresentationState() {
        pipActiveFrameIDs.removeAll()
        fullscreenActiveFrameIDs.removeAll()
        if wasPictureInPictureActive {
            wasPictureInPictureActive = false
            resolvedPiPCoordinator.pictureInPictureStateDidChange(for: self, isActive: false)
        }
    }

    @MainActor
    func pauseEmbeddedMediaPlayback() {
        pauseAllMediaCallCount += 1
        pauseAllMediaPlayback()
    }

    @MainActor
    func stopEmbeddedLoading() {
        stopLoadingCallCount += 1
        stopLoading()
    }

    @MainActor
    func markTornDown() {}
}

extension ExternalMediaWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> MacExternalMediaWKWebView {
        if let reclaimed = pipCoordinator.claimRetainedWebView(for: url) {
            reclaimed.pipCoordinator = pipCoordinator
            reclaimed.navigationDelegate = context.coordinator
            reclaimed.uiDelegate = context.coordinator
            context.coordinator.parent = self
            context.coordinator.loadedURL = url
            DispatchQueue.main.async {
                self.isLoading = false
                self.hasError = false
            }
            return reclaimed
        }

        let configuration = Self.makeConfiguration()
        let webView = MacExternalMediaWKWebView(frame: .zero, configuration: configuration)
        webView.pipCoordinator = pipCoordinator
        webView.sessionURL = url
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false

        // macOS specific setup
        webView.setValue(false, forKey: "drawsBackground")
        webView.setValue(NSColor.clear, forKey: "backgroundColor")

        // Load content once at creation
        if let html = htmlString {
            webView.loadHTMLString(html, baseURL: url)
        } else {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.loadedURL = url

        return webView
    }

    func updateNSView(_ webView: MacExternalMediaWKWebView, context: Context) {
        context.coordinator.parent = self
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        webView.sessionURL = url
        webView.resetPresentationState()
        if let html = htmlString {
            webView.loadHTMLString(html, baseURL: url)
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    static func dismantleNSView(_ nsView: MacExternalMediaWKWebView, coordinator: Coordinator) {
        let url = coordinator.loadedURL ?? coordinator.parent.url
        (nsView.pipCoordinator ?? .shared).handleDismantle(webView: nsView, url: url)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
}
#endif

// MARK: - Navigation Policy

enum ExternalMediaWebViewNavigationDecision: Equatable, Sendable {
    case allowInWebView
    case openInSystemBrowser(URL)
    case cancel
}

enum ExternalMediaWebViewNavigationPolicy {
    static func isAllowedInWebViewURL(_ url: URL) -> Bool {
        if URLSchemePolicy.isValidatedWebURL(url) {
            return true
        }
        let normalized = url.absoluteString.lowercased()
        return normalized == "about:blank" || normalized == "about:srcdoc"
    }

    static func decideNavigation(
        url: URL?,
        isMainFrame: Bool,
        navigationType: WKNavigationType
    ) -> ExternalMediaWebViewNavigationDecision {
        guard let url else { return .cancel }
        if navigationType == .linkActivated {
            return URLSchemePolicy.isValidatedWebURL(url) ? .openInSystemBrowser(url) : .cancel
        }
        // Main-frame and subframe loads are restricted to validated web URLs and inline about frames.
        _ = isMainFrame
        return isAllowedInWebViewURL(url) ? .allowInWebView : .cancel
    }

    static func decidePopup(url: URL?) -> ExternalMediaWebViewNavigationDecision {
        guard let url, URLSchemePolicy.isValidatedWebURL(url) else {
            return .cancel
        }
        return .openInSystemBrowser(url)
    }

    static func shouldOpenErrorFallbackURL(_ url: URL) -> Bool {
        URLSchemePolicy.isValidatedWebURL(url)
    }

    @MainActor
    static func handleNavigationAction(_ navigationAction: WKNavigationAction) -> WKNavigationActionPolicy {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let decision = decideNavigation(
            url: navigationAction.request.url,
            isMainFrame: isMainFrame,
            navigationType: navigationAction.navigationType
        )
        switch decision {
        case .allowInWebView:
            return .allow
        case .openInSystemBrowser(let url):
            // Open directly in the system browser, bypassing URLHandler so untrusted embeds
            // cannot trigger OAuth callbacks or internal ExternalURLIntent deep links.
            PlatformApplication.open(url)
            return .cancel
        case .cancel:
            return .cancel
        }
    }

    @MainActor
    static func handlePopupAction(_ navigationAction: WKNavigationAction) {
        if case .openInSystemBrowser(let url) = decidePopup(url: navigationAction.request.url) {
            PlatformApplication.open(url)
        }
    }
}

// MARK: - Coordinator

extension ExternalMediaWebView {
    class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: ExternalMediaWebView
        var loadedURL: URL?

        init(_ parent: ExternalMediaWebView) {
            self.parent = parent
        }
        
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = true
                self.parent.hasError = false
            }
        }
        
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.hasError = false
            }
        }
        
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.hasError = true
            }
        }
        
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.hasError = true
            }
        }
        
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(ExternalMediaWebViewNavigationPolicy.handleNavigationAction(navigationAction))
        }
        
        // Handle popup windows (some embeds need this)
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            ExternalMediaWebViewNavigationPolicy.handlePopupAction(navigationAction)
            return nil
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if let externalWebView = webView as? PlatformExternalMediaWebView {
                externalWebView.resetPresentationState()
            }
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.hasError = true
            }
        }
    }
}

struct EmbeddedMediaWebView: View {
    let url: URL
    let embedType: ExternalMediaType
    let shouldBlur: Bool
    private let youtubeHTML: String?
    private let resolvedEmbedURL: URL?
    private let isYouTubeEmbed: Bool
    @State private var isBlurred: Bool
    @State private var isLoading: Bool
    @State private var hasError: Bool
    @State private var hasLoadedOnce = false
    @Environment(\.embedCornerRadius) private var embedCornerRadius
    
    init(url: URL, embedType: ExternalMediaType, shouldBlur: Bool) {
        self.url = url
        self.embedType = embedType
        self.shouldBlur = shouldBlur
        self._isBlurred = State(initialValue: shouldBlur)
        let embedURL = Self.buildEmbedURL(for: embedType)
        self.resolvedEmbedURL = embedURL
        switch embedType {
        case .youtube(let videoId), .youtubeShorts(let videoId):
            self.isYouTubeEmbed = true
            self.youtubeHTML = Self.youtubePlayerHTML(videoId: videoId)
        default:
            self.isYouTubeEmbed = false
            self.youtubeHTML = nil
        }
        let hasInvalidPayload = embedURL == nil || (self.isYouTubeEmbed && self.youtubeHTML == nil)
        self._isLoading = State(initialValue: !hasInvalidPayload)
        self._hasError = State(initialValue: hasInvalidPayload)
    }
    
    var body: some View {
        ZStack {
            if hasError || resolvedEmbedURL == nil || (isYouTubeEmbed && youtubeHTML == nil) {
                errorView
            } else if let embedURL = resolvedEmbedURL {
                webViewContent(embedURL: embedURL)
                    .blur(radius: isBlurred ? 60 : 0)
                    .overlay(
                        Group {
                            if shouldBlur {
                                blurOverlay
                            }
                        }
                    )
            }
            
            if isLoading && !hasLoadedOnce && !hasError {
                loadingView
            }
        }
        .frame(height: embedHeight)
        .catbirdClip(embedCornerRadius)
    }
    
    private func webViewContent(embedURL: URL) -> some View {
        ExternalMediaWebView(
            url: embedURL,
            shouldBlur: shouldBlur,
            isLoading: $isLoading,
            hasError: $hasError,
            htmlString: youtubeHTML
        )
        .id(embedURL.absoluteString) // Stable identity prevents recreation
        .onChange(of: isLoading) { _, newValue in
            if !newValue && !hasError {
                hasLoadedOnce = true
            }
        }
    }
    

    static func youtubePlayerHTML(videoId: String) -> String? {
        guard ExternalMediaType.isValidYouTubeVideoId(videoId) else {
            return nil
        }
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' https://www.youtube.com https://s.ytimg.com; style-src 'unsafe-inline'; frame-src https://www.youtube.com https://www.youtube-nocookie.com; child-src https://www.youtube.com https://www.youtube-nocookie.com; img-src https://i.ytimg.com https://*.ytimg.com; base-uri 'none'; form-action 'none'; object-src 'none'">
        <style>
        *{margin:0;padding:0;box-sizing:border-box}
        html,body{width:100%;height:100%;overflow:hidden;background:#000}
        #player{position:absolute;top:0;left:0;width:100%;height:100%}
        #player iframe{width:100%!important;height:100%!important}
        </style>
        </head>
        <body>
        <div id="player" data-video-id="\(videoId)"></div>
        <script src="https://www.youtube.com/iframe_api"></script>
        <script>
        function onYouTubeIframeAPIReady(){
          var playerEl=document.getElementById('player');
          var videoId=playerEl?playerEl.dataset.videoId:'';
          if(!/^[A-Za-z0-9_-]{11}$/.test(videoId)){return;}
          new YT.Player('player',{
            width:'100%',
            height:'100%',
            videoId:videoId,
            playerVars:{
              playsinline:1,
              autoplay:0,
              rel:0,
              modestbranding:1,
              origin:'https://youtube.catbird.blue'
            },
            events:{
              onError:function(e){
                var msg=document.createElement('div');
                msg.textContent='Video unavailable';
                msg.style.cssText='color:#fff;display:flex;align-items:center;justify-content:center;height:100vh;font-family:-apple-system,sans-serif;font-size:14px';
                document.body.replaceChildren(msg);
              }
            }
          })
        }
        </script>
        </body>
        </html>
        """
    }

    private var embedURL: URL? {
        Self.buildEmbedURL(for: embedType)
    }

    static func buildEmbedURL(for embedType: ExternalMediaType) -> URL? {
        switch embedType {
        case .youtube(let videoId), .youtubeShorts(let videoId):
            guard ExternalMediaType.isValidYouTubeVideoId(videoId) else { return nil }
            var components = URLComponents()
            components.scheme = "https"
            components.host = "youtube.catbird.blue"
            components.queryItems = [
                URLQueryItem(name: "v", value: videoId),
                URLQueryItem(name: "autoplay", value: "0"),
                URLQueryItem(name: "playsinline", value: "1")
            ]
            return components.url
        case .vimeo(let videoId):
            guard ExternalMediaType.isValidVimeoVideoId(videoId) else { return nil }
            var components = URLComponents()
            components.scheme = "https"
            components.host = "player.vimeo.com"
            components.path = "/video/\(videoId)"
            return components.url
        case .twitch(let channelOrVideo):
            var components = URLComponents()
            components.scheme = "https"
            components.host = "player.twitch.tv"
            components.path = "/"
            if channelOrVideo.hasPrefix("videos/") {
                let videoId = String(channelOrVideo.dropFirst("videos/".count))
                guard ExternalMediaType.isValidTwitchVideoId(videoId) else { return nil }
                components.queryItems = [
                    URLQueryItem(name: "video", value: videoId),
                    URLQueryItem(name: "parent", value: "catbird.app")
                ]
            } else {
                guard ExternalMediaType.isValidTwitchChannel(channelOrVideo) else { return nil }
                components.queryItems = [
                    URLQueryItem(name: "channel", value: channelOrVideo),
                    URLQueryItem(name: "parent", value: "catbird.app")
                ]
            }
            return components.url
        case .spotify(let contentType, let contentId):
            guard ExternalMediaType.isValidSpotifyContentId(contentId) else { return nil }
            var components = URLComponents()
            components.scheme = "https"
            components.host = "open.spotify.com"
            components.path = "/embed/\(contentType.rawValue)/\(contentId)"
            return components.url
        case .appleMusic(let contentType, let contentId):
            guard ExternalMediaType.isValidAppleMusicContentId(contentId) else { return nil }
            // Apple Music uses MusicKit embeds
            var components = URLComponents()
            components.scheme = "https"
            components.host = "embed.music.apple.com"
            components.path = "/\(contentType.rawValue)/\(contentId)"
            return components.url
        case .soundcloud(let trackUrl):
            guard let parsed = URL(string: trackUrl),
                  ExternalMediaType.isAllowedWebMediaURL(parsed, matchingDomain: "soundcloud.com") else {
                return nil
            }
            var components = URLComponents()
            components.scheme = "https"
            components.host = "w.soundcloud.com"
            components.path = "/player/"
            components.queryItems = [
                URLQueryItem(name: "url", value: parsed.absoluteString),
                URLQueryItem(name: "auto_play", value: "false"),
                URLQueryItem(name: "hide_related", value: "true"),
                URLQueryItem(name: "show_comments", value: "false"),
                URLQueryItem(name: "show_user", value: "true"),
                URLQueryItem(name: "show_reposts", value: "false")
            ]
            return components.url
        case .giphy(let gifId):
            guard ExternalMediaType.isValidGiphyId(gifId) else { return nil }
            var components = URLComponents()
            components.scheme = "https"
            components.host = "giphy.com"
            components.path = "/embed/\(gifId)"
            return components.url
        case .tenor(let gifId):
            guard ExternalMediaType.isValidTenorId(gifId) else { return nil }
            var components = URLComponents()
            components.scheme = "https"
            components.host = "tenor.com"
            components.path = "/embed/\(gifId)"
            return components.url
        case .flickr(let photoId):
            guard ExternalMediaType.isValidFlickrId(photoId) else { return nil }
            var components = URLComponents()
            components.scheme = "https"
            components.host = "live.staticflickr.com"
            components.path = "/embed/\(photoId)"
            return components.url
        case .bandcamp(let trackOrAlbumUrl):
            guard let parsed = URL(string: trackOrAlbumUrl),
                  ExternalMediaType.isAllowedWebMediaURL(parsed, matchingDomain: "bandcamp.com"),
                  let encodedUrl = parsed.absoluteString.addingPercentEncoding(withAllowedCharacters: Self.bandcampPathSegmentAllowed) else {
                return nil
            }
            var components = URLComponents()
            components.scheme = "https"
            components.host = "bandcamp.com"
            components.percentEncodedPath = "/EmbeddedPlayer/url=\(encodedUrl)/size=large/bgcol=ffffff/linkcol=0687f5/tracklist=false/artwork=small/transparent=true/"
            return components.url
        }
    }

    private static let bandcampPathSegmentAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()
    
    private var embedHeight: CGFloat {
        switch embedType {
        case .youtube, .youtubeShorts, .vimeo:
            return 200 // 16:9 aspect ratio for videos
        case .twitch:
            return 250 // Slightly taller for Twitch chat
        case .spotify, .appleMusic, .soundcloud:
            return 152 // Music player height
        case .bandcamp:
            return 120 // Bandcamp audio player height
        case .giphy, .tenor:
            return 300 // GIF display height
        case .flickr:
            return 350 // Photo display height
        }
    }
    
    @ViewBuilder
    private var blurOverlay: some View {
        if isBlurred {
            ZStack {
                Color.black.opacity(0.3)
                
                VStack(spacing: 8) {
                    Image(systemName: "eye.slash.fill")
                        .foregroundColor(.white)
                        .font(.title2)
                    
                    Text("Sensitive Content")
                        .foregroundColor(.white)
                        .font(.headline)
                    
                    Button("Show") {
                        withAnimation {
                            isBlurred = false
                        }
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, Space.lg)
                    .padding(.vertical, Space.sm)
                    .background(Color.white.opacity(0.2))
                    .catbirdClip(.sm)
                }
            }
            .onTapGesture {
                withAnimation {
                    isBlurred = false
                }
            }
        }
    }
    
    private var systemBackgroundColor: Color {
        #if os(iOS)
        return Color(platformColor: PlatformColor.platformSystemBackground)
        #elseif os(macOS)
        return Color(NSColor.windowBackgroundColor)
        #endif
    }
    
    private var loadingView: some View {
        VStack(spacing: 8) {
            ProgressView()
                .scaleEffect(0.8)
                .progressViewStyle(CircularProgressViewStyle(tint: .secondary))
            Text("Loading…")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(Space.md)
        .background(systemBackgroundColor.opacity(0.9))
        .catbirdClip(.sm)
        .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }
    
    private var errorView: some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundColor(.orange)
                .font(.title2)
            
            Text("Failed to load embed")
                .font(.headline)
                .foregroundColor(.primary)
            
            Text("Tap to open in browser")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.gray.opacity(0.1))
        .onTapGesture {
            guard ExternalMediaWebViewNavigationPolicy.shouldOpenErrorFallbackURL(url) else { return }
            PlatformApplication.open(url)
        }
    }
}

enum ExternalMediaType: Equatable {
    case youtube(videoId: String)
    case youtubeShorts(videoId: String)
    case vimeo(videoId: String)
    case twitch(channelOrVideo: String)
    case spotify(contentType: SpotifyContentType, contentId: String)
    case appleMusic(contentType: AppleMusicContentType, contentId: String)
    case soundcloud(trackUrl: String)
    case giphy(gifId: String)
    case tenor(gifId: String)
    case flickr(photoId: String)
    case bandcamp(url: String)
    
    var provider: ExternalMediaProvider {
        switch self {
        case .youtube: return .youtube
        case .youtubeShorts: return .youtubeShorts
        case .vimeo: return .vimeo
        case .twitch: return .twitch
        case .spotify: return .spotify
        case .appleMusic: return .appleMusic
        case .soundcloud: return .soundcloud
        case .giphy: return .giphy
        case .tenor: return .tenor
        case .flickr: return .flickr
        case .bandcamp: return .bandcamp
        }
    }
    enum SpotifyContentType: String {
        case track, album, playlist, artist, show, episode
    }
    
    enum AppleMusicContentType: String {
        case song, album, playlist, artist
    }
    
    static func hostMatches(_ host: String, domain: String) -> Bool {
        host == domain || host.hasSuffix(".\(domain)")
    }

    static func isAllowedWebMediaURL(_ url: URL, matchingDomain domain: String? = nil) -> Bool {
        guard URLSchemePolicy.isValidatedWebURL(url),
              let host = url.host?.lowercased() else {
            return false
        }
        if let domain {
            return hostMatches(host, domain: domain)
        }
        return true
    }

    static func isValidYouTubeVideoId(_ id: String) -> Bool {
        guard id.count == 11 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
                || scalar == "-"
        }
    }

    static func isValidVimeoVideoId(_ id: String) -> Bool {
        guard (4...20).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    static func isValidTwitchVideoId(_ id: String) -> Bool {
        guard (1...20).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    static func isValidTwitchChannel(_ channel: String) -> Bool {
        guard (1...32).contains(channel.count) else { return false }
        return channel.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
        }
    }

    static func isValidSpotifyContentId(_ id: String) -> Bool {
        guard (1...64).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
        }
    }

    static func isValidAppleMusicContentId(_ id: String) -> Bool {
        guard (1...64).contains(id.count), !id.contains("..") else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "."
                || scalar == "_"
                || scalar == "-"
        }
    }

    static func isValidGiphyId(_ id: String) -> Bool {
        guard (4...64).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
        }
    }

    static func isValidTenorId(_ id: String) -> Bool {
        guard (3...64).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
                || scalar == "-"
        }
    }

    static func isValidFlickrId(_ id: String) -> Bool {
        guard (3...32).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
        }
    }

    private static func pathSegments(from components: URLComponents) -> [String] {
        components.path.split(separator: "/").map(String.init)
    }

    static func detect(from url: URL) -> ExternalMediaType? {
        guard isAllowedWebMediaURL(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        let segments = pathSegments(from: components)

        if hostMatches(host, domain: "youtube.com") || hostMatches(host, domain: "youtu.be") {
            if let (videoId, isShorts) = extractYouTubeVideo(from: components, host: host, segments: segments) {
                return isShorts ? .youtubeShorts(videoId: videoId) : .youtube(videoId: videoId)
            }
        } else if hostMatches(host, domain: "vimeo.com") {
            if let videoId = extractVimeoVideoId(from: segments) {
                return .vimeo(videoId: videoId)
            }
        } else if hostMatches(host, domain: "twitch.tv") {
            if let channelOrVideo = extractTwitchInfo(from: segments) {
                return .twitch(channelOrVideo: channelOrVideo)
            }
        } else if hostMatches(host, domain: "spotify.com") {
            if let (contentType, contentId) = extractSpotifyContent(from: segments) {
                return .spotify(contentType: contentType, contentId: contentId)
            }
        } else if hostMatches(host, domain: "music.apple.com") {
            if let (contentType, contentId) = extractAppleMusicContent(from: segments) {
                return .appleMusic(contentType: contentType, contentId: contentId)
            }
        } else if hostMatches(host, domain: "soundcloud.com") {
            return .soundcloud(trackUrl: url.absoluteString)
        } else if hostMatches(host, domain: "giphy.com") {
            if let gifId = extractGiphyId(from: segments) {
                return .giphy(gifId: gifId)
            }
        } else if hostMatches(host, domain: "tenor.com") {
            if let gifId = extractTenorId(from: host, segments: segments) {
                return .tenor(gifId: gifId)
            }
        } else if hostMatches(host, domain: "flickr.com") || hostMatches(host, domain: "flic.kr") {
            if let photoId = extractFlickrId(from: host, segments: segments) {
                return .flickr(photoId: photoId)
            }
        } else if hostMatches(host, domain: "bandcamp.com") {
            if segments.contains("album") || segments.contains("track") {
                return .bandcamp(url: url.absoluteString)
            }
        }

        return nil
    }

    private static func extractYouTubeVideo(
        from components: URLComponents,
        host: String,
        segments: [String]
    ) -> (videoId: String, isShorts: Bool)? {
        if hostMatches(host, domain: "youtu.be") {
            guard segments.count == 1,
                  let candidate = segments.first,
                  isValidYouTubeVideoId(candidate) else {
                return nil
            }
            return (candidate, false)
        }

        if segments.count >= 2, segments[0] == "shorts" {
            let candidate = segments[1]
            guard isValidYouTubeVideoId(candidate) else { return nil }
            return (candidate, true)
        }

        if let candidate = components.queryItems?.first(where: { $0.name == "v" })?.value,
           isValidYouTubeVideoId(candidate) {
            return (candidate, false)
        }

        return nil
    }

    private static func extractVimeoVideoId(from segments: [String]) -> String? {
        for segment in segments where isValidVimeoVideoId(segment) {
            return segment
        }
        return nil
    }

    private static func extractTwitchInfo(from segments: [String]) -> String? {
        if let videosIndex = segments.firstIndex(of: "videos"),
           videosIndex + 1 < segments.count {
            let videoId = segments[videosIndex + 1]
            guard isValidTwitchVideoId(videoId) else { return nil }
            return "videos/\(videoId)"
        }
        if let channel = segments.first, isValidTwitchChannel(channel) {
            return channel
        }
        return nil
    }

    private static func extractSpotifyContent(from segments: [String]) -> (SpotifyContentType, String)? {
        for (index, segment) in segments.enumerated() {
            if let contentType = SpotifyContentType(rawValue: segment),
               index + 1 < segments.count {
                let contentId = segments[index + 1]
                guard isValidSpotifyContentId(contentId) else { return nil }
                return (contentType, contentId)
            }
        }
        return nil
    }

    private static func extractAppleMusicContent(from segments: [String]) -> (AppleMusicContentType, String)? {
        // Apple Music URLs: https://music.apple.com/us/song/song-name/id123456789
        for (index, segment) in segments.enumerated() {
            if let contentType = AppleMusicContentType(rawValue: segment),
               index + 2 < segments.count {
                let rawId = segments[index + 2]
                let contentId = rawId.hasPrefix("id") ? String(rawId.dropFirst(2)) : rawId
                guard isValidAppleMusicContentId(contentId) else { return nil }
                return (contentType, contentId)
            }
        }
        return nil
    }

    private static func extractGiphyId(from segments: [String]) -> String? {
        // GIPHY URLs: https://giphy.com/gifs/gif-name-ABC123
        // or https://media.giphy.com/media/ABC123/giphy.gif
        if let gifsIndex = segments.firstIndex(of: "gifs"),
           gifsIndex + 1 < segments.count {
            let slug = segments[gifsIndex + 1]
            guard let candidate = slug.split(separator: "-").last.map(String.init),
                  isValidGiphyId(candidate) else {
                return nil
            }
            return candidate
        }
        if let mediaIndex = segments.firstIndex(of: "media"),
           mediaIndex + 1 < segments.count {
            let candidate = segments[mediaIndex + 1]
            guard isValidGiphyId(candidate) else { return nil }
            return candidate
        }
        return nil
    }

    private static func extractTenorId(from host: String, segments: [String]) -> String? {
        // Tenor URLs: https://tenor.com/view/gif-name-123456789
        // or https://media.tenor.com/ABC123/video.mp4
        if let viewIndex = segments.firstIndex(of: "view"),
           viewIndex + 1 < segments.count {
            let slug = segments[viewIndex + 1]
            guard let candidate = slug.split(separator: "-").last.map(String.init),
                  isValidTenorId(candidate) else {
                return nil
            }
            return candidate
        }
        if host == "media.tenor.com",
           let candidate = segments.first,
           isValidTenorId(candidate) {
            return candidate
        }
        return nil
    }

    private static func extractFlickrId(from host: String, segments: [String]) -> String? {
        // Flickr URLs: https://www.flickr.com/photos/username/123456789/
        // or https://flic.kr/p/ABC123
        if let photosIndex = segments.firstIndex(of: "photos"),
           photosIndex + 2 < segments.count {
            let candidate = segments[photosIndex + 2]
            guard (4...24).contains(candidate.count),
                  candidate.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
                return nil
            }
            return candidate
        }
        if hostMatches(host, domain: "flic.kr"),
           segments.count >= 2,
           segments[0] == "p" {
            let candidate = segments[1]
            guard isValidFlickrId(candidate) else { return nil }
            return candidate
        }
        return nil
    }

    // Legacy method for compatibility
    private static func extractSpotifyTrackId(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        if let (contentType, contentId) = extractSpotifyContent(from: pathSegments(from: components)),
           contentType == .track {
            return contentId
        }
        return nil
    }
}
