import SwiftUI
import AVFoundation
import LilloCore

@MainActor struct NativePlaybackHandle {
    var duration: Double
    var play: () -> Bool
    var pause: () -> Void
    var seek: (Double) -> Void
    var position: () -> Double
    var playing: () -> Bool
}

@MainActor final class NativeHistoryPlayback: ObservableObject {
    static let shared = NativeHistoryPlayback()
    @Published private(set) var activeID: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var error: String?
    private let makePlayer: (URL) throws -> NativePlaybackHandle
    private var handle: NativePlaybackHandle?
    private var ticker: Task<Void, Never>?
    init(makePlayer: @escaping (URL) throws -> NativePlaybackHandle = { url in
        let player = try AVAudioPlayer(contentsOf: url)
        return NativePlaybackHandle(duration: player.duration, play: { player.play() },
            pause: { player.pause() }, seek: { player.currentTime = $0 },
            position: { player.currentTime }, playing: { player.isPlaying })
    }) { self.makePlayer = makePlayer }
    func toggle(id: String, url: URL) {
        if activeID != id || handle == nil {
            stop(); error = nil
            do { handle = try makePlayer(url); duration = max(0, handle?.duration ?? 0); activeID = id }
            catch { activeID = id; self.error = "Recording could not be opened. \(error.localizedDescription)"; return }
        }
        guard let handle else { return }
        if isPlaying { handle.pause(); isPlaying = false; ticker?.cancel(); ticker = nil; return }
        if position >= duration { handle.seek(0); position = 0 }
        isPlaying = handle.play()
        if !isPlaying { error = "Recording could not be played."; return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, let handle = self.handle else { return }
                self.position = handle.position()
                if !handle.playing() { self.position = self.duration; self.isPlaying = false; return }
            }
        }
    }
    func seek(_ value: Double) {
        guard value.isFinite else { return }
        position = min(duration, max(0, value)); handle?.seek(position)
    }
    func stop() {
        ticker?.cancel(); ticker = nil; handle?.pause(); handle = nil
        activeID = nil; isPlaying = false; position = 0; duration = 0
    }
}

struct NativeHistoryAudio: View {
    let id: String
    let audio: URL
    @ObservedObject private var playback = NativeHistoryPlayback.shared
    private var active: Bool { playback.activeID == id }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button { playback.toggle(id: id, url: audio) } label: {
                    Image(systemName: active && playback.isPlaying ? "pause.fill" : "play.fill").frame(width: 20, height: 20)
                }.buttonStyle(NativePlainButtonStyle()).accessibilityLabel(active && playback.isPlaying ? "Pause recording" : "Play recording")
                if active {
                    NativeSlider(value: Binding(get: { playback.position }, set: { playback.seek($0) }), in: 0...max(1, playback.duration))
                        .accessibilityLabel("Recording position")
                    Text("\(time(playback.position)) / \(time(playback.duration))").monospacedDigit().font(NativeTypography.caption)
                } else {
                    Text("Play recording").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                    Spacer()
                }
            }
            if active, let error = playback.error { Text(error).font(NativeTypography.caption).foregroundStyle(.orange) }
        }.onDisappear { if active { playback.stop() } }
    }
    private func time(_ seconds: Double) -> String {
        let value = Int(max(0, seconds)); return String(format: "%d:%02d", value / 60, value % 60)
    }
}

struct NativeLegacyHistoryAudio: View {
    let id: Int64
    let directory: URL
    @State private var audio: URL?
    var body: some View {
        Group { if let audio { NativeHistoryAudio(id: "legacy:\(id)", audio: audio) } }
            .task(id: id) { audio = try? await LibraryStore(directory: directory).dictationAudio(id: id) }
    }
}
