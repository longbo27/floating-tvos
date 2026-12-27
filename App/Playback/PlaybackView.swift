import SwiftUI
import AVKit
import Combine

struct PlaybackView: View {
    let request: PlaybackRequest
    @EnvironmentObject private var state: AppState
    @StateObject private var session = PlayerSession()
    @State private var attempt = 0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let error = session.errorMessage {
                VStack {
                    StatusPanel(icon: "play.slash", title: "暂时无法播放", message: error) { attempt += 1 }
                    Button("返回") { state.playback = nil }.buttonStyle(PillStyle(compact: true))
                }
                .onExitCommand { state.playback = nil }
            } else if session.ready {
                NativePlayer(session: session).ignoresSafeArea()
            } else {
                VStack(spacing: 25) {
                    ProgressView()
                    Text("正在连接播放线路").font(.system(size: 28))
                    Button("取消") { state.playback = nil }.buttonStyle(PillStyle(compact: true))
                }
                .onExitCommand { state.playback = nil }
            }
        }
        .task(id: attempt) {
            await session.prepare(request, state: state)
            if session.retryAfterBackground && phase == .active && !Task.isCancelled { attempt += 1 }
        }
        .onChange(of: phase) { _, newPhase in
            if TVPlaybackProbe.enabled { print("[TVProbe] playbackScene=\(newPhase)") }
            if newPhase != .active && !session.ready && session.errorMessage == nil {
                session.interrupted = true
            } else if newPhase == .active && session.retryAfterBackground {
                attempt += 1
            }
        }
        .onDisappear { session.stop() }
    }
}

private struct NativePlayer: UIViewControllerRepresentable {
    let session: PlayerSession
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        session.attach(to: controller)
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}

@MainActor
private final class PlayerSession: NSObject, ObservableObject, @preconcurrency AVPlayerViewControllerDelegate {
    @Published var ready = false
    @Published var errorMessage: String?
    private weak var state: AppState?
    private weak var controller: AVPlayerViewController?
    private var player: AVPlayer?
    private var video: Video?
    private var page: VideoPage?
    private var stream: PlayableStream?
    private var status: NSKeyValueObservation?
    private var notifications: [NSObjectProtocol] = []
    private var observer: Any?
    private var overlay: CommentOverlay?
    private var preferences: AnyCancellable?
    private var replaceTask: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var lastSaved = 0
    private var start = 0.0
    private var lastTime = 0.0
    private var ended = false
    private var toast: UILabel?
    private var pipelineID = UUID()
    private var enhancedLabel: String?
    private var tuning: Task<Void, Never>?
    private var health: Task<Void, Never>?
    private let probe = TVPlaybackProbe.enabled ? TVPlaybackProbe() : nil
    var interrupted = false
    private(set) var retryAfterBackground = false

    func prepare(_ request: PlaybackRequest, state: AppState) async {
        self.state = state
        interrupted = false
        retryAfterBackground = false
        if probe != nil { print("[TVProbe] preparing") }
        errorMessage = nil
        ready = false
        do {
            var video = request.video
            var selected = request.page
            if selected == nil {
                let detail = try await Catalog.shared.detail(for: video)
                selected = detail.pages.first
                video = detail.video
            }
            guard let selected else { throw StreamError.unavailable }
            let source = try await StreamService.shared.resolve(bvid: video.bvid, cid: selected.cid)
            try Task.checkCancellation()
            self.video = video
            page = selected
            stream = source
            start = PlaybackPosition.start(requested: Double(request.position), lastPlayed: lastTime)
            let item = makePlayerItem(for: source)
            await stage(item)
            try Task.checkCancellation()
            player = AVPlayer(playerItem: item)
            ready = true
        } catch {
            guard !Task.isCancelled else { return }
            let streamError = error as? StreamError
            if probe != nil { print("[TVProbe] resolutionFailed=\(streamError.map { String(describing: $0) } ?? "other")") }
            retryAfterBackground = interrupted && streamError == .connection
            if !retryAfterBackground { errorMessage = error.localizedDescription }
        }
    }

    private func stage(_ item: AVPlayerItem) async {
        pipelineID = UUID()
        let generation = pipelineID
        enhancedLabel = nil
        guard state?.enhancementEnabled == true else {
            if probe != nil { print("[TVProbe] enhancement=off") }
            return
        }
        do {
            let result = try await VideoEnhancement.prepare(item.asset) { [weak self, weak item] event in
                guard let self, let item, generation == self.pipelineID,
                      item === self.player?.currentItem else { return }
                switch event {
                case .live(let plan):
                    let engine: String
                    switch plan.engine {
                    case .videoToolbox: engine = "AI 超分"
                    case .neuralGPU: engine = "AI 超分 · GPU"
                    case .metalFX: engine = "MetalFX"
                    }
                    let label = "\(engine) · \(plan.height)P → \(plan.outputHeight)P"
                    self.enhancedLabel = label
                    self.show(label)
                    self.updateMenu(CommentPreferences.shared.policy)
                case .bypass(let reason): self.bypass(reason, item: item)
                }
            }
            guard !Task.isCancelled, generation == pipelineID else { return }
            if let result {
                item.videoComposition = result
            } else if probe != nil { print("[TVProbe] enhancement=unavailable") }
        } catch {
            if probe != nil {
                let e = error as NSError
                print("[TVProbe] enhancement=setupFailed type=\(e.domain) code=\(e.code)")
            }
        }
    }

    private func bypass(_ reason: String, item: AVPlayerItem) {
        pipelineID = UUID()
        tuning?.cancel()
        tuning = nil
        health?.cancel()
        health = nil
        enhancedLabel = nil
        if item.videoComposition != nil { item.videoComposition = nil }
        if probe != nil { print("[TVProbe] enhancement=bypass reason=\(reason)") }
        show(reason + " · 原画播放")
        updateMenu(CommentPreferences.shared.policy)
    }

    private func toggleEnhancement() {
        guard let state, let player, let item = player.currentItem else { return }
        state.enhancementEnabled.toggle()
        if !state.enhancementEnabled {
            bypass("AI 超分已关闭", item: item)
            return
        }
        show("AI 超分 · 正在检查片源")
        updateMenu(CommentPreferences.shared.policy)
        tuning?.cancel()
        tuning = Task { [weak self] in
            guard let self else { return }
            await self.stage(item)
            guard !Task.isCancelled, player.currentItem === item else { return }
            if item.videoComposition == nil {
                self.show("当前设备或片源不支持增强 · 原画播放")
            } else {
                self.watchFrameDelivery(item)
            }
        }
    }

    private func watchFrameDelivery(_ item: AVPlayerItem) {
        health?.cancel()
        guard item.videoComposition != nil else { return }
        health = Task { [weak self, weak item] in
            var lastDrop = 0
            var poor = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard let self, let item, self.player?.currentItem === item,
                      item.videoComposition != nil else { return }
                guard self.player?.timeControlStatus == .playing else { continue }
                let log: AVPlayerItemAccessLog?
                #if compiler(>=6.4)
                if #available(tvOS 27, *) { log = await item.accessLog } else { log = item.accessLog() }
                #else
                log = item.accessLog()
                #endif
                guard !Task.isCancelled, self.player?.currentItem === item else { return }
                let drops = log?.events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) } ?? 0
                poor = drops - lastDrop >= 5 ? poor + 1 : 0
                lastDrop = drops
                if poor >= 2 {
                    self.bypass("检测到持续掉帧", item: item)
                    return
                }
            }
        }
    }

    func attach(to controller: AVPlayerViewController) {
        guard let player, let item = player.currentItem else { return }
        self.controller = controller
        controller.delegate = self
        controller.player = player
        controller.loadViewIfNeeded()
        observe(item)
        preferences = CommentPreferences.shared.$policy.dropFirst().sink { [weak self] settings in
            self?.overlay?.apply(settings)
            self?.updateMenu(settings)
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) {
            [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
    }

    private func observe(_ item: AVPlayerItem) {
        guard let page, let video, let stream else { return }
        if let probe {
            print("[TVProbe] stream requested=\(stream.requestedQualityLabel ?? "na") returned=\(stream.qualityLabel) html5=\(!stream.canRetryHTML5)")
            probe.start(item: item)
        }
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = video.title as NSString
        title.extendedLanguageTag = "zh-Hans"
        let author = AVMutableMetadataItem()
        author.identifier = .commonIdentifierArtist
        author.value = [video.author, stream.qualityLabel].filter { !$0.isEmpty }.joined(separator: "  ·  ") as NSString
        author.extendedLanguageTag = "zh-Hans"
        item.externalMetadata = [title, author]
        let policy = CommentPreferences.shared.policy
        if let host = controller?.contentOverlayView {
            let canvas = CommentOverlay(item: item, page: page, policy: policy)
            canvas.probe = probe
            canvas.frame = host.bounds
            canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            canvas.notify = { [weak self] message in self?.show(message) }
            host.addSubview(canvas)
            overlay = canvas
        }
        updateMenu(policy)
        status = item.observe(\.status, options: [.initial, .new]) { [weak self] current, _ in
            Task { @MainActor in
                guard let self, current === self.player?.currentItem else { return }
                switch current.status {
                case .failed: self.failover(current)
                case .readyToPlay:
                    let seconds = PlaybackPosition.start(requested: self.start, lastPlayed: 0,
                                                         duration: current.duration.seconds)
                    if seconds > 0 {
                        self.player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                                          toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 0.3, preferredTimescale: 600))
                    }
                    self.player?.play()
                default: break
                }
            }
        }
        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.player?.currentItem === item else { return }
                    self.ended = true
                    if self.probe != nil { print("[TVProbe] reached-end") }
                    self.save(ended: true)
                    self.state?.playback = nil
                }
            },
            center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.failover(item) }
            },
            center.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.player?.currentItem === item else { return }
                    self.probe?.stalled()
                    self.watchdog(item)
                }
            }
        ]
        watchFrameDelivery(item)
        watchdog(item)
    }

    private func watchdog(_ item: AVPlayerItem) {
        guard player?.currentItem === item else { return }
        timeout?.cancel()
        timeout = Task { [weak self, weak item] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, let item, !Task.isCancelled, self.player?.currentItem === item else { return }
            if item.status != .readyToPlay || self.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                self.failover(item)
            }
        }
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        overlay?.tick(seconds)
        if seconds > 0 && player?.timeControlStatus == .playing {
            if let probe, let size = probe.beginPlayback() {
                show(enhancedLabel ?? ("原画  " + size + "   ·   " + (stream?.qualityLabel ?? "MP4")))
            }
            timeout?.cancel()
            timeout = nil
            lastTime = seconds
            if (lastSaved == 0 && seconds >= 5) || abs(Int(seconds) - lastSaved) >= 10 {
                lastSaved = Int(seconds)
                save()
            }
        }
    }

    private func save(ended: Bool = false) {
        guard !VideoEnhancement.compare, let video, var page, let item = player?.currentItem else { return }
        let duration = item.duration.seconds
        if duration.isFinite && duration > 0 {
            page = VideoPage(cid: page.cid, title: page.title, duration: Int(duration.rounded()))
        }
        let now = player?.currentTime().seconds ?? 0
        let timestamp = now.isFinite && now > 0 ? now : lastTime
        state?.library.record(video, page: page, seconds: timestamp, ended: ended)
    }

    private func failover(_ item: AVPlayerItem) {
        guard let player, player.currentItem === item, let stream, let video, let page, replaceTask == nil else { return }
        player.pause()
        if probe != nil { print("[TVProbe] switching-source") }
        detachItem()
        start = PlaybackPosition.start(requested: start, lastPlayed: lastTime)
        replaceTask = Task { [weak self] in
            defer { self?.replaceTask = nil }
            do {
                let next: PlayableStream
                let retryPlain = item.videoComposition != nil
                if retryPlain {
                    next = stream
                } else if let backup = stream.fallback {
                    next = backup
                } else if stream.canRetryHTML5 {
                    next = try await StreamService.shared.resolve(bvid: video.bvid, cid: page.cid, html5Only: true)
                } else {
                    throw StreamError.connection
                }
                guard let self, !Task.isCancelled else { return }
                self.stream = next
                let replacement = makePlayerItem(for: next)
                if !retryPlain { await self.stage(replacement) }
                guard !Task.isCancelled, self.player === player else { return }
                player.replaceCurrentItem(with: replacement)
                self.observe(replacement)
                self.show(retryPlain ? "增强不可用 · 原画播放" : "已切换播放线路")
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.errorMessage = error.localizedDescription
                self.stop()
            }
        }
    }

    private func detachItem() {
        pipelineID = UUID()
        enhancedLabel = nil
        health?.cancel()
        health = nil
        tuning?.cancel()
        tuning = nil
        probe?.stop()
        timeout?.cancel()
        status?.invalidate()
        status = nil
        notifications.forEach(NotificationCenter.default.removeObserver)
        notifications.removeAll()
        overlay?.stop()
        overlay = nil
    }

    func stop() {
        player?.pause()
        replaceTask?.cancel()
        replaceTask = nil
        preferences = nil
        if !ended { save() }
        detachItem()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        controller?.delegate = nil
        controller?.player = nil
        player = nil
        stream = nil
    }

    func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
        if probe != nil { print("[TVProbe] dismissed") }
        save()
        state?.playback = nil
        return false
    }

    private func show(_ text: String) {
        guard let host = controller?.contentOverlayView else { return }
        toast?.removeFromSuperview()
        let label = UILabel()
        label.text = "   " + text + "   "
        label.textColor = .white
        label.font = .systemFont(ofSize: 26, weight: .semibold)
        label.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        label.layer.cornerRadius = 12
        label.clipsToBounds = true
        label.sizeToFit()
        label.frame.size.height += 26
        label.center = CGPoint(x: host.bounds.midX, y: 110)
        host.addSubview(label)
        toast = label
        UIView.animate(withDuration: 0.25, delay: 2.5, options: []) { label.alpha = 0 } completion: { _ in
            label.removeFromSuperview()
        }
    }

    private func updateMenu(_ policy: CommentPolicy) {
        let toggle = UIAction(title: policy.enabled ? "关闭弹幕" : "开启弹幕",
                              image: UIImage(systemName: policy.enabled ? "text.bubble.fill" : "text.bubble")) { [weak self] _ in
            CommentPreferences.shared.policy.enabled.toggle()
            self?.show(CommentPreferences.shared.policy.enabled ? "弹幕已开启" : "弹幕已关闭")
        }
        let refresh = UIAction(title: "刷新弹幕", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
            self?.overlay?.refresh()
        }
        let settings = UIAction(title: "弹幕设置与过滤", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
            self?.showSettings()
        }
        let recent = UIDeferredMenuElement.uncached { [weak self] finish in
            let comments = self?.overlay?.recent.filter { !$0.sender.isEmpty } ?? []
            let actions = comments.map { item in
                UIAction(title: String(item.text.prefix(30))) { [weak self] _ in
                    CommentPreferences.shared.policy.senders.insert(item.sender)
                    self?.show("已屏蔽这位用户的弹幕")
                }
            }
            if actions.isEmpty { finish([UIAction(title: "暂无弹幕", attributes: .disabled) { _ in }]) }
            else { finish(actions) }
        }
        let block = UIMenu(title: "选择弹幕并屏蔽用户", image: UIImage(systemName: "person.slash"), children: [recent])
        let menu = UIMenu(title: "弹幕", image: UIImage(systemName: "slider.horizontal.3"),
                          children: [refresh, settings, block])
        let auto = state?.enhancementEnabled == true
        let mode = enhancedLabel ?? (auto ? "AI 超分 · 自动 · 当前原画" : "AI 超分 · 已关闭")
        let enhancement = UIAction(title: mode + (auto ? " · 按下关闭" : " · 按下开启"),
                                   image: UIImage(systemName: auto ? "sparkles.tv.fill" : "tv")) { [weak self] _ in
            self?.toggleEnhancement()
        }
        controller?.transportBarCustomMenuItems = [toggle, menu, enhancement]
    }

    private func showSettings() {
        // AVKit owns a modal menu while invoking its actions. Present only after it dismisses.
        Task { [weak self, weak controller] in
            guard let controller else { return }
            for _ in 0..<30 {
                guard controller.viewIfLoaded?.window != nil else { return }
                if controller.presentedViewController == nil && controller.parent?.presentedViewController == nil {
                    guard let self, self.controller === controller, self.player != nil else { return }
                    let resume = self.player?.timeControlStatus == .playing
                    self.player?.pause()
                    let content = DanmakuSettingsView().preferredColorScheme(.dark)
                        .onDisappear { [weak self] in if resume { self?.player?.play() } }
                    let panel = UIHostingController(rootView: content)
                    panel.modalPresentationStyle = .overFullScreen
                    controller.present(panel, animated: true)
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            self?.show("请关闭播放菜单后重试")
        }
    }
}
