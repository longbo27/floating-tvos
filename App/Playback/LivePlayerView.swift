import AVFoundation
import SwiftUI

struct LivePlayerView: View {
    @StateObject private var session: LiveSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var support: LiveSupport = .gift
    @State private var panel = false
    @State private var started = false
    @State private var visible = true
    @State private var hide: Task<Void, Never>?
    @FocusState private var focus: Action?

    private enum Action: Hashable {
        case canvas, play, live, support(LiveSupport), close, reload
    }

    init(room: LiveRoom) {
        _session = StateObject(wrappedValue: LiveSession(room: room))
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width - 814
            ZStack {
                Color.black
                if panel { TVBackground() }
                surface
                    .frame(width: panel ? width : geometry.size.width,
                           height: panel ? width * 9 / 16 : geometry.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: panel ? 25 : 0))
                    .offset(x: panel ? -325 : 0, y: panel ? -18 : 0)
                    .allowsHitTesting(false)
                if panel {
                    HStack(spacing: 50) {
                        VStack(alignment: .leading, spacing: 0) {
                            channelInfo
                            Spacer()
                            if support == .gift {
                                GiftShelf(room: session.room, isDemo: session.isDemo)
                            } else {
                                Label(support == .guardPlan ? "大航海" : "醒目留言", systemImage: support.icon)
                                    .font(.system(size: 31, weight: .bold)).foregroundStyle(Color.mintLight)
                                Text(support == .guardPlan ? "舰长    ·    提督    ·    总督" : "手机发送后，可在直播间查看留言效果")
                                    .font(.system(size: 27)).foregroundStyle(Color.muted).padding(.top, 13)
                                    .padding(.bottom, 35)
                            }
                        }
                        .frame(width: width, height: 955, alignment: .leading)
                        LiveSupportPanel(room: session.room, selection: $support, close: hidePanel)
                    }
                } else {
                    if visible || session.phase != .playing {
                        controls
                    } else {
                        Button(action: reveal) {
                            Color.clear.contentShape(Rectangle())
                        }
                            .buttonStyle(.plain).focusEffectDisabled()
                            .focused($focus, equals: .canvas)
                            .onMoveCommand { _ in reveal() }
                            .accessibilityLabel("显示直播控制栏")
                            .accessibilityIdentifier("live.canvas")
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: panel)
        }
        .ignoresSafeArea()
        .onAppear { startIfActive() }
        .onDisappear { stopPlayback() }
        .onChange(of: scene) { _, phase in
            if phase == .active { startIfActive() }
            else if phase == .background { panel = false; stopPlayback() }
        }
        .onChange(of: session.phase) { _, phase in
            if !phase.active { visible = true }
            if !panel && !phase.active && !phase.waiting { focus = .reload }
            if !panel && phase == .playing && focus == nil { focus = .play }
            armTimer()
        }
        .onChange(of: focus) { _, _ in armTimer() }
        .onExitCommand {
            if panel { hidePanel() }
            else { close() }
        }
        .onPlayPauseCommand {
            session.togglePause()
            if !panel { reveal() }
        }
    }

    private var surface: some View {
        ZStack {
            LivePlayerLayer(player: session.player)
            if session.isDemo || !session.phase.active {
                if session.isDemo {
                    Image("Alps").resizable().scaledToFill().opacity(0.68)
                        .overlay(alignment: .center) {
                            Label("直播间预览", systemImage: "dot.radiowaves.left.and.right")
                                .font(.system(size: 35, weight: .semibold))
                        }
                } else {
                    Cover(url: session.room.cover).opacity(0.31)
                }
            }
            if session.phase.waiting {
                VStack(spacing: 23) {
                    ProgressView().scaleEffect(1.3)
                    Text(session.phase == .switching ? "正在切换直播线路" : "正在连接直播间")
                        .font(.system(size: 28, weight: .medium))
                }
            } else if session.phase == .offline {
                StatusPanel(icon: "video.slash", title: "主播暂未开播", message: "可以稍后刷新，查看直播状态。")
            } else if case let .failed(message) = session.phase {
                StatusPanel(title: "暂时无法播放直播", message: message)
            }
        }.clipped()
    }

    private var channelInfo: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 15) {
                HStack(spacing: 9) {
                    Circle().fill(.white).frame(width: 11, height: 11)
                    Text(badge)
                }
                .font(.system(size: 22, weight: .bold))
                .padding(.horizontal, 17).frame(height: 40)
                .background(session.phase == .playing ? Color(red: 0.86, green: 0.12, blue: 0.26) : Color.white.opacity(0.22), in: Capsule())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("live.badge")
                .accessibilityLabel(badge)
                Text(session.room.host).font(.system(size: 28, weight: .semibold))
                if !session.room.category.isEmpty { Text(session.room.category).foregroundStyle(Color.muted) }
                if !session.quality.isEmpty { Text(session.quality).foregroundStyle(Color.mintLight) }
                Text("房间 " + String(session.room.shortID ?? session.room.id)).foregroundStyle(.white.opacity(0.82))
            }
            .lineLimit(1).font(.system(size: 24, weight: .medium))
            Text(session.room.title)
                .font(.system(size: panel ? 36 : 45, weight: .bold))
                .lineLimit(1).truncationMode(.tail)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var badge: String {
        switch session.phase {
        case .playing: return "直播中"
        case .paused: return "已暂停"
        case .offline: return "未开播"
        case .failed: return "连接失败"
        case .connecting, .switching: return "连接中"
        }
    }

    private var controls: some View {
        VStack(alignment: .leading) {
            channelInfo
            Spacer()
            HStack(spacing: 24) {
                if session.phase.active {
                    Button {
                        session.togglePause()
                        armTimer()
                    } label: {
                        Label(session.phase == .paused ? "继续" : "暂停", systemImage: session.phase == .paused ? "play.fill" : "pause.fill")
                    }.focused($focus, equals: .play).accessibilityIdentifier("live.pause")
                    Button { session.jumpToLive() } label: {
                        Label("回到直播", systemImage: "forward.end.fill")
                    }.focused($focus, equals: .live).accessibilityIdentifier("live.edge")
                } else if !session.phase.waiting {
                    Button { session.start() } label: {
                        Label("重新加载", systemImage: "arrow.clockwise")
                    }.focused($focus, equals: .reload).accessibilityIdentifier("live.reload")
                }
                ForEach(LiveSupport.allCases) { item in
                    Button {
                        hide?.cancel()
                        support = item
                        panel = true
                    } label: {
                        Label(item.rawValue, systemImage: item.icon)
                    }
                    .focused($focus, equals: .support(item))
                    .accessibilityIdentifier("live." + item.actionID)
                }
                Spacer(minLength: 0)
                Button(action: close) { Label("退出直播", systemImage: "xmark") }
                    .focused($focus, equals: .close).accessibilityIdentifier("live.exit")
            }.buttonStyle(PillStyle())
        }
        .padding(.horizontal, 88).padding(.vertical, 65)
        .background(LinearGradient(stops: [.init(color: .black.opacity(0.84), location: 0),
                                            .init(color: .clear, location: 0.3),
                                            .init(color: .clear, location: 0.64),
                                            .init(color: .black.opacity(0.9), location: 1)],
                                   startPoint: .top, endPoint: .bottom))
    }

    private func reveal() {
        visible = true
        focus = .play
        armTimer()
    }

    private func hidePanel() {
        panel = false
        visible = true
        focus = .support(support)
        armTimer()
    }

    private func armTimer() {
        hide?.cancel()
        guard !panel, visible, session.phase == .playing else { return }
        hide = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            guard !Task.isCancelled, !panel, session.phase == .playing else { return }
            visible = false
            focus = .canvas
        }
    }

    private func startIfActive() {
        guard scene == .active, !started else { return }
        started = true
        session.start()
        reveal()
    }

    private func stopPlayback() {
        started = false
        hide?.cancel()
        session.stop()
    }

    private func close() {
        stopPlayback()
        dismiss()
    }
}

private struct LivePlayerLayer: UIViewRepresentable {
    let player: AVPlayer
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {}

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.playerLayer.player = nil
    }
}
