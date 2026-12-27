import AVFoundation
import UIKit

/// Playback time drives Core Animation directly. No frame timer or SwiftUI state updates per caption.
@MainActor
final class CommentOverlay: UIView {
    private let clock: AVSynchronizedLayer
    private let page: VideoPage
    private var policy: CommentPolicy
    private var avoidance: FaceAvoidance?
    private var holes: [CGRect] = []
    private let cutout = CAShapeLayer()
    private var segments = [Int: [Danmaku]]()
    private var requests = [Int: Task<Void, Never>]()
    private var deadlines = [Int: ContinuousClock.Instant]()
    private var previousTime = -1.0
    private var position = 0
    private var segmentIndex = 0
    private var lanes = CommentLanes()
    private var live = [(end: Double, layer: CALayer, work: Task<Void, Never>)]()
    private var reportedScale = false
    private var pixelScale: CGFloat {
        guard let screen = window?.screen else { return max(1, traitCollection.displayScale) }
        let native = screen.nativeBounds.width / max(screen.bounds.width, 1)
        return min(2, max(1, native, screen.scale))
    }
    private(set) var recent = [Danmaku]()
    weak var probe: TVPlaybackProbe?
    var notify: ((String) -> Void)?

    init(item: AVPlayerItem, page: VideoPage, policy: CommentPolicy) {
        self.page = page
        self.policy = policy
        clock = AVSynchronizedLayer(playerItem: item)
        super.init(frame: .zero)
        clipsToBounds = true
        isUserInteractionEnabled = false
        layer.addSublayer(clock)
        cutout.fillRule = .evenOdd
        if policy.enabled && policy.avoidFaces { enableAvoidance(item) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if clock.frame != bounds {
            clock.frame = bounds
            reset()
        }
    }

    private func enableAvoidance(_ item: AVPlayerItem) {
        avoidance = FaceAvoidance(item: item)
        avoidance?.unavailable = { [weak self] in self?.notify?("当前设备暂时无法启用人脸防挡") }
    }

    func stop() {
        requests.values.forEach { $0.cancel() }
        requests.removeAll()
        reset()
        avoidance?.stop()
        avoidance = nil
        clock.playerItem = nil
        removeFromSuperview()
    }

    func apply(_ newPolicy: CommentPolicy) {
        guard newPolicy != policy else { return }
        policy = newPolicy
        if policy.enabled && policy.avoidFaces, let item = clock.playerItem {
            if avoidance == nil { enableAvoidance(item) }
        } else {
            avoidance?.stop()
            avoidance = nil
            maskFaces([])
        }
        requests.values.forEach { $0.cancel() }
        requests.removeAll()
        deadlines.removeAll()
        segments.removeAll()
        reset()
        if policy.enabled { tick(clock.playerItem?.currentTime().seconds ?? 0) }
    }

    func refresh() {
        guard policy.enabled else { notify?("弹幕已关闭"); return }
        let second = clock.playerItem?.currentTime().seconds ?? 0
        guard second.isFinite && second >= 0 else { return }
        let index = Int(second / 360) + 1
        if requests[index] != nil { notify?("正在加载弹幕"); return }
        request(index, refresh: true, announce: true)
    }

    private func request(_ index: Int, refresh: Bool, announce: Bool = false) {
        guard requests[index] == nil else { return }
        let settings = policy
        let cid = page.cid
        requests[index] = Task { [weak self] in
            do {
                let raw = try await DanmakuService.shared.segment(cid: cid, index: index, refresh: refresh)
                let worker = Task.detached(priority: .userInitiated) { settings.filtered(raw) }
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard let self, !Task.isCancelled else { return }
                requests[index] = nil
                deadlines[index] = .now.advanced(by: .seconds(90))
                let initialLoad = segments[index] == nil
                segments[index] = result
                if index == segmentIndex {
                    // Reconstruct the visible window on first load or a manual refresh, including while paused.
                    // A background refresh must not interrupt captions that are already moving.
                    if initialLoad || announce {
                        reset()
                        tick(clock.playerItem?.currentTime().seconds ?? 0)
                    } else if previousTime >= 0 {
                        position = result.firstIndex { $0.time > self.previousTime + 0.25 } ?? result.count
                    }
                    if announce { notify?("弹幕已刷新 · 当前分段共 " + String(result.count) + " 条") }
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                requests[index] = nil
                deadlines[index] = .now.advanced(by: .seconds(30))
                if index == segmentIndex { notify?(error.localizedDescription) }
            }
        }
    }

    private func reset() {
        for entry in live {
            entry.work.cancel()
            entry.layer.removeFromSuperlayer()
        }
        live.removeAll(keepingCapacity: true)
        lanes = CommentLanes()
        previousTime = -1
        position = 0
        recent.removeAll(keepingCapacity: true)
    }

    // Only the caption surface is masked. Merge overlapping ellipses before applying even-odd fill.
    private func maskFaces(_ rects: [CGRect]) {
        guard holes != rects else { return }
        holes = rects
        guard !rects.isEmpty else { layer.mask = nil; return }
        var regions: [CGRect] = []
        for rect in rects {
            var area = rect
            while let index = regions.firstIndex(where: { $0.intersects(area) }) {
                area = area.union(regions.remove(at: index))
            }
            regions.append(area)
        }
        let path = UIBezierPath(rect: bounds)
        for area in regions { path.append(UIBezierPath(ovalIn: area)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cutout.frame = bounds
        cutout.path = path.cgPath
        layer.mask = cutout
        CATransaction.commit()
    }

    func tick(_ seconds: Double) {
        guard policy.enabled, seconds.isFinite, seconds >= 0, bounds.width > 0 else { return }
        let started = probe == nil ? 0 : CACurrentMediaTime()
        var scheduled = 0
        defer {
            probe?.sample(comments: live.count, scheduled: scheduled,
                          schedulerMS: (CACurrentMediaTime() - started) * 1_000)
        }
        if let avoidance { maskFaces(avoidance.tick(seconds: seconds, in: bounds)) }
        let index = Int(seconds / 360) + 1
        let jump = previousTime >= 0 && (seconds < previousTime - 0.15 || seconds > previousTime + 1.5)
        if jump { reset() }
        if index != segmentIndex {
            segmentIndex = index
            position = 0
            segments = segments.filter { $0.key == index || $0.key == index + 1 }
            deadlines = deadlines.filter { $0.key == index || $0.key == index + 1 }
            for key in Array(requests.keys) where key != index && key != index + 1 {
                requests.removeValue(forKey: key)?.cancel()
            }
        }
        if (deadlines[index] ?? .now) <= .now {
            request(index, refresh: segments[index] != nil)
        }
        if Double(index * 360) - seconds < 15, page.duration > index * 360, deadlines[index + 1] == nil {
            request(index + 1, refresh: false)
        }
        live.removeAll { entry in
            if entry.end > seconds { return false }
            entry.work.cancel()
            entry.layer.removeFromSuperlayer()
            return true
        }
        defer { previousTime = seconds }
        guard let items = segments[index] else { return }
        if previousTime < 0 {
            let window = min(7, 700.0 / Double(policy.speed))
            position = items.firstIndex { $0.time >= seconds - window } ?? items.count
        }
        while position < items.count && items[position].time <= seconds + 0.25 {
            let comment = items[position]
            position += 1
            guard live.count < policy.density else { continue }
            let count = live.count
            display(comment, at: seconds)
            if live.count > count { scheduled += 1 }
        }
    }

    private func display(_ item: Danmaku, at seconds: Double) {
        let scale = bounds.width / 1920
        let unit = CGFloat(policy.size) * scale
        let px = pixelScale
        let rowHeight = ceil(unit * 1.58 * px / 2) * 2 / px
        let area = min(policy.area, policy.protectSubtitles ? 85 : 100)
        let available = bounds.height * CGFloat(area) / 100 - 48 * scale
        let count = max(1, Int(available / rowHeight))
        let multiplier = policy.projectorEnabled ? 1.0 : min(1.16, max(0.76, CGFloat(item.size) / 25))
        let fontSize = (unit * multiplier * px).rounded() / px
        let font = UIFont.systemFont(ofSize: fontSize, weight: policy.bold ? .bold : .medium)
        let string = String(item.text.prefix(80)).replacingOccurrences(of: "\n", with: " ")
        let desired = (string as NSString).size(withAttributes: [.font: font]).width + 16 * scale
        let width = ceil(min(desired, bounds.width * 0.94) * px / 2) * 2 / px
        let style = CommentInk.Line(text: string, points: fontSize, bold: policy.bold, outline: policy.outline,
                                    projection: policy.projectorEnabled, rgb: item.color,
                                    scale: px, width: width, height: rowHeight)
        let moving = (1...3).contains(item.mode) || item.mode == 6
        let speed = bounds.width / 7 * CGFloat(policy.speed) / 100
        let duration = moving ? (bounds.width + width) / speed : 4.0
        guard item.time + duration > seconds,
              let line = lanes.reserve(mode: item.mode, time: item.time, count: count, width: width,
                                       speed: speed, duration: duration) else { return }

        let caption = CALayer()
        caption.contentsScale = px
        caption.contentsGravity = .center
        caption.bounds = CGRect(x: 0, y: 0, width: width, height: rowHeight)
        let y = 35 * scale + (CGFloat(line) + 0.5) * rowHeight
        caption.position = CGPoint(x: (bounds.midX * px).rounded() / px, y: (y * px).rounded() / px)
        if !reportedScale, probe != nil, let screen = window?.screen {
            reportedScale = true
            print("[TVProbe] overlay=\(bounds.size) native=\(screen.nativeBounds.size) rasterScale=\(px) fontPixels=\(fontSize * px) projector=\(policy.projectorEnabled) speed=\(policy.speed) density=\(policy.density)")
        }
        caption.opacity = 0
        let visibility = CABasicAnimation(keyPath: "opacity")
        visibility.fromValue = Float(policy.opacity) / 100
        visibility.toValue = visibility.fromValue
        var animations: [CAAnimation] = [visibility]
        if moving {
            let flight = CABasicAnimation(keyPath: "position.x")
            let start = bounds.width + width / 2
            let end = -width / 2
            flight.fromValue = item.mode == 6 ? end : start
            flight.toValue = item.mode == 6 ? start : end
            animations.append(flight)
        }
        for animation in animations { animation.duration = duration }
        let group = CAAnimationGroup()
        group.animations = animations
        group.beginTime = max(AVCoreAnimationBeginTimeAtZero, item.time)
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: .linear)
        group.isRemovedOnCompletion = false
        clock.addSublayer(caption)
        caption.add(group, forKey: "comment")
        let work = Task { [weak caption] in
            guard let image = await CommentInk.shared.draw(style), !Task.isCancelled,
                  let caption, caption.superlayer != nil else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            caption.contents = image
            CATransaction.commit()
        }
        live.append((item.time + duration, caption, work))
        recent.insert(item, at: 0)
        if recent.count > 12 { recent.removeLast() }
    }
}
