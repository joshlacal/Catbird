//
//  FullscreenVideoPlayerView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2/26/25.
//

// Full-screen video cover: AVKit's inline controls plus Catbird's own Close button,
// because AVKit draws no Done button for a player embedded in a SwiftUI cover.
import SwiftUI
import AVKit
import AVFoundation
import Petrel
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
import AVFoundation
#endif

struct FullscreenVideoPlayerView: View {
    let originalPlayer: AVPlayer
    let model: VideoModel
    @Environment(\.dismiss) private var dismiss
    @State private var fullscreenAudioOwner = UUID()
    @State private var remutesOnDismiss = false

    var body: some View {
        
        #if os(macOS)
        AVPlayerViewControllerWrapper(player: originalPlayer, onDismiss: {
            dismiss()
        })
        .platformIgnoresSafeArea()
        .onAppear {
            // Respect prior mute state to avoid interrupting external audio
            if !model.isMuted {
                AudioSessionManager.shared.acquireVideoPlayback(owner: fullscreenAudioOwner)
                originalPlayer.isMuted = false
                originalPlayer.volume = 1.0
            } else {
                // Keep muted and do not escalate audio session
                originalPlayer.isMuted = true
                originalPlayer.volume = 0
            }
        }
        .onDisappear {
            AudioSessionManager.shared.releaseVideoPlayback(owner: fullscreenAudioOwner)
            // Restore muted state for feed if needed
            if model.isMuted {
                originalPlayer.isMuted = true
                originalPlayer.volume = 0
            }
        }
        // Enable swipe to dismiss
        #elseif os(iOS)
        VStack(spacing: 0) {
            HStack {
                CatbirdIconButton(
                    systemImage: "xmark",
                    label: "Close Video",
                    size: .md,
                    style: .glass
                ) {
                    self.dismiss()
                }
                Spacer()
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.xs)

            AVPlayerViewControllerWrapper(player: originalPlayer, model: model)
                .ignoresSafeArea(edges: .bottom)
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .accessibilityAction(.escape) { dismiss() }
        .statusBar(hidden: true)
        .onAppear {
            // Opening a video full screen is a request to watch it, so it plays with sound.
            // The feed's muted state comes back on dismiss.
            remutesOnDismiss = model.isMuted
            playWithSound()
        }
        .onDisappear {
            if remutesOnDismiss {
                if VideoCoordinator.shared.isPictureInPictureActive(model.id) {
                    VideoCoordinator.shared.setRemutesWhenPictureInPictureStops(true, for: model.id)
                } else {
                    VideoCoordinator.shared.setUnmuted(model.id, unmuted: false)
                }
            }
        }
        .interactiveDismissDisabled(false)
        #endif
    }

    #if os(iOS)
    private func playWithSound() {
        let coordinator = VideoCoordinator.shared
        guard coordinator.isRegistered(model.id) else {
            originalPlayer.isMuted = false
            originalPlayer.volume = 1.0
            originalPlayer.play()
            return
        }
        coordinator.setUnmuted(model.id, unmuted: true)
        if originalPlayer.timeControlStatus == .paused {
            coordinator.forcePlayVideo(model.id)
        }
    }
    #endif
}

#if os(iOS)
struct AVPlayerViewControllerWrapper: UIViewControllerRepresentable {
    let player: AVPlayer
    let model: VideoModel
    
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = context.coordinator
        
        // Configure for fullscreen experience
        controller.showsPlaybackControls = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.updatesNowPlayingInfoCenter = true
        controller.allowsPictureInPicturePlayback = true
        
        // Start observing system-driven volume/mute changes
        context.coordinator.startObserving(player: player)
        return controller
    }
    
    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        // Nothing to update
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.teardownForDismiss()
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        let parent: AVPlayerViewControllerWrapper
        private var isAdjustingProgrammatically = false
        private var isMutedObservation: NSKeyValueObservation?
        private var outputVolumeObservation: NSKeyValueObservation?
        private var playbackObservation: NSKeyValueObservation?
        private let fullscreenAudioOwner = UUID()
        private var ownsFullscreenAudio = false
        private var loopObservation: NSObjectProtocol?
        private var isPictureInPictureActive = false
        private let pictureInPictureAudioOwner = UUID()
        private var deferredFullScreenTeardown = false

        init(_ parent: AVPlayerViewControllerWrapper) {
            self.parent = parent
        }

        deinit {
            stopObserving()
            AudioSessionManager.shared.releaseVideoPlayback(owner: pictureInPictureAudioOwner)
        }

        func startObserving(player: AVPlayer) {
            playbackObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateFullscreenAudioOwnership() }
            }
            // Observe player.isMuted changes (e.g., if system UI toggles it)
            isMutedObservation = player.observe(\.isMuted, options: [.new]
            ) { [weak self] player, _ in
                guard let self = self else { return }
                // Bridge to MainActor; KVO can arrive on a non-main queue. The change's value
                // is stale by the time this runs, so the handler reads the player's current
                // state; acting on stale values ping-ponged mute and unmute indefinitely.
                Task { @MainActor in
                    self.handleMuteStateChange(player: player)
                }
            }

            // Observe system output volume; if user raises volume while we muted, treat as intent to unmute
            let session = AVAudioSession.sharedInstance()
            outputVolumeObservation = session.observe(\.outputVolume, options: [.new]
            ) { [weak self] _, change in
                guard let self = self, let vol = change.newValue else { return }
                // Only react when user increases volume to audible level and we are muted
                Task { @MainActor in
                    if vol > 0.01 && (self.parent.model.isMuted || self.parent.player.isMuted) {
                        self.userRequestedUnmute()
                    }
                }
            }

            // Loop on item end. PlayerLayerView's observer is torn down when the
            // feed view dismantles, so without this fullscreen videos freeze on
            // the last frame instead of looping.
            if let item = player.currentItem {
                player.actionAtItemEnd = .none
                loopObservation = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { [weak player] _ in
                    guard let player = player else { return }
                    player.seek(
                        to: .zero,
                        toleranceBefore: .positiveInfinity,
                        toleranceAfter: .positiveInfinity
                    )
                    player.play()
                }
            }
        }

        func stopObserving() {
            playbackObservation?.invalidate()
            playbackObservation = nil
            ownsFullscreenAudio = false
            AudioSessionManager.shared.releaseVideoPlayback(owner: fullscreenAudioOwner)
            isMutedObservation?.invalidate()
            isMutedObservation = nil
            outputVolumeObservation?.invalidate()
            outputVolumeObservation = nil
            if let observation = loopObservation {
                NotificationCenter.default.removeObserver(observation)
                loopObservation = nil
            }
        }

        @MainActor private func handleMuteStateChange(player: AVPlayer) {
            // Avoid recursion if we are the ones changing it
            if isAdjustingProgrammatically { return }
            defer { updateFullscreenAudioOwnership() }
            let isMuted = player.isMuted
            // Already in step with the model: this change came from the coordinator itself.
            guard isMuted != parent.model.isMuted else { return }

            if isMuted == false {
                userRequestedUnmute()
            } else {
                // User muted via system UI; reflect in coordinator model
                VideoCoordinator.shared.setUnmuted(parent.model.id, unmuted: false)
            }
        }

        @MainActor private func userRequestedUnmute() {
            guard !isAdjustingProgrammatically else { return }
            isAdjustingProgrammatically = true
            defer { isAdjustingProgrammatically = false }
            // Route through VideoCoordinator so audio session and model state are handled uniformly
            VideoCoordinator.shared.setUnmuted(parent.model.id, unmuted: true)
            updateFullscreenAudioOwnership()
        }

        @MainActor private func updateFullscreenAudioOwnership() {
            guard playbackObservation != nil else { return }
            let needsAudio = !parent.player.isMuted && parent.player.timeControlStatus != .paused
            guard needsAudio != ownsFullscreenAudio else { return }
            ownsFullscreenAudio = needsAudio
            if needsAudio {
                AudioSessionManager.shared.acquireVideoPlayback(owner: fullscreenAudioOwner)
            } else {
                AudioSessionManager.shared.releaseVideoPlayback(owner: fullscreenAudioOwner)
            }
        }

        // MARK: - Picture in Picture

        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            // AVKit needs activation before this callback returns. Use the same
            // queue/recording priority as every other managed playback surface.
            do {
                try AudioSessionManager.shared.acquireImmediatePlayback(owner: pictureInPictureAudioOwner)
            } catch AudioSessionManager.PlaybackActivationError.recordingInProgress {
                // Keep a deferred owner if AVKit proceeds. Recording retains
                // its category, and stopping/failing PiP retires this request.
                AudioSessionManager.shared.acquireVideoPlayback(owner: pictureInPictureAudioOwner)
            } catch {
                // AVKit reports transition failure through its delegate. This
                // Void callback cannot cancel PiP, so still retain its lifecycle.
            }
            isPictureInPictureActive = true

            MainActor.assumeIsolated {
                // Retain the controller and this delegate so the PiP session
                // survives the fullscreen cover (and this representable)
                // being dismantled.
                VideoCoordinator.shared.pictureInPictureWillStart(
                    for: self.parent.model.id, retaining: [playerViewController, self])
            }
        }

        func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            pictureInPictureEnded()
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            failedToStartPictureInPictureWithError error: any Error
        ) {
            pictureInPictureEnded()
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            // The inline feed player shares this AVPlayer, so there is no
            // separate UI to re-present.
            completionHandler(true)
        }

        private func pictureInPictureEnded() {
            guard isPictureInPictureActive else { return }
            isPictureInPictureActive = false
            if deferredFullScreenTeardown {
                deferredFullScreenTeardown = false
                stopObserving()
            }
            MainActor.assumeIsolated {
                VideoCoordinator.shared.pictureInPictureDidStop(for: self.parent.model.id)
                AudioSessionManager.shared.releaseVideoPlayback(owner: pictureInPictureAudioOwner)
            }
        }

        /// Called when the full-screen cover goes away (Close button, swipe down or escape).
        func teardownForDismiss() {
            if isPictureInPictureActive {
                // PiP keeps using this player and its observers (looping,
                // mute sync); defer teardown until the session stops.
                deferredFullScreenTeardown = true
            } else {
                stopObserving()
            }
        }
    }
}
#elseif os(macOS)
struct AVPlayerViewControllerWrapper: NSViewRepresentable {
    let player: AVPlayer
    let onDismiss: () -> Void
    
    func makeNSView(context: Context) -> MacOSVideoPlayerView {
        let playerView = MacOSVideoPlayerView()
        playerView.setupPlayer(player, onDismiss: onDismiss)
        return playerView
    }
    
    func updateNSView(_ nsView: MacOSVideoPlayerView, context: Context) {
        // Nothing to update
    }
}

final class MacOSVideoPlayerView: NSView {
    private var playerLayer: AVPlayerLayer!
    private var player: AVPlayer?
    private var onDismiss: (() -> Void)?
    private var controlsContainer: NSView!
    private var playPauseButton: NSButton!
    private var progressSlider: NSSlider!
    private var timeLabel: NSTextField!
    private var fullscreenButton: NSButton!
    private var closeButton: NSButton!
    private var controlsVisible = true
    private var hideControlsTimer: Timer?
    private var timeObserver: Any?
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupView()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }
    
    private func setupView() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        
        // Create player layer
        playerLayer = AVPlayerLayer()
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
        
        setupControls()
        setupTrackingArea()
    }
    
    private func setupControls() {
        controlsContainer = NSView()
        controlsContainer.wantsLayer = true
        controlsContainer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        controlsContainer.layer?.cornerRadius = 8
        addSubview(controlsContainer)
        
        // Close button
        closeButton = NSButton()
        closeButton.title = "✕"
        closeButton.bezelStyle = .circular
        closeButton.target = self
        closeButton.action = #selector(closeButtonTapped)
        closeButton.setAccessibilityLabel(String(localized: "Close Video", comment: "Accessibility label for button to close fullscreen video player"))
        addSubview(closeButton)
        
        // Play/Pause button
        playPauseButton = NSButton()
        playPauseButton.title = "▶"
        playPauseButton.bezelStyle = .circular
        playPauseButton.target = self
        playPauseButton.action = #selector(playPauseButtonTapped)
        playPauseButton.setAccessibilityLabel(String(localized: "Play", comment: "Accessibility label for button to play video"))
        controlsContainer.addSubview(playPauseButton)
        
        // Progress slider
        progressSlider = NSSlider()
        progressSlider.minValue = 0
        progressSlider.maxValue = 1
        progressSlider.target = self
        progressSlider.action = #selector(progressSliderChanged)
        progressSlider.setAccessibilityLabel(String(localized: "Video progress", comment: "Accessibility label for video playback progress slider"))
        controlsContainer.addSubview(progressSlider)
        
        // Time label
        let zeroTime = formatTime(0)
        timeLabel = NSTextField()
        timeLabel.stringValue = "\(zeroTime) / \(zeroTime)"
        timeLabel.isEditable = false
        timeLabel.isBezeled = false
        timeLabel.backgroundColor = NSColor.clear
        timeLabel.textColor = NSColor.white
        controlsContainer.addSubview(timeLabel)
        
        // Fullscreen button
        fullscreenButton = NSButton()
        fullscreenButton.title = "⛶"
        fullscreenButton.bezelStyle = .circular
        fullscreenButton.target = self
        fullscreenButton.action = #selector(fullscreenButtonTapped)
        fullscreenButton.setAccessibilityLabel(String(localized: "Toggle Full Screen", comment: "Accessibility label for button to toggle full screen video"))
        controlsContainer.addSubview(fullscreenButton)
    }
    
    private func setupTrackingArea() {
        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
    }
    
    override func layout() {
        super.layout()
        
        playerLayer.frame = bounds
        
        // Layout controls
        let controlsHeight: CGFloat = 60
        let controlsY = bounds.height - controlsHeight - 20
        controlsContainer.frame = NSRect(x: 20, y: controlsY, width: bounds.width - 40, height: controlsHeight)
        
        // Close button (top-right)
        closeButton.frame = NSRect(x: bounds.width - 50, y: bounds.height - 50, width: 30, height: 30)
        
        // Controls layout within container
        let buttonSize: CGFloat = 30
        let padding: CGFloat = 10
        
        playPauseButton.frame = NSRect(x: padding, y: 15, width: buttonSize, height: buttonSize)
        
        fullscreenButton.frame = NSRect(
            x: controlsContainer.bounds.width - buttonSize - padding,
            y: 15,
            width: buttonSize,
            height: buttonSize
        )
        
        timeLabel.frame = NSRect(
            x: fullscreenButton.frame.minX - 120 - padding,
            y: 20,
            width: 120,
            height: 20
        )
        
        progressSlider.frame = NSRect(
            x: playPauseButton.frame.maxX + padding,
            y: 20,
            width: timeLabel.frame.minX - playPauseButton.frame.maxX - 2 * padding,
            height: 20
        )
    }
    
    func setupPlayer(_ player: AVPlayer, onDismiss: @escaping () -> Void) {
        self.player = player
        self.onDismiss = onDismiss
        playerLayer.player = player
        
        // Add time observer
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            self?.updateProgress()
        }
        
        // Update play/pause button based on player state
        updatePlayPauseButton()
        
        // Auto-hide controls after 3 seconds
        resetControlsTimer()
    }
    
    @objc private func closeButtonTapped() {
        onDismiss?()
    }
    
    @objc private func playPauseButtonTapped() {
        guard let player = player else { return }
        
        if player.rate > 0 {
            player.pause()
        } else {
            player.play()
        }
        updatePlayPauseButton()
        resetControlsTimer()
    }
    
    @objc private func progressSliderChanged() {
        guard let player = player,
              let duration = player.currentItem?.duration,
              duration.isValid && !duration.isIndefinite else { return }
        
        let targetTime = CMTime(seconds: progressSlider.doubleValue * duration.seconds, preferredTimescale: duration.timescale)
        player.seek(to: targetTime)
        resetControlsTimer()
    }
    
    @objc private func fullscreenButtonTapped() {
        // Toggle fullscreen using NSWindow
        if let window = window {
            window.toggleFullScreen(nil)
        }
        resetControlsTimer()
    }
    
    private func updatePlayPauseButton() {
        guard let player = player else { return }
        let isPlaying = player.rate > 0
        playPauseButton.title = isPlaying ? "⏸" : "▶"
        playPauseButton.setAccessibilityLabel(
            isPlaying
                ? String(localized: "Pause", comment: "Accessibility label for button to pause video")
                : String(localized: "Play", comment: "Accessibility label for button to play video")
        )
    }
    
    private func updateProgress() {
        guard let player = player,
              let currentItem = player.currentItem,
              currentItem.duration.isValid && !currentItem.duration.isIndefinite else {
            let zeroTime = formatTime(0)
            timeLabel.stringValue = "\(zeroTime) / \(zeroTime)"
            progressSlider.doubleValue = 0
            return
        }
        
        let currentTime = player.currentTime()
        let duration = currentItem.duration
        
        let currentSeconds = currentTime.seconds
        let durationSeconds = duration.seconds
        
        progressSlider.doubleValue = currentSeconds / durationSeconds
        
        let currentTimeString = formatTime(currentSeconds)
        let durationString = formatTime(durationSeconds)
        timeLabel.stringValue = "\(currentTimeString) / \(durationString)"
    }
    
    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else {
            return Duration.zero.formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2)))
        }
        let totalSeconds = Int(seconds)
        return Duration.seconds(totalSeconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2)))
    }
    
    override func mouseEntered(with event: NSEvent) {
        showControls()
    }
    
    override func mouseMoved(with event: NSEvent) {
        showControls()
        resetControlsTimer()
    }
    
    override func mouseExited(with event: NSEvent) {
        hideControlsAfterDelay()
    }
    
    private func showControls() {
        guard !controlsVisible else { return }
        
        controlsVisible = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            controlsContainer.animator().alphaValue = 1.0
            closeButton.animator().alphaValue = 1.0
        }
    }
    
    private func hideControls() {
        guard controlsVisible else { return }
        
        controlsVisible = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            controlsContainer.animator().alphaValue = 0.0
            closeButton.animator().alphaValue = 0.0
        }
    }
    
    private func hideControlsAfterDelay() {
        resetControlsTimer()
    }
    
    private func resetControlsTimer() {
        hideControlsTimer?.invalidate()
        hideControlsTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            self?.hideControls()
        }
    }
    
    deinit {
        hideControlsTimer?.invalidate()
        if let timeObserver = timeObserver {
            player?.removeTimeObserver(timeObserver)
        }
    }
}
#endif
