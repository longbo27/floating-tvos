import AVFoundation

@MainActor
func makePlayerItem(for stream: PlayableStream) -> AVPlayerItem {
    // The native player owns streaming, decoding and adaptive forward buffering.
    // Playback uses signed CDN URLs only. Login cookies stay on the API session.
    let asset = AVURLAsset(url: stream.url, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
    return AVPlayerItem(asset: asset)
}

@MainActor
func makePlayer(for stream: PlayableStream) -> AVPlayer {
    AVPlayer(playerItem: makePlayerItem(for: stream))
}
