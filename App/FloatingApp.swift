import SwiftUI
import AVFoundation

@main
struct FloatingApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $state.path) {
                BrowseView()
                    .navigationDestination(for: Video.self) { video in
                        DetailView(video: video)
                    }
            }
            .accessibilityHidden(state.playback != nil || state.liveRoom != nil)
            .fullScreenCover(item: $state.playback) { request in
                PlaybackView(request: request)
            }
            .fullScreenCover(item: $state.liveRoom) { room in
                LivePlayerView(room: room)
            }
            .environmentObject(state)
            .preferredColorScheme(.dark)
            .tint(.mintLight)
            .onAppear {
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            }
        }
    }
}

struct PlaybackRequest: Identifiable {
    let id = UUID()
    let video: Video
    let page: VideoPage?
    let position: Int
}

@MainActor
final class AppState: ObservableObject {
    @Published var path: [Video] = []
    @Published var playback: PlaybackRequest?
    @Published var liveRoom: LiveRoom?
    @Published var accountHistory = AccountHistory()
    var historyRequest: Task<Void, Never>?
    @Published var enhancementEnabled: Bool {
        didSet { defaults.set(enhancementEnabled, forKey: VideoEnhancement.preference) }
    }
    @Published var minimumMinutes: Int {
        didSet { defaults.set(minimumMinutes, forKey: "recommendation.minimumMinutes") }
    }
    @Published var library: LocalLibrary {
        didSet {
            guard oldValue != library, let data = try? JSONEncoder().encode(library) else { return }
            defaults.set(data, forKey: "library.v1")
        }
    }
    private let defaults: UserDefaults

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITesting") {
            let suite = "com.longbo.Floating.uitest"
            let testStore = UserDefaults(suiteName: suite)!
            testStore.removePersistentDomain(forName: suite)
            defaults = testStore
        } else {
            defaults = .standard
        }
        #else
        defaults = .standard
        #endif
        let stored = defaults.object(forKey: VideoEnhancement.preference) as? Bool
        enhancementEnabled = VideoEnhancement.forced ?? stored ?? true
        let savedMinimum = defaults.integer(forKey: "recommendation.minimumMinutes")
        minimumMinutes = LongForm.thresholds.contains(savedMinimum) ? savedMinimum : LongForm.defaultMinutes
        library = defaults.data(forKey: "library.v1").flatMap {
            try? JSONDecoder().decode(LocalLibrary.self, from: $0)
        } ?? LocalLibrary()
    }

    func play(_ video: Video, page: VideoPage? = nil, restart: Bool = false) {
        let previous = latestRecord(for: video, cid: page?.cid)
        let selected = page ?? previous?.page ?? video.firstPage
        let resume = !restart && selected?.cid == previous?.page.cid
        playback = PlaybackRequest(video: video, page: selected, position: resume ? previous?.resumeAt ?? 0 : 0)
    }

    func playLabel(_ video: Video) -> String {
        if let entry = latestRecord(for: video), entry.resumeAt > 0 { return "继续播放" }
        return "立即播放"
    }
}
