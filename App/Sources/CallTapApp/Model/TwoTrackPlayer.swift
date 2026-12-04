import AVFoundation
import Foundation

/// The two tracks of a session played in lockstep, with mute and solo per
/// track. Both files were written aligned to the same `t0` and padded to the
/// same length (§3), so starting both players at one device time keeps them in sync.
@MainActor
final class TwoTrackPlayer: ObservableObject {
    enum Track: String, CaseIterable, Hashable, Sendable {
        case remote, mic

        var label: String { self == .remote ? L("Them") : L("Me") }
    }

    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var muted: Set<Track> = []
    @Published private(set) var solo: Track?
    @Published private(set) var loadError: String?

    private var players: [Track: AVAudioPlayer] = [:]
    private var ticker: Timer?

    var available: Set<Track> { Set(players.keys) }

    func load(remote: URL?, mic: URL?) {
        stop()
        players = [:]
        loadError = nil
        for (track, url) in [(Track.remote, remote), (.mic, mic)] {
            guard let url else { continue }
            do {
                let player = try AVAudioPlayer(contentsOf: url)
                player.prepareToPlay()
                players[track] = player
            } catch {
                loadError = error.localizedDescription
            }
        }
        duration = players.values.map(\.duration).max() ?? 0
        currentTime = 0
        muted = []
        solo = nil
        applyVolumes()
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard let any = players.values.first else { return }
        if currentTime >= duration - 0.05 { seek(to: 0) }
        let start = any.deviceCurrentTime + 0.05
        for player in players.values where player.currentTime < player.duration {
            player.play(atTime: start)
        }
        isPlaying = true
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func pause() {
        players.values.forEach { $0.pause() }
        isPlaying = false
        ticker?.invalidate()
        ticker = nil
        tick()
    }

    func stop() {
        pause()
        seek(to: 0)
    }

    func seek(to time: TimeInterval) {
        let wasPlaying = isPlaying
        if wasPlaying { players.values.forEach { $0.pause() } }
        let clamped = min(max(0, time), duration)
        players.values.forEach { $0.currentTime = min(clamped, $0.duration) }
        currentTime = clamped
        if wasPlaying {
            isPlaying = false
            ticker?.invalidate()
            play()
        }
    }

    func toggleMute(_ track: Track) {
        if muted.contains(track) { muted.remove(track) } else { muted.insert(track) }
        applyVolumes()
    }

    func toggleSolo(_ track: Track) {
        solo = solo == track ? nil : track
        applyVolumes()
    }

    /// Solo wins over mute, like a mixing desk.
    nonisolated static func isAudible(_ track: Track, muted: Set<Track>, solo: Track?) -> Bool {
        if let solo { return solo == track }
        return !muted.contains(track)
    }

    private func applyVolumes() {
        for (track, player) in players {
            player.volume = Self.isAudible(track, muted: muted, solo: solo) ? 1 : 0
        }
    }

    private func tick() {
        currentTime = players.values.map(\.currentTime).max() ?? 0
        if isPlaying, !players.values.contains(where: \.isPlaying) {
            isPlaying = false
            ticker?.invalidate()
            ticker = nil
            currentTime = duration
        }
    }
}
