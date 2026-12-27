import SwiftUI
import ImageIO

/// Downsample off the main actor to avoid decoding dozens of full-resolution covers while scrolling.
private actor Covers {
    static let shared = Covers()
    private let images = NSCache<NSURL, UIImage>()
    private let session: URLSession

    init() {
        images.totalCostLimit = 36 * 1024 * 1024
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 12
        session = URLSession(configuration: config)
    }

    func load(_ original: URL, small: Bool) async -> UIImage? {
        // Request the CDN's thumbnail variant for grid cells. Retain the original URL for detail.
        let canResize = small && original.host?.hasSuffix(".hdslb.com") == true && original.query == nil
        let url = canResize ? URL(string: original.absoluteString + "@640w_360h_1c.webp") ?? original : original
        if let cached = images.object(forKey: url as NSURL) { return cached }
        guard !Task.isCancelled else { return nil }
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            if canResize && !Task.isCancelled { return await load(original, small: false) }
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 960,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        images.setObject(image, forKey: url as NSURL, cost: cg.bytesPerRow * cg.height)
        return image
    }
}

struct Cover: View {
    let url: URL?
    var thumbnail = false
    @State private var bitmap: UIImage?

    var body: some View {
        Color.white.opacity(0.065).overlay {
            if let bitmap {
                Image(uiImage: bitmap).resizable().scaledToFill().transition(.opacity)
            } else {
                Image("BrandMark").resizable().scaledToFit().frame(maxWidth: 68).opacity(0.32)
            }
        }
        .clipped()
        .onDisappear { bitmap = nil }
        .task(id: url) {
            bitmap = nil
            if let url {
                let loaded = await Covers.shared.load(url, small: thumbnail)
                if !Task.isCancelled { bitmap = loaded }
            }
        }
    }
}

struct VideoCard: View {
    @EnvironmentObject private var state: AppState
    let video: Video
    var historyEntry: WatchRecord?

    var body: some View {
        Button {
            if let historyEntry { state.resume(historyEntry) } else { state.path.append(video) }
        } label: {
            CardFace(video: video, record: historyEntry ?? state.latestRecord(for: video), isHistory: historyEntry != nil)
        }
        .buttonStyle(CardStyle())
        .focusEffectDisabled()
        .accessibilityIdentifier((historyEntry == nil ? "card." : "history.play.") + video.id)
        .accessibilityValue(historyEntry?.positionLabel ?? video.duration.clockText)
        .onPlayPauseCommand {
            if let historyEntry { state.resume(historyEntry) } else { state.play(video) }
        }
    }

    private struct CardStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.78 : 1)
        }
    }

    private struct CardFace: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let video: Video
        let record: WatchRecord?
        let isHistory: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Cover(url: video.cover, thumbnail: true)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if focused {
                            LinearGradient(colors: [.white.opacity(0.18), .clear, .clear],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if isHistory, let record {
                            Text(record.positionLabel).font(.system(size: 21, weight: .bold)).monospacedDigit()
                                .foregroundStyle(Color.night).padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.mintLight, in: RoundedRectangle(cornerRadius: 7)).padding(13)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        let duration = isHistory ? (record?.page.duration ?? video.duration) : video.duration
                        if duration > 0 {
                            Text(duration.clockText)
                                .foregroundStyle(.white)
                                .font(.system(size: 21, weight: .semibold)).monospacedDigit()
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 7))
                                .padding(13)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let record {
                            GeometryReader { geo in
                                Color.mintLight.frame(width: geo.size.width * record.progress)
                            }.frame(height: 6)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(focused ? Color.mintLight : .clear, lineWidth: 5).padding(-5)
                    }
                Text(video.title).font(.system(size: 27, weight: .semibold))
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                    .foregroundStyle(focused ? Color.mintLight : .white)
                    .padding(.top, 15)
                HStack(spacing: 12) {
                    if isHistory, let record, !record.page.title.isEmpty && record.page.title != video.title {
                        Text(record.page.title)
                    } else {
                        Text(video.author.isEmpty ? video.bvid : video.author).truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                    if isHistory, let date = record?.watchedAt {
                        Text(date, format: .dateTime.locale(Locale(identifier: "zh_CN")).month().day()).fixedSize()
                    } else if video.views > 0 {
                        Label(video.viewCount, systemImage: "play.rectangle").fixedSize()
                    }
                }
                .lineLimit(1).font(.system(size: 22)).foregroundStyle(Color.muted).padding(.top, 7)
            }
            .rotation3DEffect(.degrees(focused && !reduceMotion ? 3 : 0),
                              axis: (x: 1, y: 0, z: 0), perspective: 0.25)
            .scaleEffect(focused && !reduceMotion ? 1.035 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: focused)
        }
    }
}

struct VideoGrid: View {
    let videos: [Video]
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 34), count: 4),
                  alignment: .leading, spacing: 45) {
            ForEach(videos) { video in VideoCard(video: video) }
        }
        .padding(.horizontal, 92)
        .padding(.vertical, 16)
    }
}
