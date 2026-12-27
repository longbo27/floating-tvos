import SwiftUI

@MainActor
final class CommentPreferences: ObservableObject {
    static let shared = CommentPreferences()
    @Published var policy: CommentPolicy {
        didSet {
            if let data = try? JSONEncoder().encode(policy) { store.set(data, forKey: "comments.v1") }
        }
    }
    let store: UserDefaults

    private init() {
        #if DEBUG
        store = ProcessInfo.processInfo.arguments.contains("-UITesting")
            ? UserDefaults(suiteName: "com.longbo.Floating.uitest")! : .standard
        #else
        store = .standard
        #endif
        policy = store.data(forKey: "comments.v1").flatMap {
            try? JSONDecoder().decode(CommentPolicy.self, from: $0)
        } ?? CommentPolicy()
    }
}

struct DanmakuSettingsView: View {
    @ObservedObject private var options = CommentPreferences.shared
    @Environment(\.dismiss) private var dismiss
    @State private var tab = "显示"
    @State private var text = ""
    @State private var regex = false
    @State private var warning = ""
    @State private var confirm = false

    var body: some View {
        ZStack {
            TVBackground()
            VStack(alignment: .leading, spacing: 25) {
                HStack {
                    Text("弹幕设置").font(.system(size: 50, weight: .bold))
                    Spacer()
                    Button("完成") { dismiss() }.buttonStyle(PillStyle(primary: true, compact: true))
                        .accessibilityIdentifier("settings.done")
                }
                HStack(spacing: 18) {
                    ForEach(["显示", "类型与过滤", "屏蔽列表"], id: \.self) { section in
                        Button(section) { tab = section }
                            .buttonStyle(PillStyle(selected: section == tab, compact: true))
                    }
                    Spacer()
                    Button("恢复默认设置") { confirm = true }.buttonStyle(PillStyle(compact: true))
                }.focusSection()
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        switch tab {
                        case "显示": display
                        case "类型与过滤": filters
                        default: blockList
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }
                .scrollIndicators(.hidden)
            }
            .padding(.horizontal, 20)
        }
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog("恢复显示和过滤选项？已屏蔽的词和用户会保留。", isPresented: $confirm, titleVisibility: .visible) {
            Button("恢复默认设置", role: .destructive) {
                var fresh = CommentPolicy()
                fresh.keywords = options.policy.keywords
                fresh.expressions = options.policy.expressions
                fresh.senders = options.policy.senders
                options.policy = fresh
            }
            Button("取消", role: .cancel) {}
        }
    }

    @ViewBuilder private var display: some View {
        displayPresets
        HStack(spacing: 18) {
            toggle("开启弹幕", \.enabled)
            toggle("字幕保护", \.protectSubtitles)
            toggle("人脸防挡", \.avoidFaces)
            toggle("加粗", \.bold)
            toggle("描边", \.outline)
        }.focusSection()
        choices("不透明度", \.opacity, [25, 50, 70, 85, 100], "%")
        choices("显示区域", \.area, [25, 50, 75, 100], "%")
        choices("字号", \.size, [26, 32, 36, 42, 48, 56])
        choices("滚动速度", \.speed, [50, 75, 100, 125, 150, 200], "%")
        choices("同屏上限", \.density, [6, 12, 24, 40, 60])
        note("字幕保护会留出底部 15% 的空间。人脸防挡在本机低频检测人脸位置，快速运动时可能有延迟。")
    }

    private var displayPresets: some View {
        let policy = options.policy
        let mode = policy.projectorEnabled ? "投影清晰 · 纯白高对比" : "标准 · 保留原色"
        let summary = "不透明度 \(policy.opacity)%   ·   区域 \(policy.area)%   ·   字号 \(policy.size)" +
            "   ·   速度 \(policy.speed)%   ·   同屏 \(policy.density) 条"
        return HStack(spacing: 18) {
            presetButton("投影清晰", projector: true)
            presetButton("标准", projector: false)
            VStack(alignment: .leading, spacing: 5) {
                Text(mode + (policy.hasDisplayAdjustments ? " · 已自定义" : ""))
                    .font(.system(size: 27, weight: .semibold)).foregroundStyle(Color.mintLight)
                Text(summary).font(.system(size: 25)).monospacedDigit().foregroundStyle(Color.muted)
                    .lineLimit(1).minimumScaleFactor(0.85)
            }
            .padding(.leading, 16)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings.preset.summary")
        }
        .focusSection()
    }

    private func presetButton(_ title: String, projector: Bool) -> some View {
        let selected = options.policy.projectorEnabled == projector
        return Button {
            var policy = options.policy
            policy.applyDisplayPreset(projector: projector)
            options.policy = policy
        } label: {
            Label(title, systemImage: selected ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(PillStyle(selected: selected, compact: true))
        .accessibilityIdentifier(projector ? "settings.preset.projector" : "settings.preset.standard")
        .accessibilityValue(selected ? "已选" : "未选")
    }

    @ViewBuilder private var filters: some View {
        note("选择要显示的弹幕类型。高级弹幕只显示纯文本。")
        HStack(spacing: 14) {
            toggle("滚动", \.scrolling)
            toggle("顶部", \.top)
            toggle("底部", \.bottom)
            toggle("逆向", \.reversed)
            toggle("彩色", \.colored)
            toggle("高级", \.special)
        }.focusSection()
        Divider()
        toggle("合并重复弹幕", \.collapse)
        choices("过滤强度", \.level, Array(0...10))
        note("按 B 站返回的弹幕权重在本机过滤。0 级全部保留，级别越高，保留的弹幕越少。")
        note("合并重复弹幕会隐藏 8 秒内重复的相同内容。设置仅保存在此 Apple TV 上。")
    }

    @ViewBuilder private var blockList: some View {
        HStack(spacing: 24) {
            Button(regex ? "正则表达式" : "关键词") { regex.toggle(); warning = "" }.buttonStyle(PillStyle())
            TextField(regex ? "输入正则表达式" : "输入要屏蔽的词", text: $text)
                .textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(add)
            Button("添加", action: add).buttonStyle(PillStyle(primary: true))
        }
        if !warning.isEmpty { Text(warning).foregroundStyle(.orange) }
        note("选择左侧按钮切换关键词和正则表达式。播放时可在控制栏的弹幕菜单中屏蔽近期发言的用户。")
        ForEach(options.policy.keywords, id: \.self) { entry in
            remove("关键词", entry) { options.policy.keywords.removeAll { $0 == entry } }
        }
        ForEach(options.policy.expressions, id: \.self) { entry in
            remove("正则表达式", entry) { options.policy.expressions.removeAll { $0 == entry } }
        }
        ForEach(options.policy.senders.sorted(), id: \.self) { entry in
            remove("用户", entry) { options.policy.senders.remove(entry) }
        }
    }

    private func note(_ message: String) -> some View {
        Text(message).foregroundStyle(Color.muted).font(.system(size: 26))
    }

    private func add() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 64 else { warning = "请输入 1 至 64 个字符。"; return }
        if regex {
            guard (try? NSRegularExpression(pattern: value)) != nil else { warning = "请检查正则表达式。"; return }
            guard options.policy.expressions.count < 20 else { warning = "最多可添加 20 条正则表达式。"; return }
            if !options.policy.expressions.contains(value) { options.policy.expressions.append(value) }
        } else if !options.policy.keywords.contains(value) { options.policy.keywords.append(value) }
        text = ""
        warning = ""
    }

    private func remove(_ title: String, _ entry: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 25) {
            Button("移除", action: action).buttonStyle(PillStyle(compact: true))
            note(title)
            Text(entry).lineLimit(1)
        }
    }

    private func toggle(_ title: String, _ path: WritableKeyPath<CommentPolicy, Bool>) -> some View {
        let on = options.policy[keyPath: path]
        return Button { options.policy[keyPath: path].toggle() } label: {
            Label(title, systemImage: on ? "checkmark.circle.fill" : "circle")
        }.buttonStyle(PillStyle(selected: on, compact: true))
        .accessibilityIdentifier("filter." + title)
        .accessibilityValue(on ? "已开启" : "已关闭")
    }

    private func choices(_ label: String, _ path: WritableKeyPath<CommentPolicy, Int>,
                         _ numbers: [Int], _ suffix: String = "") -> some View {
        HStack(spacing: 14) {
            Text(label).font(.system(size: 28, weight: .semibold)).frame(width: 165, alignment: .leading)
            ForEach(numbers, id: \.self) { value in
                Button(String(value) + suffix) { options.policy[keyPath: path] = value }
                    .buttonStyle(PillStyle(selected: options.policy[keyPath: path] == value, compact: true))
            }
        }.focusSection()
    }
}
