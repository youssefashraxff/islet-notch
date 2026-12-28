import AppKit
import Combine
setvbuf(stdout, nil, _IOLBF, 0)
func now() -> String { String(format: "%.1f", Date().timeIntervalSince1970) }
MainActor.assumeIsolated {
var bag = Set<AnyCancellable>()
let service = NowPlayingService()
service.$info.map { $0.map { "\($0.title) playing=\($0.isPlaying)" } ?? "none" }.removeDuplicates()
    .sink { print(now(), "ISLET", $0) }.store(in: &bag)
service.start()
if CommandLine.arguments.contains("announce") {
    // Spotify-style announcement for an app that isn't the active source must be harmless
    DistributedNotificationCenter.default().postNotificationName(.init("com.spotify.client.PlaybackStateChanged"), object: nil, userInfo: ["Player State": "Paused", "Name": "x"], deliverImmediately: true)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 26) { _ = bag; MainActor.assumeIsolated { service.stop() }; exit(0) }
NSApplication.shared.run()
}
