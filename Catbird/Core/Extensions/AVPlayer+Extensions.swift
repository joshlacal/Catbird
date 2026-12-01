//
//  AVPlayer+Extensions.swift
//  Catbird
//
//  Created for the Catbird project on 2/26/25.
//

import AVFoundation
import AVKit
#if os(iOS)
import UIKit
#endif

extension AVPlayer {
    /// Plays video while preserving the caller's mute/audio-session state.
    /// Mute is the caller's responsibility — `VideoCoordinator` and `setUnmuted`
    /// own that decision. Forcing mute here breaks the in-feed unmute on loop.
    func safePlay() {
        if preventsDisplaySleepDuringVideoPlayback { preventsDisplaySleepDuringVideoPlayback = false }
        // Respect existing buffering strategy configured by the coordinator
        if self.rate == 0 {
            if self.automaticallyWaitsToMinimizeStalling {
                // For engaged playback, allow the player to buffer to reduce stutter
                self.play()
            } else if self.currentItem?.status == .readyToPlay {
                // For feed preview where we favor responsiveness, start immediately
                self.playImmediately(atRate: 1.0)
            } else {
                self.play()
            }
        }
    }
    
    
    
    
    
    
    /// Configure player/item for lightweight, muted preview in a scrolling feed
    /// Reduces decode/network pressure while keeping autoplay smooth
    func configureForFeedPreview(preferredMaximumResolution: CGSize? = nil) {
        guard let item = currentItem else { return }
        
        // Keep muted in preview to avoid audio session churn
        if !isMuted { isMuted = true }
        if volume != 0 { volume = 0 }
        
        // A cold HLS stream can stall at 0:00 if play is requested before its first segment arrives.
        // Let AVPlayer start once it has data, while retaining the small preview buffer below.
        let waitsForHLS = (item.asset as? AVURLAsset)?.url.pathExtension.lowercased() == "m3u8"
        if automaticallyWaitsToMinimizeStalling != waitsForHLS {
            automaticallyWaitsToMinimizeStalling = waitsForHLS
        }
        if item.preferredForwardBufferDuration != 2.0 { item.preferredForwardBufferDuration = 2.0 }
        
        // Cap quality for small, in-feed rendering to reduce CPU/GPU work
        // ~1.2 Mbps is usually plenty for thumbnail-sized playback
        if item.preferredPeakBitRate != 1_200_000 { item.preferredPeakBitRate = 1_200_000 }
        
        // Cap resolution when available (keeps decoder load down for feed tiles)
        #if os(iOS)
        if #available(iOS 15.0, *) {
            let resolution = preferredMaximumResolution ?? CGSize(width: 960, height: 540)
            if item.preferredMaximumResolution != resolution { item.preferredMaximumResolution = resolution }
        }
        #endif
        
        // When paused or offscreen, disallow network for live streams
        if item.canUseNetworkResourcesForLiveStreamingWhilePaused {
            item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        }
    }
    
    /// Configure player/item for an engaged experience (e.g., top visible, fullscreen, or unmuted)
    /// Restores buffer/quality so the system can pick higher variants when appropriate
    func configureForEngagedPlayback(isUnmuted: Bool) {
        guard let item = currentItem else { return }
        
        // Restore stalling minimization for smoother long-form playback
        if !automaticallyWaitsToMinimizeStalling { automaticallyWaitsToMinimizeStalling = true }
        if item.preferredForwardBufferDuration != 5.0 { item.preferredForwardBufferDuration = 5.0 }
        
        // Let ABR choose the optimal variant; 0 clears manual cap
        if item.preferredPeakBitRate != 0 { item.preferredPeakBitRate = 0 }
        
        #if os(iOS)
        if #available(iOS 15.0, *) {
            // .zero removes the cap and allows full resolution
            if item.preferredMaximumResolution != .zero { item.preferredMaximumResolution = .zero }
        }
        #endif
        
        // When actively watched, allow network while paused (e.g., fast resume)
        if !item.canUseNetworkResourcesForLiveStreamingWhilePaused {
            item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        }
        
        // Respect requested audio state
        if isUnmuted {
            if isMuted { isMuted = false }
            if volume == 0 { volume = 1.0 }
        } else {
            if !isMuted { isMuted = true }
            if volume != 0 { volume = 0 }
        }
    }
}
