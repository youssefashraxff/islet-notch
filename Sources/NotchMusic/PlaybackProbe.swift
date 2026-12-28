import Foundation

/// Play/pause state of one app, learned outside the adapter's event stream.
struct PlaybackReport: Sendable {
    var bundleID: String
    var title: String?
    var isPlaying: Bool
    var elapsed: Double? // seconds, right now; nil if unknown
}

/// Finds out whether an app is really playing. The adapter's stream only changes its `playing` value when
/// macOS sends one particular event, so a missed event would leave the island stuck until the next one.
enum PlaybackProbe {
    /// Apps that announce play and pause themselves, the moment it happens.
    static let announcements: [(name: String, bundleID: String)] = [
        ("com.apple.Music.playerInfo", "com.apple.Music"),
        ("com.spotify.client.PlaybackStateChanged", "com.spotify.client"),
    ]

    static func report(bundleID: String, userInfo: [AnyHashable: Any]?) -> PlaybackReport? {
        guard let state = userInfo?["Player State"] as? String else { return nil }
        return PlaybackReport(
            bundleID: bundleID,
            title: userInfo?["Name"] as? String,
            isPlaying: state == "Playing",
            elapsed: (userInfo?["Playback Position"] as? NSNumber)?.doubleValue)
    }

    private static let queue = DispatchQueue(label: "Islet.PlaybackProbe", qos: .utility)

    /// Asks macOS for the current state of an app's track. nil if it couldn't be read.
    static func ask(_ bundleID: String, title: String, adapter: AdapterPaths) async -> PlaybackReport? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: read(bundleID, title: title, adapter: adapter)) }
        }
    }

    private static func read(_ bundleID: String, title: String, adapter: AdapterPaths) -> PlaybackReport? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [adapter.script.path, adapter.framework.path,
                       "get", "--bundle-id=\(bundleID)", "--micros", "--no-artwork"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let players = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }

        // An app can have several players, so pick the one with this track.
        guard let player = players.first(where: { $0["title"] as? String == title }),
              let playing = player["playing"] as? Bool else { return nil }
        return PlaybackReport(bundleID: bundleID, title: title, isPlaying: playing, elapsed: nil)
    }
}
