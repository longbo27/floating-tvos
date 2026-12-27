import AVFoundation
import Combine
import Foundation

/// Live playback has its own clock and retry policy. The on-demand player and history stay untouched.
@MainActor
final class LiveSession: ObservableObject {
    enum Phase: Equatable {
        case connecting, switching, playing, paused, offline, failed(String)
        var active: Bool { self == .playing || self == .paused }
        var waiting: Bool { self == .connecting || self == .switching }
    }

    @Published private(set) var room: LiveRoom
    @Published private(set) var phase: Phase = .connecting
    @Published private(set) var quality = ""
    let player = AVPlayer()
    private var connection: Task<Void, Never>?
    private var paused = false

    init(room: LiveRoom) {
        self.room = room
        player.actionAtItemEnd = .pause
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        #if DEBUG
        if isDemo { phase = room.isLive ? .playing : .offline }
        #endif
    }

    var isDemo: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-LiveFixture")
        #else
        return false
        #endif
    }

    func start() {
        stop()
        if isDemo {
            phase = room.isLive ? .playing : .offline
            quality = "界面演示"
            return
        }
        phase = .connecting
        quality = ""
        connection = Task { [weak self] in
            guard let self else { return }
            // A signed playlist can expire. Resolve once more after exhausting its backups.
            for cycle in 0...1 {
                do {
                    do {
                        let detail = try await LiveService.shared.room(id: self.room.id)
                        try Task.checkCancellation()
                        self.room = detail
                        guard detail.isLive else { self.phase = .offline; return }
                    } catch LiveServiceError.connection {
                        // Directory cards and direct entry already carry the canonical room number.
                        // The stream endpoint independently checks the room and its access flags.
                    }
                    try Task.checkCancellation()
                    let stream = try await LiveService.shared.source(id: self.room.id)
                    try Task.checkCancellation()
                    self.quality = stream.quality
                    for url in stream.urls.prefix(4) {
                        try Task.checkCancellation()
                        try await self.playUntilInterrupted(url)
                        try Task.checkCancellation()
                        self.resetItem()
                        self.phase = .switching
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.resetItem()
                    if let reason = error as? LiveServiceError, reason == .offline {
                        self.phase = .offline
                        return
                    }
                    if cycle == 1 || (error as? LiveServiceError) != .connection {
                        self.phase = .failed(error.localizedDescription)
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                if cycle == 0 {
                    self.phase = .switching
                    do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
                }
            }
            self.phase = .failed("直播线路暂时无法连接，请稍后重试。")
        }
    }

    private func playUntilInterrupted(_ url: URL) async throws {
        // AVPlayer owns the HLS playlist, clock, decoder and display. No account cookies on the CDN.
        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 5
        player.replaceCurrentItem(with: item)
        player.play()
        var lastPosition: Double?
        var lastProgress = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(500))
            try Task.checkCancellation()
            guard player.currentItem === item else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if paused {
                lastProgress = now
                continue
            }
            guard item.status != .failed else { return }
            let position = item.currentTime().seconds
            if player.timeControlStatus == .playing, item.presentationSize.width > 0,
               position.isFinite, position != lastPosition {
                lastPosition = position
                lastProgress = now
                if phase != .playing { phase = .playing }
            }
            if now - lastProgress > (lastPosition == nil ? 10 : 8) { return }
        }
    }

    func togglePause() {
        guard phase.active else { return }
        paused.toggle()
        if paused {
            player.pause()
            phase = .paused
        } else if isDemo {
            phase = .playing
        } else {
            player.play()
            phase = .connecting
        }
    }

    func jumpToLive() {
        guard !isDemo else { paused = false; phase = .playing; return }
        guard let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue,
              range.end.isNumeric, range.duration.seconds > 1 else { start(); return }
        paused = false
        phase = .connecting
        let target = CMTimeSubtract(range.end, CMTime(seconds: 1, preferredTimescale: 600))
        player.seek(to: target)
        player.play()
    }

    private func resetItem() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        paused = false
    }

    func stop() {
        connection?.cancel()
        connection = nil
        resetItem()
    }
}
