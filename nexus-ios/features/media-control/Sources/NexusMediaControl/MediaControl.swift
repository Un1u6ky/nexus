import MediaPlayer

/// The lock screen and Control Center controls while this iPhone plays a computer's sound. iOS lets an app
/// control only its own player, so these buttons go back to the computer as its media keys.
@MainActor
final class LockScreenRemote {
    private var targets: [Any] = []
    var onAction: ((String) -> Void)?

    func show(title: String, source: String) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: source,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
        ]
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
        guard targets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        let pairs: [(MPRemoteCommand, String)] = [
            (center.togglePlayPauseCommand, "play-pause"),
            (center.playCommand, "play-pause"),
            (center.pauseCommand, "play-pause"),
            (center.nextTrackCommand, "next"),
            (center.previousTrackCommand, "previous"),
        ]
        for (command, action) in pairs {
            command.isEnabled = true
            targets.append(command.addTarget { [weak self] _ in
                Task { @MainActor in self?.onAction?(action) }
                return .success
            })
        }
    }

    func hide() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        let center = MPRemoteCommandCenter.shared()
        for command in [center.togglePlayPauseCommand, center.playCommand, center.pauseCommand, center.nextTrackCommand, center.previousTrackCommand] {
            command.removeTarget(nil)
        }
        targets.removeAll()
    }
}
