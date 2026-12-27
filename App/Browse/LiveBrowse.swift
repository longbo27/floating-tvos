import SwiftUI

struct LiveBrowse: View {
    let openRoom: (LiveRoom) -> Void
    @State private var category: LiveCategory = .popular
    @State private var rooms: [LiveRoom] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var failure: (page: Int, message: String)?
    @State private var directoryTask: Task<Void, Never>?
    @State private var input = ""
    @State private var lookup: Task<Void, Never>?
    @State private var inputError: String?
    @FocusState private var focusedRoom: Int?
    @FocusState private var paging: Bool

    var body: some View {
        VStack(spacing: 36) {
            HStack(spacing: 34) {
                Group {
                    if let room = rooms.first {
                        card(room, featured: true)
                    } else if let failure {
                        StatusPanel(title: "直播列表加载失败", message: failure.message) { load() }
                    } else if page == 0 || directoryTask != nil {
                        ProgressView("正在加载直播间")
                    } else {
                        StatusPanel(icon: "video.slash", title: "这个分区暂时没有直播",
                                    message: "换个分区看看，或直接输入房间号。")
                    }
                }
                .frame(maxWidth: .infinity)
                directEntry.frame(width: 640)
            }
            .frame(height: 356)
            .focusSection()

            categories
            if failure?.page == 1 && !rooms.isEmpty { retry }
            if rooms.count > 1 {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 34), count: 4),
                          alignment: .leading, spacing: 38) {
                    ForEach(rooms.dropFirst()) { room in card(room) }
                }
                .focusSection()
            }
            if let failure, failure.page > 1 {
                retry
            } else if hasMore {
                Button(directoryTask == nil ? "加载更多直播间" : "正在加载…") {
                    if directoryTask == nil { load(page + 1) }
                }
                .buttonStyle(PillStyle())
                .focused($paging)
                .accessibilityIdentifier("live.more")
                .frame(maxWidth: .infinity).focusSection()
            }
        }
        .padding(.horizontal, 92).padding(.top, 32)
        .onAppear {
            if page == 0 && failure == nil && directoryTask == nil { load() }
        }
        .onDisappear {
            directoryTask?.cancel()
            directoryTask = nil
            cancelLookup()
        }
    }

    private var directEntry: some View {
        VStack(alignment: .leading, spacing: 28) {
            Label("直达直播间", systemImage: "dot.radiowaves.left.and.right")
                .font(.system(size: 36, weight: .bold))
            TextField("房间号或哔哩哔哩直播链接", text: $input)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .submitLabel(.go).onSubmit { submit() }
                .onChange(of: input) { _, _ in
                    cancelLookup()
                    inputError = nil
                }
                .accessibilityIdentifier("live.input")
            HStack(spacing: 22) {
                Button {
                    if lookup == nil { submit() } else { cancelLookup() }
                } label: {
                    Label(lookup == nil ? "进入" : "取消",
                          systemImage: lookup == nil ? "arrow.right" : "xmark")
                }
                .buttonStyle(PillStyle(primary: true, compact: true))
                .accessibilityIdentifier("live.go")
                if lookup != nil {
                    ProgressView().accessibilityLabel("正在查找直播间")
                } else if let inputError {
                    Text(inputError).font(.system(size: 22)).lineLimit(3)
                        .foregroundStyle(.white).accessibilityIdentifier("live.input.error")
                }
            }
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 28))
        .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.12)))
    }

    private var categories: some View {
        HStack(spacing: 14) {
            ForEach(LiveCategory.allCases, id: \.rawValue) { item in
                let selected = item == category
                Button(item.rawValue) {
                    if !selected {
                        category = item
                        rooms = []
                        page = 0
                        hasMore = false
                        load()
                    }
                }
                .buttonStyle(PillStyle(selected: selected, compact: true))
                .accessibilityIdentifier("live.category." + item.rawValue)
                .accessibilityValue(selected ? "已选" : "未选")
            }
            Spacer(minLength: 0)
            if directoryTask != nil && !rooms.isEmpty { ProgressView() }
            Button { load() } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(PillStyle(compact: true))
            .accessibilityIdentifier("live.refresh")
        }
        .focusSection()
    }

    private var retry: some View {
        HStack(spacing: 26) {
            if let failure {
                Text(failure.message).font(.system(size: 26)).foregroundStyle(Color.muted)
                Button("重试") { load(failure.page) }
                    .buttonStyle(PillStyle(compact: true))
                    .accessibilityIdentifier("live.retry")
            }
        }
        .frame(maxWidth: .infinity).focusSection()
    }

    private func card(_ room: LiveRoom, featured: Bool = false) -> some View {
        let face = LiveCardFace(room: room, featured: featured)
        return Button { enter(room) } label: { face }
            .buttonStyle(LiveCardStyle(featured: featured))
            .focusEffectDisabled()
            .focused($focusedRoom, equals: room.id)
            .accessibilityIdentifier("live.room." + String(room.id))
            .accessibilityLabel(face.spokenLabel)
            .accessibilityHint("打开直播间")
            .onPlayPauseCommand { enter(room) }
    }

    private func enter(_ room: LiveRoom) {
        cancelLookup()
        openRoom(room)
    }

    private func cancelLookup() {
        lookup?.cancel()
        lookup = nil
    }

    private func submit() {
        cancelLookup()
        guard let id = LiveRoom.parseID(input) else {
            inputError = "请输入房间号或 live.bilibili.com 直播链接。"
            return
        }
        inputError = nil
        lookup = Task {
            do {
                let room = try await LiveService.shared.room(id: id)
                guard !Task.isCancelled else { return }
                lookup = nil
                openRoom(room)
            } catch {
                guard !Task.isCancelled else { return }
                lookup = nil
                inputError = error.localizedDescription
            }
        }
    }

    private func load(_ target: Int = 1) {
        directoryTask?.cancel()
        failure = nil
        let selected = category
        directoryTask = Task {
            do {
                let batch = try await Self.fetch(selected, page: target)
                guard !Task.isCancelled else { return }
                var seen = target == 1 ? Set<Int>() : Set(rooms.map(\.id))
                let additions = batch.filter { seen.insert($0.id).inserted }
                rooms = target == 1 ? additions : rooms + additions
                hasMore = !additions.isEmpty
                #if DEBUG
                if Self.fixture { hasMore = false }
                #endif
                page = target
                if target > 1 && paging, let first = additions.first { focusedRoom = first.id }
            } catch {
                guard !Task.isCancelled else { return }
                failure = (target, error.localizedDescription)
            }
            directoryTask = nil
        }
    }

    #if DEBUG
    private static let fixture = ProcessInfo.processInfo.arguments.contains("-LiveFixture")
    #endif

    private static func fetch(_ category: LiveCategory, page: Int) async throws -> [LiveRoom] {
        #if DEBUG
        if fixture { return LiveRoom.previewRooms }
        #endif
        return try await LiveDirectory.shared.rooms(category: category, page: page)
    }
}

private struct LiveCardFace: View {
    let room: LiveRoom
    let featured: Bool

    private var title: String { room.title.isEmpty ? "直播间 \(room.id)" : room.title }
    private var host: String { room.host.isEmpty ? "房间号 \(room.id)" : room.host }
    private var status: String { room.isLive ? "直播中" : "未开播" }
    private var popularity: String? {
        guard room.isLive, let viewers = room.viewers, viewers > 0 else { return nil }
        guard viewers >= 10_000 else { return "\(viewers) 人气" }
        let divisor = viewers >= 100_000_000 ? 100_000_000 : 10_000
        let count = (Double(viewers) / Double(divisor))
            .formatted(.number.locale(Locale(identifier: "zh_CN")).precision(.fractionLength(0...1)))
        return count + (divisor == 10_000 ? " 万人气" : " 亿人气")
    }

    var spokenLabel: String {
        [title, host, status, room.category, popularity ?? ""].filter { !$0.isEmpty }.joined(separator: "，")
    }

    var body: some View {
        if featured {
            ZStack(alignment: .leading) {
                LinearGradient(colors: [.mintLight.opacity(0.14), .night], startPoint: .topLeading, endPoint: .bottom)
                    .overlay(alignment: .trailing) {
                        Cover(url: room.cover)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .mask(LinearGradient(colors: [.clear, .black, .black],
                                                 startPoint: .leading, endPoint: .trailing))
                    }
                    .overlay(LinearGradient(colors: [.night.opacity(0.25), .night.opacity(0.63), .clear],
                                            startPoint: .leading, endPoint: .trailing))
                VStack(alignment: .leading, spacing: 23) {
                    tags
                    Text(title).font(.system(size: 46, weight: .bold))
                        .lineLimit(2).multilineTextAlignment(.leading)
                    byline
                }
                .padding(.leading, 40)
                .frame(maxWidth: 665, alignment: .leading)
            }
            .frame(height: 356)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Cover(url: room.cover, thumbnail: true)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(alignment: .topLeading) { tags.padding(15) }
                Text(title)
                    .font(.system(size: 27, weight: .semibold))
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                    .padding(.horizontal, 18).padding(.top, 15)
                byline.padding(.horizontal, 18).padding(.top, 9).padding(.bottom, 18)
            }
            .background(.white.opacity(0.055))
        }
    }

    private var tags: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Circle().fill(room.isLive ? Color(red: 1, green: 0.3, blue: 0.38) : .muted)
                    .frame(width: 12, height: 12)
                Text(status)
            }
            if !room.category.isEmpty {
                Text("·").opacity(0.7)
                Text(room.category)
            }
        }
        .lineLimit(1)
        .font(.system(size: featured ? 24 : 21, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(.black.opacity(0.76), in: Capsule())
    }

    private var byline: some View {
        HStack(spacing: 16) {
            Label(host, systemImage: "person.crop.circle")
            if !featured { Spacer(minLength: 0) }
            if let popularity { Label(popularity, systemImage: "flame.fill").fixedSize() }
        }
        .lineLimit(1)
        .font(.system(size: featured ? 26 : 22, weight: .medium))
        .foregroundStyle(featured ? Color.white.opacity(0.88) : .muted)
    }
}

private struct LiveCardStyle: ButtonStyle {
    let featured: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: featured ? 28 : 18, style: .continuous)
        configuration.label
            .foregroundStyle(.white)
            .clipShape(shape)
            .overlay(shape.strokeBorder(focused ? Color.mintLight : .white.opacity(0.1),
                                        lineWidth: focused ? 5 : 1))
            .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.99 : focused ? (featured ? 1.012 : 1.035) : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: focused)
    }
}
