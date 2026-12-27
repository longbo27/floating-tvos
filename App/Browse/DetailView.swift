import SwiftUI

struct DetailView: View {
    let video: Video
    @EnvironmentObject private var state: AppState
    @Namespace private var focus
    @State private var detail: VideoDetail?
    @State private var chosenCID: Int?
    @State private var errorMessage: String?
    @State private var attempt = 0
    @State private var showSummary = false

    private var info: Video { detail?.video ?? video }
    private var record: WatchRecord? { state.latestRecord(for: video, cid: chosenCID) }
    private var selectedPage: VideoPage? {
        let cid = chosenCID ?? record?.page.cid
        guard let pages = detail?.pages else { return record?.page ?? video.firstPage }
        return pages.first { $0.cid == cid } ?? pages.first
    }
    private var resumeTime: Int {
        guard let record, record.page.cid == selectedPage?.cid else { return 0 }
        return record.resumeAt
    }

    var body: some View {
        ZStack {
            TVBackground()
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 56) {
                        HStack(spacing: 64) {
                            overview
                            poster.frame(width: 740)
                        }
                        if !info.summary.isEmpty { introduction }
                        if let errorMessage {
                            HStack(spacing: 24) {
                                Label("选集加载失败", systemImage: "exclamationmark.circle")
                                Text(errorMessage).foregroundStyle(Color.muted)
                                Button("重试") { attempt += 1 }
                                    .buttonStyle(PillStyle(compact: true))
                                    .accessibilityIdentifier("detail.retry")
                            }
                            .font(.system(size: 27))
                        } else if let pages = detail?.pages, pages.count > 1 {
                            episodes(pages)
                        }
                    }
                    .padding(.horizontal, 92)
                    .padding(.vertical, 88)
                    .frame(minHeight: geometry.size.height)
                }
                .scrollIndicators(.hidden)
                .focusScope(focus)
            }
        }
        .ignoresSafeArea()
        .toolbar(.hidden, for: .navigationBar)
        .task(id: attempt) {
            guard detail == nil else { return }
            errorMessage = nil
            do {
                let result = try await Catalog.shared.detail(for: video)
                try Task.checkCancellation()
                detail = result
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
        .alert("视频简介", isPresented: $showSummary) {
            Button("关闭", role: .cancel) {}
        } message: {
            Text(info.summary)
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                Image("BrandMark").resizable().scaledToFit().frame(height: 27)
                Text(info.category.isEmpty ? "视频" : info.category)
                    .tracking(2).foregroundStyle(Color.mintLight)
                Capsule().fill(Color.muted.opacity(0.6)).frame(width: 26, height: 2)
                Text(info.bvid).foregroundStyle(Color.muted)
                if detail == nil && errorMessage == nil {
                    ProgressView().controlSize(.small).accessibilityLabel("正在载入选集")
                }
            }
            .font(.system(size: 25, weight: .semibold))
            Text(info.title)
                .font(.system(size: 54, weight: .bold))
                .lineLimit(4).minimumScaleFactor(0.74)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 22)
            Metadata(video: info).padding(.top, 28)
            if let selectedPage, let pages = detail?.pages, pages.count > 1,
               let index = pages.firstIndex(of: selectedPage) {
                Text("第 \(index + 1) 集 · \(selectedPage.title)")
                    .font(.system(size: 26, weight: .medium)).lineLimit(1)
                    .foregroundStyle(Color.mintLight).padding(.top, 22)
            }
            HStack(spacing: 20) {
                Button { play() } label: {
                    Label(resumeTime > 0 ? "继续播放" : "立即播放", systemImage: "play.fill")
                }
                .buttonStyle(PillStyle(primary: true))
                .prefersDefaultFocus(true, in: focus)
                .accessibilityIdentifier("detail.play")
                if resumeTime > 0 {
                    Button { play(restart: true) } label: {
                        Label("重播", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(PillStyle(compact: true))
                    .accessibilityIdentifier("detail.restart")
                }
                BookmarkButton(video: info)
                NavigationLink(destination: DanmakuSettingsView()) {
                    Label("弹幕设置", systemImage: "text.bubble")
                }
                .buttonStyle(PillStyle(compact: true))
                .accessibilityIdentifier("detail.danmaku")
            }
            .padding(.top, 44)
            .focusSection()
            .onPlayPauseCommand { play() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var poster: some View {
        Cover(url: info.cover)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(alignment: .bottomLeading) {
                if resumeTime > 0, let record {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("上次看到 " + resumeTime.clockText)
                            .font(.system(size: 24, weight: .semibold)).monospacedDigit()
                        ProgressView(value: record.progress).tint(Color.mintLight)
                            .progressViewStyle(.linear)
                    }
                    .padding(32)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.88)],
                                               startPoint: .top, endPoint: .bottom))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.14)))
            .shadow(color: .black.opacity(0.35), radius: 30, y: 15)
    }

    private func episodes(_ pages: [VideoPage]) -> some View {
        let current = selectedPage?.cid
        return VStack(alignment: .leading, spacing: 25) {
            HStack(spacing: 18) {
                Text("选集").font(.system(size: 36, weight: .bold))
                Text("共 \(pages.count) 集").font(.system(size: 25)).foregroundStyle(Color.muted)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 26), count: 4), spacing: 24) {
                ForEach(pages.indices, id: \.self) { index in
                    let page = pages[index]
                    let isCurrent = current == page.cid
                    Button { play(page: page) } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                if isCurrent { Image(systemName: "play.fill") }
                                Text("第 \(index + 1) 集")
                                Spacer()
                                if page.duration > 0 { Text(page.duration.clockText).monospacedDigit() }
                            }
                            .font(.system(size: 22, weight: .medium)).opacity(0.8)
                            Text(page.title).lineLimit(1).font(.system(size: 27, weight: .semibold))
                        }
                    }
                    .buttonStyle(EpisodeStyle(selected: isCurrent))
                    .accessibilityIdentifier("detail.page.\(page.cid)")
                    .onPlayPauseCommand { play(page: page) }
                }
            }
            .focusSection()
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("简介").font(.system(size: 36, weight: .bold))
                Spacer()
                if info.summary.count > 150 || info.summary.contains("\n") {
                    Button("查看全文") { showSummary = true }.buttonStyle(PillStyle(compact: true))
                }
            }
            Text(info.summary).lineLimit(4).lineSpacing(7)
                .font(.system(size: 28)).foregroundStyle(Color.muted)
        }
        .onPlayPauseCommand { play() }
    }

    private func play(page: VideoPage? = nil, restart: Bool = false) {
        if let page { chosenCID = page.cid }
        state.play(info, page: page ?? selectedPage, restart: restart)
    }
}

private struct EpisodeStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 26).frame(height: 112)
            .foregroundStyle(focused ? Color.night : selected ? Color.mintLight : Color.white)
            .background(focused ? Color.white : selected ? Color.mintLight.opacity(0.15) : .white.opacity(0.09),
                        in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .scaleEffect(focused && !reduceMotion ? 1.035 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focused)
    }
}
