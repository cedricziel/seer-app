import AVFoundation

/// Shares the audio session between players and releases it with the last one,
/// so that other apps can resume their audio.
@MainActor
public final class PlaybackAudioSession {
    public static let shared = PlaybackAudioSession { setSystemSession(active: $0) }

    private var players: Set<ObjectIdentifier> = []
    private let setActive: (Bool) -> Void

    init(setActive: @escaping (Bool) -> Void) {
        self.setActive = setActive
    }

    public func activate(for player: AnyObject) {
        players.insert(ObjectIdentifier(player))
        setActive(true)
    }

    /// A player in Picture in Picture has not been deactivated, so it keeps the session.
    public func deactivate(for player: AnyObject) {
        guard players.remove(ObjectIdentifier(player)) != nil, players.isEmpty else { return }
        setActive(false)
    }

    private static func setSystemSession(active: Bool) {
        #if os(iOS) || os(tvOS)
            do {
                let session = AVAudioSession.sharedInstance()
                if active {
                    try session.setCategory(.playback, mode: .moviePlayback)
                    try session.setActive(true)
                } else {
                    try session.setActive(false, options: .notifyOthersOnDeactivation)
                }
            } catch {
                // Playback still works in the foreground without the session change.
            }
        #endif
    }
}
