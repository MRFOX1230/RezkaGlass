import Foundation
import AppKit
import MediaPlayer

/// Интеграция с аппаратными медиа-клавишами macOS (F7 ⏮ / F8 ⏯ / F9 ⏭), Пунктом управления и AirPods
/// через нативный `MPRemoteCommandCenter` и `MPNowPlayingInfoCenter`.
@MainActor
public final class MediaKeyController {
    private var isConfigured = false
    private var cachedArtworkURL: URL?
    private var cachedArtwork: MPMediaItemArtwork?

    public var onTogglePlayPause: (() -> Void)?
    public var onPlay: (() -> Void)?
    public var onPause: (() -> Void)?
    public var onPreviousTrack: (() -> Void)?
    public var onNextTrack: (() -> Void)?
    public var onSeekTo: ((Double) -> Void)?

    public init() {}

    public func configure() {
        guard !isConfigured else { return }
        isConfigured = true

        let center = MPRemoteCommandCenter.shared()

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.onTogglePlayPause?()
            }
            return .success
        }

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.onPlay?()
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.onPause?()
            }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.onPreviousTrack?()
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.onNextTrack?()
            }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = posEvent.positionTime
            Task { @MainActor in
                self?.onSeekTo?(target)
            }
            return .success
        }
    }

    public func updateNowPlaying(
        title: String?,
        subtitle: String?,
        artworkURL: URL? = nil,
        artworkImage: NSImage? = nil,
        duration: Double,
        elapsedTime: Double,
        isPlaying: Bool,
        playbackRate: Double,
        hasPrevious: Bool,
        hasNext: Bool
    ) {
        let center = MPRemoteCommandCenter.shared()
        center.previousTrackCommand.isEnabled = hasPrevious || duration > 0
        center.nextTrackCommand.isEnabled = hasNext || duration > 0

        let infoCenter = MPNowPlayingInfoCenter.default()
        guard let title, !title.isEmpty else {
            cachedArtworkURL = nil
            cachedArtwork = nil
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
            return
        }

        if let artworkImage, artworkImage.size.width > 0, artworkImage.size.height > 0 {
            if cachedArtworkURL != artworkURL || cachedArtwork == nil {
                cachedArtworkURL = artworkURL
                cachedArtwork = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in artworkImage }
            }
        } else if artworkURL == nil {
            cachedArtworkURL = nil
            cachedArtwork = nil
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, elapsedTime),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? playbackRate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        if let subtitle, !subtitle.isEmpty {
            info[MPMediaItemPropertyArtist] = subtitle
        }
        if let cachedArtwork {
            info[MPMediaItemPropertyArtwork] = cachedArtwork
        }
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = isPlaying ? .playing : .paused
    }
}
