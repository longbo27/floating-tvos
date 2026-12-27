import SwiftUI
import CoreImage.CIFilterBuiltins

struct AccountView: View {
    @EnvironmentObject private var state: AppState
    @Binding var profile: AccountProfile?
    @Binding var error: String?
    @Binding var showLogin: Bool
    @State private var confirmLogout = false
    @State private var busy = false

    private var signedIn: Bool { profile != nil || state.accountHistory.signedIn }

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            Text("我的").font(.system(size: 48, weight: .bold))
            HStack(spacing: 38) {
                Group {
                    if let avatar = profile?.avatar {
                        Cover(url: avatar)
                    } else {
                        Image(systemName: "person.fill")
                            .font(.system(size: 66))
                            .foregroundStyle(Color.mintLight)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.mintLight.opacity(0.10))
                    }
                }
                .frame(width: 148, height: 148)
                .clipShape(Circle())
                .overlay(Circle().stroke(.white.opacity(0.13), lineWidth: 2))

                VStack(alignment: .leading, spacing: 14) {
                    Text(profile?.name ?? (signedIn ? "哔哩哔哩账号" : "游客模式"))
                        .font(.system(size: 47, weight: .bold)).lineLimit(1)
                    Text(error ?? (signedIn ? "正在使用你的哔哩哔哩账号。" : "用手机扫码，在这台 Apple TV 上登录哔哩哔哩。"))
                        .font(.system(size: 27)).foregroundStyle(Color.muted).lineLimit(2)
                }
                Spacer(minLength: 0)
                if busy {
                    ProgressView()
                } else if signedIn {
                    if error != nil {
                        Button("重试") { update(signOut: false) }.buttonStyle(PillStyle())
                    }
                    Button("退出登录") { confirmLogout = true }
                        .buttonStyle(PillStyle())
                        .accessibilityIdentifier("account.logout")
                } else {
                    Button { showLogin = true } label: {
                        Label("扫码登录", systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(PillStyle(primary: true))
                    .accessibilityIdentifier("account.login")
                }
            }
            .padding(54)
            .background(
                LinearGradient(colors: [.mintLight.opacity(0.11), .white.opacity(0.045)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 34)
            )
            .overlay(RoundedRectangle(cornerRadius: 34).strokeBorder(.white.opacity(0.10)))
            .focusSection()

            Text("播放设置").font(.system(size: 35, weight: .bold)).padding(.top, 20)
            HStack(spacing: 28) {
                NavigationLink(destination: DanmakuSettingsView()) {
                    Label("弹幕设置", systemImage: "text.bubble")
                }
                .buttonStyle(PillStyle())
                .accessibilityIdentifier("account.danmaku")
                Button {
                    state.enhancementEnabled.toggle()
                } label: {
                    Label(state.enhancementEnabled ? "AI 超分 · 自动" : "AI 超分 · 关闭",
                          systemImage: state.enhancementEnabled ? "sparkles.tv.fill" : "tv")
                }
                .buttonStyle(PillStyle(selected: state.enhancementEnabled))
                .accessibilityIdentifier("account.upscale")
                .accessibilityValue(state.enhancementEnabled ? "已开启" : "已关闭")
            }
            // Span the login button's horizontal position so Down can enter this row.
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
            Text("支持的 720P 及以下视频可用 AI 超分，1080P 可用 MetalFX。设备不支持或负载高时保留原画。")
                .font(.system(size: 26)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)

            Label("登录后可从「历史」接着看手机上的投稿。电视播放进度和「稍后再看」保存在本机。", systemImage: "appletv")
                .font(.system(size: 26)).foregroundStyle(Color.muted).padding(.top, 22)
        }
        .padding(.horizontal, 92).padding(.top, 42)
        .confirmationDialog("退出这台 Apple TV 上的登录？本机观看记录会保留。", isPresented: $confirmLogout,
                            titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { update(signOut: true) }
            Button("取消", role: .cancel) {}
        }
    }

    private func update(signOut: Bool) {
        busy = true
        Task {
            do {
                if signOut {
                    try await BiliAccount.shared.signOut()
                    state.clearAccountHistory()
                    profile = nil
                } else {
                    profile = try await BiliAccount.shared.profile()
                    state.refreshHistory()
                }
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

struct LoginView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var attempt = UUID()
    @State private var challenge: QRLogin?
    @State private var phase = Phase.loading
    @State private var closing = false

    private enum Phase {
        case loading, waiting(CGImage), scanned, retry(String)
    }

    var body: some View {
        ZStack {
            TVBackground()
            HStack(spacing: 130) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 16) {
                        Image("BrandMark").resizable().scaledToFit().frame(height: 40)
                        Text("浮映").font(.system(size: 40, weight: .heavy)).tracking(2)
                    }
                    .padding(.bottom, 54)

                    Text("登录哔哩哔哩").font(.system(size: 69, weight: .bold))
                    VStack(alignment: .leading, spacing: 24) {
                        step(1, "打开手机上的哔哩哔哩 App")
                        step(2, "使用「扫一扫」扫描右侧二维码")
                        step(3, "在手机上确认登录")
                    }
                    .padding(.vertical, 42)

                    Text("浮映是第三方客户端。登录凭据保存在本机钥匙串中，可在「我的」里退出登录。")
                        .font(.system(size: 26)).foregroundStyle(Color.muted).lineSpacing(7)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 26) {
                        if case .retry = phase {
                            Button {
                                phase = .loading
                                attempt = UUID()
                            } label: {
                                Label("刷新二维码", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(PillStyle(primary: true))
                            .accessibilityIdentifier("login.refresh")
                        }
                        Button("取消登录", action: close)
                            .buttonStyle(PillStyle())
                            .accessibilityIdentifier("login.cancel")
                    }.padding(.top, 46)
                }
                .frame(width: 750, alignment: .leading)
                codePanel
            }
            .padding(.horizontal, 92)
        }
        .ignoresSafeArea()
        .onExitCommand(perform: close)
        .onDisappear(perform: invalidate)
        .onChange(of: scene) { _, value in
            if value != .active {
                close()
            } else if !closing {
                attempt = UUID()
            }
        }
        .task(id: attempt) { await login() }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 21) {
            Text(String(number)).font(.system(size: 25, weight: .bold))
                .foregroundStyle(Color.mintLight).frame(width: 43, height: 43)
                .background(Color.mintLight.opacity(0.14), in: Circle())
            Text(text).font(.system(size: 32, weight: .medium))
        }
    }

    private var codePanel: some View {
        VStack(spacing: 32) {
            Group {
                switch phase {
                case .loading:
                    ProgressView().scaleEffect(1.4)
                case .waiting(let image):
                    if scene == .active && !closing {
                        let dimension = CGFloat(image.width) * floor(450 / CGFloat(image.width))
                        Image(decorative: image, scale: 1)
                            .resizable().interpolation(.none)
                            .frame(width: dimension, height: dimension)
                            .frame(width: 530, height: 530)
                            .background(.white, in: RoundedRectangle(cornerRadius: 32))
                            .privacySensitive()
                            .accessibilityHidden(true)
                    }
                case .scanned:
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 138))
                        .foregroundStyle(Color.mintLight)
                case .retry:
                    Image(systemName: "qrcode.viewfinder").font(.system(size: 138))
                        .foregroundStyle(Color.muted)
                }
            }
            .frame(width: 530, height: 530)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 32))
            .shadow(color: .mintLight.opacity(0.12), radius: 55)
            Group {
                switch phase {
                case .loading: Text("正在获取二维码…")
                case .waiting: Text("请用哔哩哔哩 App 扫码")
                case .scanned: Text("已扫码，请在手机上确认登录")
                case .retry(let message): Text(message)
                }
            }
            .font(.system(size: 28, weight: .medium))
            .foregroundStyle(Color.mintLight)
            .multilineTextAlignment(.center)
            .frame(width: 570, height: 86, alignment: .top)
            .accessibilityIdentifier("login.status")
        }
    }

    @MainActor
    private func login() async {
        let id = attempt
        guard !closing, scene == .active else { return }
        let account = BiliAccount.shared
        do {
            let ticket = try await account.beginLogin()
            guard !Task.isCancelled, !closing, id == attempt else {
                await account.cancelLogin(ticket)
                return
            }
            challenge = ticket
            guard let image = Self.render(ticket.url) else { throw AccountError.invalidResponse }
            phase = .waiting(image)
            if TVPlaybackProbe.enabled { print("[TVProbe] waiting-for-scan") }
            while !closing, id == attempt {
                try await Task.sleep(for: .seconds(3))
                let status = try await account.poll(ticket)
                guard !Task.isCancelled, !closing, id == attempt else { return }
                switch status {
                case .waiting: break
                case .scanned: phase = .scanned
                case .confirmed:
                    if TVPlaybackProbe.enabled { print("[TVProbe] scan-confirmed") }
                    close()
                    return
                case .expired:
                    challenge = nil
                    phase = .retry("二维码已过期，请刷新后重试。")
                    return
                }
            }
        } catch {
            guard !Task.isCancelled, !closing, id == attempt else { return }
            if TVPlaybackProbe.enabled { print("[TVProbe] login-failed") }
            if let ticket = challenge { await account.cancelLogin(ticket) }
            challenge = nil
            phase = .retry(error.localizedDescription)
        }
    }

    private func invalidate() {
        closing = true
        phase = .loading
        if let ticket = challenge {
            challenge = nil
            Task { await BiliAccount.shared.cancelLogin(ticket) }
        }
    }

    private func close() {
        invalidate()
        dismiss()
    }

    private static func render(_ url: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage else { return nil }
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(image, from: image.extent)
    }
}
