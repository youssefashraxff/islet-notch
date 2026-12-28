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
for t in [6.0, 12.0] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated { print(now(), "CLICK"); service.togglePlayPause() } } }
DispatchQueue.main.asyncAfter(deadline: .now() + 18) { _ = bag; MainActor.assumeIsolated { service.stop() }; exit(0) }
NSApplication.shared.run()
}
