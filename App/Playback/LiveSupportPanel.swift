import SwiftUI
import CoreImage.CIFilterBuiltins

extension LiveSupport {
    var shortTitle: String {
        switch self {
        case .gift: return "送礼"
        case .guardPlan: return "上舰"
        case .message: return "醒目留言"
        }
    }

    var actionID: String {
        switch self {
        case .gift: return "gift"
        case .guardPlan: return "guard"
        case .message: return "message"
        }
    }
}

/// A public Bilibili link, never a login ticket, order or pre-authorized payment.
struct LiveSupportPanel: View {
    let room: LiveRoom
    @Binding var selection: LiveSupport
    let close: () -> Void
    @State private var useRoomLink = false
    @FocusState private var tab: LiveSupport?

    private var directGuard: Bool { selection == .guardPlan && room.hostID != nil && !useRoomLink }
    private var route: LiveSupport { directGuard ? .guardPlan : .gift }
    private var directions: String {
        switch selection {
        case .gift: return "在手机直播间打开礼物栏，选择礼物和数量，核对主播后再送出。"
        case .guardPlan:
            return directGuard ? "在大航海页选择舰长、提督或总督，核对主播、期限和续费方式。"
                               : "在手机直播间打开「大航海」，选择等级并核对期限和续费方式。"
        case .message: return "在手机直播间选择「醒目留言」，填写内容并核对金额。部分房间未开放。"
        }
    }

    var body: some View {
        VStack(spacing: 21) {
            HStack(spacing: 8) {
                ForEach(LiveSupport.allCases) { item in
                    Button(item.shortTitle) {
                        useRoomLink = false
                        selection = item
                    }
                    .buttonStyle(PillStyle(selected: item == selection, compact: true))
                    .focused($tab, equals: item)
                    .accessibilityIdentifier("support." + item.actionID)
                    .accessibilityValue(item == selection ? "已选" : "未选")
                }
            }
            .padding(9).background(.white.opacity(0.045), in: Capsule())
            .focusSection()
            VStack(spacing: 9) {
                Label(directGuard ? "扫码开通大航海" : "扫码进入直播间", systemImage: selection.icon)
                    .font(.system(size: 35, weight: .bold))
                Text("房间 \(String(room.shortID ?? room.id))  ·  \(room.host)")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(Color.mintLight).lineLimit(1).truncationMode(.middle)
            }
            if let url = route.destination(for: room) {
                PublicRoomCode(url: url)
                    .id(url)
                    .accessibilityIdentifier("support.qr")
                    .accessibilityLabel(directGuard ? "哔哩哔哩大航海二维码" : "哔哩哔哩直播间二维码")
            }
            VStack(spacing: 12) {
                Text(directions).font(.system(size: 26, weight: .medium))
                    .lineSpacing(3).frame(minHeight: 83)
                Text("扫码只打开 B 站页面。金额以手机显示为准，电视不会扣款。")
                    .font(.system(size: 23)).foregroundStyle(Color.muted)
            }
            .multilineTextAlignment(.center).frame(maxWidth: 482)
            HStack(spacing: 22) {
                if selection == .guardPlan && room.hostID != nil {
                    Button(useRoomLink ? "大航海码" : "直播间码") { useRoomLink.toggle() }
                        .buttonStyle(PillStyle(compact: true))
                        .accessibilityIdentifier("support.alternate")
                }
                Button("继续观看", action: close)
                    .buttonStyle(PillStyle(primary: true, compact: true))
                    .accessibilityIdentifier("support.close")
            }
            .focusSection()
        }
        .padding(.horizontal, 32)
        .frame(width: 600, height: 950)
        .background(LinearGradient(colors: [Color(red: 0.08, green: 0.19, blue: 0.23), Color.night],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 36))
        .overlay(RoundedRectangle(cornerRadius: 36).strokeBorder(.white.opacity(0.15)))
        .onAppear { tab = selection }
        .onChange(of: room.id) { _, _ in useRoomLink = false }
    }
}

private struct PublicRoomCode: View {
    let url: URL
    @State private var code: CGImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 25).fill(.white)
            if let code {
                let side = CGFloat(code.width) * floor(310 / CGFloat(code.width))
                Image(decorative: code, scale: 1)
                    .resizable().interpolation(.none)
                    .frame(width: side, height: side)
            } else {
                Text("请在手机打开直播间").foregroundStyle(Color.night)
            }
        }
        .frame(width: 368, height: 368)
        .accessibilityElement(children: .ignore)
        .task {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(url.absoluteString.utf8)
            filter.correctionLevel = "M"
            if let output = filter.outputImage {
                code = CIContext(options: [.cacheIntermediates: false]).createCGImage(output, from: output.extent)
            }
        }
    }
}

struct GiftShelf: View {
    let room: LiveRoom
    let isDemo: Bool
    @State private var gifts: [LiveGift] = []
    @State private var loading = true
    @FocusState private var focus: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                Label("礼物预览", systemImage: "gift.fill")
                    .font(.system(size: 25, weight: .semibold)).foregroundStyle(Color.mintLight)
                if let focus, let item = gifts.first(where: { $0.id == focus }) {
                    Text("扫码后，在手机礼物栏选择「\(item.name)」")
                } else {
                    Text(loading ? "正在读取礼物…" : gifts.isEmpty ? "可用礼物请查看手机直播间" : "礼物和数量请在手机选择")
                }
            }.font(.system(size: 23)).foregroundStyle(Color.muted).lineLimit(1)
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(gifts) { gift in
                        VStack(spacing: 7) {
                            if let url = gift.imageURL {
                                Cover(url: url).frame(width: 74, height: 74).clipShape(RoundedRectangle(cornerRadius: 14))
                            } else {
                                Image(systemName: "gift").frame(width: 74, height: 74)
                            }
                            Text(gift.name).font(.system(size: 22, weight: .medium)).lineLimit(1)
                        }
                        .frame(width: 136, height: 126)
                        .background(.white.opacity(focus == gift.id ? 0.15 : 0.055), in: RoundedRectangle(cornerRadius: 20))
                        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(focus == gift.id ? Color.mintLight : .clear, lineWidth: 3))
                        .focusable()
                        .focusEffectDisabled()
                        .focused($focus, equals: gift.id)
                        .accessibilityLabel(gift.name + "，仅供预览")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .frame(height: 174, alignment: .top)
        .task(id: room.id) {
            guard !isDemo else { loading = false; return }
            loading = true
            let choices = try? await LiveGifts.shared.list(roomID: room.id)
            guard !Task.isCancelled else { return }
            gifts = choices ?? []
            loading = false
        }
    }
}
