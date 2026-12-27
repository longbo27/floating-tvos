import SwiftUI

extension Color {
    static let mintLight = Color(red: 0.396, green: 0.957, blue: 0.816)
    static let night = Color(red: 0.030, green: 0.049, blue: 0.078)
    static let muted = Color(red: 0.70, green: 0.75, blue: 0.81)
}

struct TVBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.065, green: 0.13, blue: 0.18), .night],
                       startPoint: .topLeading, endPoint: .center)
            .ignoresSafeArea()
    }
}

struct PillStyle: ButtonStyle {
    var primary = false
    var selected = false
    var compact = false
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 26 : 29, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, compact ? 25 : 34)
            .frame(height: compact ? 58 : 72)
            .foregroundStyle(primary || focused ? Color.night : selected ? Color.mintLight : Color.white)
            .background(primary ? Color.mintLight : focused ? .white : .white.opacity(selected ? 0.16 : 0.105),
                        in: Capsule())
            .overlay {
                if focused && primary {
                    Capsule().strokeBorder(Color.white, lineWidth: 3).padding(-7)
                }
            }
            .shadow(color: focused && primary ? .mintLight.opacity(0.23) : .clear, radius: 20, y: 5)
            .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.98 : focused ? 1.05 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: focused)
    }
}

struct StatusPanel: View {
    var icon = "wifi.exclamationmark"
    let title: String
    var message = ""
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: icon).font(.system(size: 48)).foregroundStyle(Color.mintLight)
            Text(title).font(.system(size: 35, weight: .semibold))
            if !message.isEmpty {
                Text(message).font(.system(size: 27)).foregroundStyle(Color.muted)
                    .multilineTextAlignment(.center).frame(maxWidth: 860)
            }
            if let action {
                Button(action: action) { Label("重新加载", systemImage: "arrow.clockwise") }
                    .buttonStyle(PillStyle(compact: true)).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 55)
    }
}

struct Metadata: View {
    let video: Video

    var body: some View {
        HStack(spacing: 22) {
            if !video.author.isEmpty {
                Label(video.author, systemImage: "person.crop.circle")
            }
            if video.views > 0 {
                Label(video.viewCount + " 播放", systemImage: "play.rectangle")
            }
            if video.duration > 0 {
                Label(video.duration.clockText, systemImage: "clock")
            }
        }
        .lineLimit(1)
        .font(.system(size: 26, weight: .medium))
        .foregroundStyle(.white.opacity(0.86))
    }
}

struct BookmarkButton: View {
    @EnvironmentObject private var state: AppState
    let video: Video
    var body: some View {
        let saved = state.library.contains(video)
        Button {
            state.library.toggle(video)
        } label: {
            Label(saved ? "已添加" : "稍后再看", systemImage: saved ? "checkmark" : "plus")
        }
        .buttonStyle(PillStyle(selected: saved))
        .accessibilityIdentifier("bookmark")
    }
}
