import AVFoundation
import Foundation
import UIKit

/// Opt-in console diagnostics. Only numeric playback and scheduling counters leave this class.
@MainActor
final class TVPlaybackProbe {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["FLOATING_TV_CHECK"] == "1"
    private let display = DisplaySampling()
    private var began = false
    private var signaledStalls = 0
    private var item: AVPlayerItem?
    private var timer: Task<Void, Never>?
    private var started = 0.0
    private var previousSample: Double?
    private var scheduler = Metric()
    private var interval = Metric()
    private var fps = Metric()
    private var visible = 0
    private var peakVisible = 0
    private var displayed = 0

    init() {}

    deinit { timer?.cancel() }

    func start(item: AVPlayerItem) {
        stop()
        self.item = item
        started = ProcessInfo.processInfo.systemUptime
        previousSample = nil
        scheduler = Metric()
        interval = Metric()
        fps = Metric()
        visible = 0
        peakVisible = 0
        displayed = 0
        began = false
        signaledStalls = 0
        timer = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.sampleFrameRate()
                ticks += 1
                if ticks.isMultiple(of: 10) { self.report("tick") }
            }
        }
    }

    func beginPlayback() -> String? {
        guard !began, let item, item.presentationSize.width > 0 else { return nil }
        began = true
        display.start()
        let size = item.presentationSize
        return String(format: "%.0f × %.0f", size.width, size.height)
    }

    func stalled() { signaledStalls += 1 }

    /// scheduled is the number newly displayed in this scheduling pass, not a running total.
    func sample(comments: Int, scheduled: Int, schedulerMS: Double) {
        guard item != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let previousSample { interval.record((now - previousSample) * 1000) }
        previousSample = now
        visible = max(0, comments)
        peakVisible = max(peakVisible, visible)
        displayed += max(0, scheduled)
        scheduler.record(schedulerMS)
    }

    func stop() {
        timer?.cancel()
        timer = nil
        report("final")
        display.stop()
        item = nil
    }

    private func sampleFrameRate() {
        // AVPlayer reports zero when paused. Only average positive samples during playback.
        guard let item, item.status == .readyToPlay,
              let value = item.tracks.map(\.currentVideoFrameRate).max(), value > 0 else { return }
        fps.record(Double(value))
    }

    private func report(_ phase: String) {
        guard let item else { return }
        let size = item.presentationSize
        let dimensions = size.width > 0 && size.height > 0
            ? String(format: "%.0fx%.0f", size.width, size.height) : "na"
        let summary = [
            "[TVProbe] \(phase)",
            "elapsedS=\(number(ProcessInfo.processInfo.systemUptime - started))",
            "positionS=\(number(item.currentTime().seconds))",
            "size=\(dimensions)",
            "stallNotifications=\(signaledStalls)",
            "displayCallbacks=\(display.samples) lateCallbacks=\(display.late) displayMaxMS=\(number(display.maxMS))",
            "trackFPSLast=\(number(fps.last))", "trackFPSAvg=\(number(fps.mean))", "fpsSamples=\(fps.count)",
            "visible=\(visible)", "peakVisible=\(peakVisible)", "displayed=\(displayed)",
            "passes=\(scheduler.count)", "schedulerMS=\(number(scheduler.last))",
            "schedulerAvgMS=\(number(scheduler.mean))", "schedulerMaxMS=\(number(scheduler.maximum))",
            "intervalMS=\(number(interval.last))", "intervalAvgMS=\(number(interval.mean))",
            "intervalMaxMS=\(number(interval.maximum))"
        ].joined(separator: " ")

        // Snapshot counters before the asynchronous read, including at teardown or CDN handoff.
        Task { @MainActor in
            let log: AVPlayerItemAccessLog?
            #if compiler(>=6.4)
            if #available(tvOS 27, macOS 27, *) {
                log = await item.accessLog
            } else {
                log = item.accessLog()
            }
            #else
            log = item.accessLog()
            #endif
            let events = log?.events ?? []
            let latest = events.last
            print(summary, "events=\(events.count)",
                  "playedS=\(number(total(events) { $0.durationWatched }))",
                  "stalls=\(number(total(events) { Double($0.numberOfStalls) }, precision: 0))",
                  "dropped=\(number(total(events) { Double($0.numberOfDroppedVideoFrames) }, precision: 0))",
                  "observedMbps=\(number(latest.map { $0.observedBitrate / 1e6 }))",
                  "mediaMbps=\(number(latest.map { $0.averageVideoBitrate / 1e6 }))",
                  "indicatedMbps=\(number(latest.map { $0.indicatedBitrate / 1e6 }))")
            fflush(stdout)
        }
    }
}

// A main-thread cadence proxy, not GPU presentation statistics. Only created for test playback.
@MainActor
private final class DisplaySampling: NSObject {
    private var link: CADisplayLink?
    private var previous = 0.0
    private(set) var samples = 0
    private(set) var late = 0
    private(set) var maxMS = 0.0

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func step(_ link: CADisplayLink) {
        let delta = link.timestamp - previous
        let budget = link.targetTimestamp - link.timestamp
        defer { previous = link.timestamp }
        guard previous > 0, delta > 0, budget > 0 else { return }
        samples += 1
        if delta > budget * 1.5 { late += 1 }
        maxMS = max(maxMS, delta * 1_000)
    }

    func stop() {
        link?.invalidate()
        link = nil
        previous = 0
        samples = 0
        late = 0
        maxMS = 0
    }
}

private struct Metric {
    var count = 0
    var last: Double?
    var maximum: Double?
    var sum = 0.0
    var mean: Double? { count > 0 ? sum / Double(count) : nil }

    mutating func record(_ value: Double) {
        guard value.isFinite, value >= 0 else { return }
        count += 1
        last = value
        maximum = max(maximum ?? value, value)
        sum += value
    }
}

// AVFoundation uses negative values for unavailable fields. Do not report them as zero.
private func total(_ events: [AVPlayerItemAccessLogEvent],
                   _ value: (AVPlayerItemAccessLogEvent) -> Double) -> Double? {
    guard !events.isEmpty else { return nil }
    var result = 0.0
    for event in events {
        let entry = value(event)
        guard entry.isFinite, entry >= 0 else { return nil }
        result += entry
    }
    return result
}

private func number(_ value: Double?, precision: Int = 3) -> String {
    guard let value, value.isFinite, value >= 0 else { return "na" }
    return String(format: "%.*f", precision, value)
}
