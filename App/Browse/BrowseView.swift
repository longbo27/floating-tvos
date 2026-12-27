import SwiftUI

private enum SectionID: String, CaseIterable {
    case home = "首页", live = "直播", topics = "频道", search = "搜索", later = "稍后再看", history = "历史", account = "我的"
}

struct BrowseView: View {
    @EnvironmentObject private var state: AppState
    @StateObject private var popular = Feed()
    @StateObject private var search = Feed()
    @StateObject private var channels = Feed()
    @State private var section = SectionID.home
    @State private var keyword = ""
    @Environment(\.scenePhase) private var scenePhase
    @State private var profile: AccountProfile?
    @State private var profileError: String?
    @State private var login = false
    @State private var checkStarted = false
    @State private var pendingCheck = false
    @Namespace private var page
    @FocusState private var navFocus: SectionID?
    @FocusState private var heroFocus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var localVideos: [Video] {
        popular.videos + state.library.saved + state.library.history.map(\.video) + [.spotlight]
    }

    var body: some View {
        ZStack {
            TVBackground()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        VStack(spacing: 0) {
                            header
                            if section == .home {
                                hero
                            }
                        }
                        .background {
                            if section == .home { backdrop }
                        }
                        .id("top")
                        Group {
                            switch section {
                            case .home: homeFeed
                            case .live:
                                LiveBrowse { room in state.liveRoom = room }
                            case .topics: topics
                            case .search: searchView
                            case .history: HistoryView(showLogin: $login)
                            case .later: library
                            case .account:
                                AccountView(profile: $profile, error: $profileError, showLogin: $login)
                            }
                        }
                        .padding(.bottom, 88)
                        .onExitCommand {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                proxy.scrollTo("top", anchor: .top)
                            }
                            if section == .home { heroFocus = true } else { navFocus = section }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .focusScope(page)
            }
        }
        .ignoresSafeArea()
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if popular.source == nil { popular.load(.popular, minimumMinutes: state.minimumMinutes) }
            await loadAccount()
            if TVPlaybackProbe.enabled && !checkStarted && !Task.isCancelled {
                checkStarted = true
                if profile != nil { pendingCheck = true } else { login = true }
            }
        }
        .fullScreenCover(isPresented: $login, onDismiss: {
            Task {
                await loadAccount()
                if TVPlaybackProbe.enabled && profile != nil && !Task.isCancelled { pendingCheck = true }
            }
        }) {
            LoginView()
        }
        .onChange(of: section) { _, newSection in
            if newSection == .history && !state.accountHistory.loading { state.refreshHistory() }
            if newSection == .home && popular.minimumMinutes != state.minimumMinutes {
                popular.load(.popular, minimumMinutes: state.minimumMinutes)
            }
        }
        .onChange(of: state.accountHistory.signedIn) { _, signedIn in
            if !signedIn { profile = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if TVPlaybackProbe.enabled { print("[TVProbe] scene=\(phase)") }
            if phase == .active && !login && state.playback == nil && state.liveRoom == nil { state.refreshHistory() }
        }
        .task(id: pendingCheck && scenePhase == .active && !login) {
            guard pendingCheck, scenePhase == .active, !login else { return }
            // An external relaunch can briefly yield the foreground to the tvOS Home screen.
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            guard !Task.isCancelled else { return }
            pendingCheck = false
            guard profile != nil, state.playback == nil else { return }
            print("[TVProbe] account-confirmed")
            state.play(.spotlight, restart: true)
        }
    }

    private func loadAccount() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITesting") {
            state.refreshHistory()
            return
        }
        #endif
        do {
            profile = try await BiliAccount.shared.profile()
            profileError = nil
        } catch {
            if !Task.isCancelled { profileError = error.localizedDescription }
        }
        if !Task.isCancelled { state.refreshHistory() }
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 13) {
                Image("BrandMark").resizable().scaledToFit().frame(height: 37)
                Text("浮映").font(.system(size: 40, weight: .heavy)).tracking(2)
                Spacer()
                TimelineView(.everyMinute) { context in
                    let time = Calendar.current.dateComponents([.hour, .minute], from: context.date)
                    Text(String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0))
                        .monospacedDigit().font(.system(size: 28, weight: .medium))
                }
                Button {
                    if profile == nil && !state.accountHistory.signedIn { login = true } else { section = .account }
                } label: {
                    if let profile {
                        Cover(url: profile.avatar).frame(width: 54, height: 54).clipShape(Circle())
                    } else if state.accountHistory.signedIn {
                        Label(accountDisplayName, systemImage: "person.crop.circle")
                    } else {
                        Label("登录", systemImage: "person.crop.circle")
                    }
                }
                .buttonStyle(PillStyle(compact: true))
                .accessibilityIdentifier("login")
                .padding(.leading, 12)
            }
            HStack(spacing: 5) {
                ForEach(SectionID.allCases, id: \.self) { item in
                    Button { section = item } label: {
                        HStack(spacing: 10) {
                            if item == .search { Image(systemName: "magnifyingglass") }
                            if item == .live { Image(systemName: "dot.radiowaves.left.and.right") }
                            Text(item.rawValue)
                        }
                    }
                    .buttonStyle(NavStyle(active: item == section))
                    .focused($navFocus, equals: item)
                    .accessibilityIdentifier("nav." + item.rawValue)
                }
            }
            .padding(6)
            .modifier(NavigationGlass())
            .padding(.horizontal, 180)
            .focusSection()
        }
        .padding(.horizontal, 92)
        .padding(.top, 46).padding(.bottom, 24)
        .focusSection()
    }

    private var accountDisplayName: String {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-HistoryFixture") { return "模拟账号" }
        #endif
        return "我的"
    }

    private var backdrop: some View {
        GeometryReader { geo in
            Image("Alps").resizable().scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(!reduceMotion && heroFocus ? 1.025 : 1, anchor: .trailing)
                .animation(reduceMotion ? nil : .smooth(duration: 0.65), value: heroFocus)
                .clipped()
                .overlay(LinearGradient(colors: [.night.opacity(0.46), .clear, .clear],
                                        startPoint: .leading, endPoint: .trailing))
                .overlay(LinearGradient(stops: [
                    .init(color: .night.opacity(0.40), location: 0),
                    .init(color: .clear, location: 0.32),
                    .init(color: .clear, location: 0.68),
                    .init(color: .night, location: 1)
                ], startPoint: .top, endPoint: .bottom))
        }
    }

    private var hero: some View {
        let video = popular.videos.first { $0.id == Video.spotlight.id } ?? .spotlight
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: "sparkles.rectangle.stack.fill")
                Text("大屏精选").tracking(3)
                Capsule().frame(width: 32, height: 2).opacity(0.6)
                Text("旅行").tracking(2)
            }
            .font(.system(size: 24, weight: .semibold)).foregroundStyle(Color.mintLight)
            Text("徒步新西兰").tracking(4)
                .font(.system(size: 83, weight: .heavy)).padding(.top, 10)
            Text(video.title).font(.system(size: 32, weight: .medium))
                .lineLimit(1).padding(.top, 5)
            Metadata(video: video).padding(.top, 18)
            HStack(spacing: 26) {
                Button { state.play(video) } label: {
                    Label(state.playLabel(video), systemImage: "play.fill")
                }
                .buttonStyle(PillStyle(primary: true))
                .focused($heroFocus)
                .prefersDefaultFocus(true, in: page)
                .accessibilityIdentifier("hero.play")
                Button { state.path.append(video) } label: {
                    Label("详情", systemImage: "info.circle")
                }
                .buttonStyle(PillStyle())
                .accessibilityIdentifier("hero.detail")
                BookmarkButton(video: video)
            }
            .padding(.top, 39)
        }
        .padding(.leading, 96).padding(.bottom, 14)
        .frame(maxWidth: .infinity, minHeight: 474, alignment: .leading)
        .focusSection()
        .onMoveCommand { direction in
            if direction == .up { navFocus = .home }
        }
        .onPlayPauseCommand { state.play(video) }
    }

    private var homeFeed: some View {
        VStack(spacing: 0) {
            if let entry = state.continueOnTV {
                ContinueOnTVButton(entry: entry)
                    .padding(.horizontal, 92).padding(.bottom, 29)
            }
            HStack(spacing: 14) {
                Image(systemName: "flame.fill").foregroundStyle(Color.mintLight)
                Text("热门长视频").font(.system(size: 37, weight: .bold))
                Spacer()
                durationSelector
                Button { popular.load(.popular, minimumMinutes: state.minimumMinutes) } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }.buttonStyle(PillStyle(compact: true))
            }
            .padding(.horizontal, 92).padding(.bottom, 10)
            FeedGrid(feed: popular, local: [])
        }
        .background(Color.night)
    }

    private var durationSelector: some View {
        HStack(spacing: 12) {
            Text("最短时长").foregroundStyle(Color.muted).font(.system(size: 23, weight: .medium))
                .padding(.trailing, 6)
            ForEach(LongForm.thresholds, id: \.self) { minutes in
                let selected = state.minimumMinutes == minutes
                Button {
                    guard !selected else { return }
                    state.minimumMinutes = minutes
                    if section == .home {
                        popular.load(.popular, minimumMinutes: minutes)
                    } else if let current = channels.source {
                        channels.load(current, local: localVideos, minimumMinutes: minutes)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if selected { Image(systemName: "checkmark").font(.system(size: 19, weight: .bold)) }
                        Text(String(minutes) + " 分钟")
                    }
                }
                .buttonStyle(PillStyle(selected: selected, compact: true))
                .accessibilityIdentifier("duration." + String(minutes))
                .accessibilityValue(selected ? "已选" : "未选")
            }
        }
    }

    private var topics: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack {
                Text("主题频道").font(.system(size: 48, weight: .bold))
                Spacer()
                durationSelector
            }.padding(.horizontal, 92)
            HStack(spacing: 14) {
                ForEach([(250,"旅行"), (36,"知识"), (188,"科技"), (4,"游戏"), (3,"音乐"), (1,"动画"),
                         (211,"美食"), (217,"动物"), (234,"运动"), (181,"影视")], id: \.0) { id, title in
                    let source = ContentSource.topic(id, title)
                    Button(title) { channels.load(source, local: localVideos, minimumMinutes: state.minimumMinutes) }
                        .buttonStyle(PillStyle(selected: channels.source == source, compact: true))
                }
            }.padding(.horizontal, 92).focusSection()
            FeedGrid(feed: channels, local: localVideos)
        }
        .padding(.top, 38)
        .onAppear {
            if channels.minimumMinutes != state.minimumMinutes {
                channels.load(channels.source ?? .topic(250, "旅行"), local: localVideos, minimumMinutes: state.minimumMinutes)
            }
        }
    }

    private var searchView: some View {
        VStack(alignment: .leading, spacing: 32) {
            HStack(spacing: 30) {
                TextField("搜索视频、UP 主或输入 BV 号", text: $keyword)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.search).onSubmit { submit(keyword) }
                    .accessibilityIdentifier("query")
                Button { submit(keyword) } label: { Label("搜索", systemImage: "magnifyingglass") }
                    .buttonStyle(PillStyle(primary: true))
            }
            .padding(.horizontal, 92)
            HStack(spacing: 18) {
                ForEach(["影视飓风", "游戏", "摄影", "美食", "旅行", "科技", "动画"], id: \.self) { term in
                    Button(term) { submit(term) }
                        .buttonStyle(PillStyle(selected: keyword == term, compact: true))
                }
            }.padding(.horizontal, 92).focusSection()
            if search.source != nil {
                FeedGrid(feed: search, local: localVideos)
            } else {
                StatusPanel(icon: "magnifyingglass", title: "搜索哔哩哔哩",
                            message: "也可以粘贴含 BV 号的视频链接。")
            }
        }.padding(.top, 52)
    }

    private func submit(_ input: String) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        keyword = query
        search.load(.keyword(query), local: localVideos)
    }

    private var library: some View {
        let videos = state.library.saved
        return VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 25) {
                Text("稍后再看").font(.system(size: 46, weight: .bold))
                Text("本机 · " + String(videos.count)).font(.system(size: 25)).foregroundStyle(Color.muted)
            }.padding(.horizontal, 92)
            if videos.isEmpty {
                StatusPanel(icon: "bookmark", title: "还没有添加视频",
                            message: "在视频详情页选择「稍后再看」，视频就会保存在这里。")
                    .padding(.top, 100)
            } else {
                VideoGrid(videos: videos)
            }
        }.padding(.top, 42)
    }
}

private struct NavigationGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color.night, in: Capsule())
        } else {
            #if compiler(>=6.2)
            if #available(tvOS 26, *) {
                content.glassEffect(.regular.tint(.night.opacity(0.25)), in: Capsule())
            } else {
                content.background(.ultraThinMaterial, in: Capsule())
            }
            #else
            content.background(.ultraThinMaterial, in: Capsule())
            #endif
        }
    }
}

private struct NavStyle: ButtonStyle {
    let active: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 26, weight: active || focused ? .bold : .medium))
            .padding(.horizontal, 27).frame(height: 57)
            .foregroundStyle(focused ? Color.night : active ? Color.mintLight : .white.opacity(0.88))
            .background(focused ? .white : active ? Color.mintLight.opacity(0.15) : .clear, in: Capsule())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focused)
    }
}

private struct FeedGrid: View {
    @ObservedObject var feed: Feed
    let local: [Video]
    var body: some View {
        VStack(spacing: 15) {
            if let message = feed.message, !feed.videos.isEmpty {
                HStack {
                    Text(message).foregroundStyle(Color.muted).font(.system(size: 26))
                    Button("重试") { feed.retry(local: local) }.buttonStyle(PillStyle(compact: true))
                }
            }
            if !feed.videos.isEmpty { VideoGrid(videos: feed.videos) }
            if feed.loading {
                ProgressView().padding(65)
            } else if feed.videos.isEmpty {
                if let message = feed.message {
                    StatusPanel(title: "暂时无法载入", message: message) { feed.retry(local: local) }
                } else if let minutes = feed.minimumMinutes {
                    StatusPanel(icon: "film.stack", title: "这几页没有符合条件的长视频",
                                message: "最短时长为 " + String(minutes) + " 分钟，可调整上方的时长。")
                    if feed.hasMore, let source = feed.source {
                        Button("继续查找") { feed.load(source, more: true) }.buttonStyle(PillStyle())
                    }
                } else {
                    StatusPanel(icon: "film.stack", title: "没有找到可播放的视频", message: "换个关键词试试。")
                }
            } else if feed.hasMore && feed.message == nil {
                Button("加载更多") { if let source = feed.source { feed.load(source, more: true) } }
                    .buttonStyle(PillStyle()).padding(.top, 22)
            }
        }.frame(maxWidth: .infinity)
    }
}
