import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var state: AppState
    @Binding var showLogin: Bool
    @State private var local = false
    @State private var showClear = false

    private var account: AccountHistory { state.accountHistory }
    private var useAccount: Bool { account.signedIn && !local }
    private var records: [WatchRecord] { useAccount ? account.records : state.library.history }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 20) {
                Text("观看历史").font(.system(size: 46, weight: .bold))
                    .padding(.trailing, 30)
                Button {
                    local = false
                    if account.signedIn { state.refreshHistory() } else { showLogin = true }
                } label: {
                    Label("B 站历史", systemImage: "person.crop.circle")
                }
                .buttonStyle(PillStyle(selected: useAccount, compact: true))
                .accessibilityIdentifier("history.account")
                Button("本机历史") { local = true }
                    .buttonStyle(PillStyle(selected: !useAccount, compact: true))
                    .accessibilityIdentifier("history.local")
                if useAccount {
                    Button { state.refreshHistory() } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PillStyle(compact: true))
                    .accessibilityIdentifier("history.refresh")
                } else if !records.isEmpty {
                    Button("清空本机历史") { showClear = true }.buttonStyle(PillStyle(compact: true))
                }
                Spacer()
            }
            .focusSection().padding(.horizontal, 92)

            if !account.signedIn {
                HStack(spacing: 24) {
                    Image(systemName: "iphone.and.arrow.forward").foregroundStyle(Color.mintLight)
                    Text(account.error ?? "登录和手机相同的 B 站账号，在电视上接着看。")
                    Spacer()
                    Button("扫码登录") { local = false; showLogin = true }
                        .buttonStyle(PillStyle(primary: true, compact: true))
                        .accessibilityIdentifier("history.login")
                }
                .font(.system(size: 28, weight: .medium))
                .padding(28)
                .background(Color.mintLight.opacity(0.08), in: RoundedRectangle(cornerRadius: 22))
                .padding(.horizontal, 92)
            } else {
                Text(useAccount ? "B 站账号观看记录 · 选择视频，从上次观看的分集和时间继续" :
                        "仅显示这台 Apple TV 上的记录，清空不会影响 B 站账号。")
                    .font(.system(size: 26)).foregroundStyle(Color.muted).padding(.horizontal, 92)
            }

            if useAccount, let message = account.error {
                HStack(spacing: 24) {
                    Text(message).font(.system(size: 26)).foregroundStyle(Color.muted)
                    Button("重试") { state.refreshHistory(more: account.loadingMoreFailed) }
                        .buttonStyle(PillStyle(compact: true))
                }.padding(.horizontal, 92)
            }

            if !records.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 34), count: 4),
                          alignment: .leading, spacing: 45) {
                    ForEach(records) { record in
                        VideoCard(video: record.video, historyEntry: record)
                    }
                }.focusSection().padding(.horizontal, 92).padding(.vertical, 16)
            } else if !useAccount || (!account.loading && account.error == nil) {
                StatusPanel(icon: "clock.arrow.circlepath",
                            title: useAccount ? "这页没有可播放的投稿" : "还没有观看记录",
                            message: useAccount ? "可在手机上确认观看历史是否开启，或稍后刷新。" : "开始播放后，可以在这里继续观看。")
            }
            if useAccount {
                if account.loading {
                    ProgressView().frame(maxWidth: .infinity).padding(34)
                } else if account.next != nil && account.error == nil {
                    Button("更早的记录") { state.refreshHistory(more: true) }
                        .buttonStyle(PillStyle()).frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.top, 42)
        .onChange(of: account.session) { _, _ in local = false }
        .confirmationDialog("清空本机的观看历史和播放进度？B 站账号记录会保留。",
                            isPresented: $showClear, titleVisibility: .visible) {
            Button("清空本机历史", role: .destructive) { state.library.clearHistory() }
            Button("取消", role: .cancel) {}
        }
    }
}

/// A single shortcut above long-form recommendations, with the exact playback position visible.
struct ContinueOnTVButton: View {
    @EnvironmentObject private var state: AppState
    let entry: WatchRecord

    var body: some View {
        Button { state.resume(entry) } label: {
            HStack(spacing: 24) {
                Cover(url: entry.video.cover, thumbnail: true)
                    .frame(width: 170, height: 96).clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 8) {
                    Label("接着看", systemImage: "play.fill")
                        .font(.system(size: 23, weight: .bold)).foregroundStyle(Color.mintLight)
                    Text(entry.video.title).font(.system(size: 29, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 36)
                VStack(alignment: .trailing, spacing: 12) {
                    Text(entry.positionLabel + " / " + entry.page.duration.clockText)
                        .font(.system(size: 24, weight: .medium)).monospacedDigit()
                    ProgressView(value: entry.progress).progressViewStyle(.linear).tint(Color.mintLight)
                }.frame(width: 330)
                Image(systemName: "chevron.right").font(.system(size: 24, weight: .bold))
            }
        }
        .buttonStyle(ResumeStyle())
        .accessibilityIdentifier("home.resume")
        .accessibilityValue(entry.positionLabel)
        .onPlayPauseCommand { state.resume(entry) }
    }

    private struct ResumeStyle: ButtonStyle {
        @Environment(\.isFocused) private var focused
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(Color.white)
                .padding(.leading, 13).padding(.vertical, 13).padding(.trailing, 36)
                .background(Color.mintLight.opacity(focused ? 0.15 : 0.07), in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(focused ? Color.mintLight : .white.opacity(0.1), lineWidth: focused ? 4 : 1))
        }
    }
}
