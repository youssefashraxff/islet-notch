import AppKit
import Combine
import SwiftUI

/// Snapshot of what macOS reports in Control Center's "Now Playing".
struct NowPlayingInfo: Equatable {
    var title: String
    var artist: String
    var album: String
    var appBundleID: String
    var isPlaying: Bool
    var duration: Double      // seconds, 0 if unknown (live streams)
    var elapsed: Double       // seconds, as of `timestamp`
    var timestamp: Date
    var playbackRate: Double

    var trackID: String { "\(title)|\(artist)|\(album)" }

    /// Extrapolates the playhead so the progress bar moves smoothly between updates.
    func currentElapsed(at date: Date = Date()) -> Double {
        var value = elapsed
        if isPlaying {
            value += date.timeIntervalSince(timestamp) * (playbackRate > 0 ? playbackRate : 1)
        }
        value = max(0, value)
        return duration > 0 ? min(value, duration) : value
    }
}

/// One Now Playing report from a single app.
struct SourceSnapshot {
    var info: NowPlayingInfo
    var artworkData: Data?
    var isMusicApp: Bool

    var bundleID: String { info.appBundleID }

    /// Whether the track should still be going, judging by the last report (we stop hearing from an app
    /// once another one becomes the system's Now Playing source).
    func trackStillRunning(at date: Date = Date()) -> Bool {
        guard info.duration > 0 else { return true }
        let rate = info.playbackRate > 0 ? info.playbackRate : 1
        return info.elapsed + date.timeIntervalSince(info.timestamp) * rate < info.duration + 1
    }
}

/// Dedicated music and audio apps, preferred over browsers and video players (#5).
enum MusicApps {
    private static let known: Set<String> = [
        "com.apple.Music", "com.apple.podcasts", "com.apple.iTunes",
        "com.spotify.client", "com.anghami.anghami", "com.anghami.macos",
        "com.deezer.deezer-desktop", "com.tidal.desktop", "com.amazon.music",
        "com.soundcloud.desktop", "com.pandora.desktop", "com.audible.mac",
        "com.overcast.mac", "fm.last.Scrobbler", "com.coppertino.Vox", "com.foobar2000.mac",
        "sh.cider.cider", "sh.cider.genten.mac", "com.youtube.music",
    ]
    private static let prefixes = ["com.anghami.", "com.deezer.", "com.tidal.", "sh.cider."]

    static func contains(_ bundleID: String) -> Bool {
        known.contains(bundleID) || prefixes.contains { bundleID.hasPrefix($0) }
    }

    /// Apps whose playback Islet can control directly with AppleScript when they aren't the active source.
    static func scriptable(_ bundleID: String) -> Bool {
        bundleID == "com.apple.Music" || bundleID == "com.spotify.client"
    }
}

/// MediaRemote command IDs understood by mediaremote-adapter's `send` command.
enum MediaCommand: Int {
    case play = 0, pause = 1, togglePlayPause = 2, stop = 3, next = 4, previous = 5
}

/// Paths to the bundled mediaremote-adapter (Perl script + framework).
struct AdapterPaths {
    let script: URL
    let framework: URL

    static func locate() -> AdapterPaths? {
        let fm = FileManager.default
        var candidates: [AdapterPaths] = []

        // 1. Inside the bundled .app (Scripts/bundle.sh puts them here)
        if let res = Bundle.main.resourceURL, let fw = Bundle.main.privateFrameworksURL {
            candidates.append(AdapterPaths(
                script: res.appendingPathComponent("mediaremote-adapter.pl"),
                framework: fw.appendingPathComponent("MediaRemoteAdapter.framework")))
        }

        // 2. Development: Vendor/MediaRemoteAdapter next to Package.swift
        var dirs: [URL] = []
        if let env = ProcessInfo.processInfo.environment["NOTCHMUSIC_ADAPTER_DIR"] {
            dirs.append(URL(fileURLWithPath: env))
        }
        dirs.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Vendor/MediaRemoteAdapter"))
        if var dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
            for _ in 0..<5 { // .build/<triple>/debug/NotchMusic -> project root
                dirs.append(dir.appendingPathComponent("Vendor/MediaRemoteAdapter"))
                dir.deleteLastPathComponent()
            }
        }
        candidates += dirs.map {
            AdapterPaths(script: $0.appendingPathComponent("mediaremote-adapter.pl"),
                         framework: $0.appendingPathComponent("MediaRemoteAdapter.framework"))
        }

        return candidates.first { fm.fileExists(atPath: $0.script.path) && fm.fileExists(atPath: $0.framework.path) }
    }
}

/// Reads system-wide Now Playing info.
///
/// Since macOS 15.4, `mediaremoted` only answers entitled (Apple-signed) clients, so a normal app
/// can't call MediaRemote.framework directly. mediaremote-adapter works around this by running
/// the query inside `/usr/bin/perl` (an Apple binary) and streaming JSON lines back to us.
@MainActor
final class NowPlayingService: ObservableObject {
    @Published private(set) var info: NowPlayingInfo?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var palette: ArtworkPalette?
    @Published private(set) var appIcon: NSImage?
    @Published private(set) var errorMessage: String?

    /// Fires when a different track starts (used for the Dynamic-Island "peek").
    let trackChanged = PassthroughSubject<Void, Never>()

    private let adapter = AdapterPaths.locate()
    private let perl = URL(fileURLWithPath: "/usr/bin/perl")
    private var process: Process?
    private var buffer = Data()
    private var lastArtworkData: Data?
    private let upscaler = ArtworkUpscaler()
    private var upscaleTask: Task<Void, Never>?
    private var lastBundleID: String?
    private var isStopping = false

    // MARK: Sources (#5)

    /// What macOS currently reports as Now Playing (it only ever reports one app).
    private var active: SourceSnapshot?
    /// Last report from a dedicated music app, kept so a browser tab can't steal the island from it.
    private var lastMusic: SourceSnapshot?
    /// The user paused or skipped the held music app from Islet, so keep holding it while paused.
    private var holdPinned = false
    private var pinTimer: Timer?

    // MARK: Play/pause made outside Islet

    /// `playing` in the stream's last report, before any correction by PlaybackProbe.
    private var lastStreamed: (bundleID: String, isPlaying: Bool)?
    private var probeTimer: Timer?
    private var isProbing = false
    /// When play/pause last changed. A probe started before that is out of date.
    private var playbackChangedAt = Date.distantPast
    private var announcementObservers: [NSObjectProtocol] = []

    /// Apps seen this session, for the Ignore menu.
    @Published private(set) var recentSources: [String] = []

    /// True while Islet shows a music app that isn't macOS's active Now Playing source.
    var isShowingPinnedSource: Bool {
        guard let shown = info?.appBundleID else { return false }
        return shown != active?.bundleID
    }

    // MARK: Lifecycle

    func start() {
        guard process == nil else { return }
        guard let adapter else {
            errorMessage = "Adapter not found. Run Scripts/setup-adapter.sh"
            return
        }
        isStopping = false
        watchPlayback()

        let p = Process()
        p.executableURL = perl
        p.arguments = [adapter.script.path, adapter.framework.path,
                       "stream", "--no-diff", "--micros", "--debounce=60"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice

        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            DispatchQueue.main.async { // FIFO, keeps lines in order
                MainActor.assumeIsolated { self?.consume(chunk) }
            }
        }
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleTermination(status: status) }
            }
        }

        do {
            try p.run()
            process = p
            errorMessage = nil
        } catch {
            errorMessage = "Couldn't launch adapter: \(error.localizedDescription)"
        }
    }

    func stop() {
        isStopping = true
        process?.terminate()
        process = nil
        probeTimer?.invalidate()
        probeTimer = nil
        announcementObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        announcementObservers = []
    }

    private func handleTermination(status: Int32) {
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
        guard !isStopping else { return }
        if status == 0 {
            // Clean exit we didn't ask for: restart shortly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                MainActor.assumeIsolated { self?.start() }
            }
        } else {
            // The adapter docs advise against re-running after a fatal error.
            errorMessage = "Now Playing adapter stopped (code \(status))."
        }
    }

    // MARK: Parsing

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            handle(line: line)
        }
    }

    private func handle(line: Data) {
        guard !line.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = object["payload"] as? [String: Any]
        else { return }
        apply(payload)
    }

    private func apply(_ payload: [String: Any]) {
        let previous = active
        active = Self.snapshot(from: payload)
        // A report that repeats the stream's own last `playing` value carries no news about play/pause,
        // so it mustn't undo what we've learned since.
        if let new = active {
            if let last = lastStreamed, last.bundleID == new.bundleID, last.isPlaying == new.info.isPlaying,
               let previous, previous.bundleID == new.bundleID, previous.info.trackID == new.info.trackID {
                if previous.info.isPlaying != new.info.isPlaying, new.info.timestamp <= previous.info.timestamp {
                    active?.info = previous.info
                }
                active?.info.isPlaying = previous.info.isPlaying
            } else if previous?.info.isPlaying != new.info.isPlaying {
                playbackChangedAt = Date()
            }
            lastStreamed = (new.bundleID, new.info.isPlaying)
        } else {
            lastStreamed = nil
        }
        if active == nil {
            // macOS reports nothing at all, so no music app is playing either.
            lastMusic = nil
            holdPinned = false
        }
        if let active {
            noteSource(active.bundleID)
            if active.isMusicApp {
                lastMusic = active
                holdPinned = false
            }
        }
        refreshDisplayed()
    }

    private static func snapshot(from payload: [String: Any]) -> SourceSnapshot? {
        guard let title = payload["title"] as? String, !title.isEmpty else { return nil }

        func number(_ key: String) -> Double { (payload[key] as? NSNumber)?.doubleValue ?? 0 }

        let playing = (payload["playing"] as? Bool) ?? false
        let bundleID = (payload["parentApplicationBundleIdentifier"] as? String)
            ?? (payload["bundleIdentifier"] as? String) ?? ""
        let timestamp = (payload["timestampEpochMicros"] as? NSNumber)
            .map { Date(timeIntervalSince1970: $0.doubleValue / 1_000_000) } ?? Date()

        let new = NowPlayingInfo(
            title: title,
            artist: payload["artist"] as? String ?? "",
            album: payload["album"] as? String ?? "",
            appBundleID: bundleID,
            isPlaying: playing,
            duration: number("durationMicros") / 1_000_000,
            elapsed: number("elapsedTimeMicros") / 1_000_000,
            timestamp: timestamp,
            playbackRate: (payload["playbackRate"] as? NSNumber)?.doubleValue ?? (playing ? 1 : 0)
        )

        let artworkData = (payload["artworkData"] as? String)
            .flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
        let isMusic = MusicApps.contains(bundleID) || (payload["isMusicApp"] as? Bool ?? false)
        return SourceSnapshot(info: new, artworkData: artworkData, isMusicApp: isMusic)
    }

    // MARK: Following play/pause made outside Islet

    private func watchPlayback() {
        if announcementObservers.isEmpty {
            announcementObservers = PlaybackProbe.announcements.map { name, bundleID in
                DistributedNotificationCenter.default().addObserver(
                    forName: Notification.Name(name), object: nil, queue: .main
                ) { [weak self] note in
                    guard let report = PlaybackProbe.report(bundleID: bundleID, userInfo: note.userInfo) else { return }
                    MainActor.assumeIsolated { self?.follow(report) }
                }
            }
        }
        guard probeTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.probePlayback() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        probeTimer = timer
    }

    private func probePlayback() {
        guard !isProbing, let adapter, let shown = info, !shown.appBundleID.isEmpty else { return }
        isProbing = true
        let started = Date()
        Task { [weak self] in
            let report = await PlaybackProbe.ask(shown.appBundleID, title: shown.title, adapter: adapter)
            guard let self else { return }
            self.isProbing = false
            // Give a change that has just been made time to reach macOS.
            guard let report, started.timeIntervalSince(self.playbackChangedAt) > 1 else { return }
            self.follow(report)
        }
    }

    /// Updates every source we hold for that app, then the island.
    private func follow(_ report: PlaybackReport) {
        func updated(_ source: SourceSnapshot?) -> SourceSnapshot? {
            guard var source, source.bundleID == report.bundleID, source.info.isPlaying != report.isPlaying,
                  report.title == nil || report.title == source.info.title else { return nil }
            source.info.elapsed = report.elapsed ?? source.info.currentElapsed()
            source.info.timestamp = Date()
            source.info.isPlaying = report.isPlaying
            return source
        }
        let newActive = updated(active)
        let newMusic = updated(lastMusic)
        guard newActive != nil || newMusic != nil else { return }
        if let newActive { active = newActive }
        if let newMusic { lastMusic = newMusic }
        playbackChangedAt = Date()
        refreshDisplayed()
    }

    // MARK: Choosing the source to show

    /// Picks what the island shows: the active source unless it's ignored, or a browser/video took over
    /// from a music app that should still be playing.
    private func refreshDisplayed() {
        let ignored = IsletSettings.ignoredApps
        var shown: SourceSnapshot?
        if let active, !ignored.contains(active.bundleID) { shown = active }

        let activeIsMusic = shown?.isMusicApp ?? false
        if !activeIsMusic, let music = lastMusic, music.bundleID != active?.bundleID,
           !ignored.contains(music.bundleID), canHold(music),
           shown == nil || IsletSettings.preferMusicApps {
            shown = music
        }

        display(shown)
        updatePinTimer()
    }

    /// A music app we no longer hear from is still worth showing if it's running and, as far as we
    /// know, still playing (or the user is controlling it from Islet).
    private func canHold(_ music: SourceSnapshot) -> Bool {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: music.bundleID).isEmpty == false
        else { return false }
        if music.info.isPlaying { return music.trackStillRunning() }
        return holdPinned
    }

    /// Re-checks a held source each second, so it's dropped when its track would have ended.
    private func updatePinTimer() {
        if isShowingPinnedSource {
            guard pinTimer == nil else { return }
            pinTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDisplayed() }
            }
        } else {
            pinTimer?.invalidate()
            pinTimer = nil
        }
    }

    private func noteSource(_ bundleID: String) {
        guard !bundleID.isEmpty, bundleID != Bundle.main.bundleIdentifier else { return }
        if let index = recentSources.firstIndex(of: bundleID) {
            if index == 0 { return }
            recentSources.remove(at: index)
        }
        recentSources.insert(bundleID, at: 0)
        if recentSources.count > 12 { recentSources.removeLast() }
    }

    func setIgnored(_ bundleID: String, _ ignore: Bool) {
        var set = IsletSettings.ignoredApps
        if ignore { set.insert(bundleID) } else { set.remove(bundleID) }
        IsletSettings.ignoredApps = set
        refreshDisplayed()
    }

    var preferMusicApps: Bool {
        get { IsletSettings.preferMusicApps }
        set { IsletSettings.preferMusicApps = newValue; refreshDisplayed() }
    }

    private func display(_ snapshot: SourceSnapshot?) {
        guard let snapshot else {
            upscaleTask?.cancel()
            info = nil
            artwork = nil
            lastArtworkData = nil
            palette = nil
            return
        }

        let new = snapshot.info
        let isNewTrack = info?.trackID != new.trackID
        if info != new { info = new }
        updateAppIcon(for: new.appBundleID)

        if let data = snapshot.artworkData {
            if data != lastArtworkData, let image = NSImage(data: data) {
                lastArtworkData = data
                artwork = image
                palette = ArtworkPalette(image: image)
                upscaleArtwork()
            } else if isNewTrack {
                upscaleArtwork() // same cover, but this title may be in the catalog when the last one wasn't
            }
        } else if isNewTrack {
            upscaleTask?.cancel()
            artwork = nil
            lastArtworkData = nil
            palette = nil
        }

        if isNewTrack { trackChanged.send() }
    }

    // MARK: High-resolution artwork

    private static let highResKey = "highResolutionPosters"

    var highResPosters: Bool {
        get { UserDefaults.standard.object(forKey: Self.highResKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.highResKey)
            if newValue {
                upscaleArtwork()
            } else {
                upscaleTask?.cancel()
                artwork = lastArtworkData.flatMap(NSImage.init(data:))
            }
        }
    }

    /// Shows the poster we were given straight away, then swaps in the full cover once it's downloaded.
    private func upscaleArtwork() {
        upscaleTask?.cancel()
        guard highResPosters, let info, let poster = artwork, let data = lastArtworkData,
              upscaler.needsUpscale(info, poster: poster) else { return }
        if let cover = upscaler.cached(info, poster: poster) {
            artwork = cover
            return
        }
        upscaleTask = Task { [weak self, upscaler] in
            let cover = await upscaler.fetch(info, poster: poster, posterData: data)
            guard let self, let cover, !Task.isCancelled, self.lastArtworkData == data else { return }
            self.artwork = cover
        }
    }

    private func updateAppIcon(for bundleID: String) {
        guard bundleID != lastBundleID else { return }
        lastBundleID = bundleID
        appIcon = nil
        // Off the main thread: the system's icon service can take long to answer, which froze the island.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.lastBundleID == bundleID else { return }
                    self.appIcon = icon
                }
            }
        }
    }

    // MARK: Controls

    func send(_ command: MediaCommand) {
        if isShowingPinnedSource, let id = info?.appBundleID {
            // MediaRemote commands go to the active source (the browser), so talk to the music app itself.
            switch command {
            case .next: controlPinned(id, music: "next track", fallbackOpens: true)
            case .previous: controlPinned(id, music: "previous track", fallbackOpens: true)
            case .togglePlayPause: controlPinned(id, music: "playpause", fallbackOpens: true)
            case .play: controlPinned(id, music: "play", fallbackOpens: true)
            case .pause, .stop: controlPinned(id, music: "pause", fallbackOpens: true)
            }
            return
        }
        sendToActive([command])
    }

    /// Sends the first of these commands that the player accepts. The adapter refuses any command the player
    /// doesn't advertise, and many players offer only some of play, pause and toggle. If it refuses them all,
    /// the first one is sent regardless.
    private func sendToActive(_ commands: [MediaCommand], completion: (@MainActor () -> Void)? = nil) {
        guard let adapter, let first = commands.first else { return }
        let attempts = commands.map { ["send", String($0.rawValue)] } + [["send", "--force", String(first.rawValue)]]
        Self.commandQueue.async {
            for arguments in attempts {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
                p.arguments = [adapter.script.path, adapter.framework.path] + arguments
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { continue }
                p.waitUntilExit()
                if p.terminationStatus == 0 { break }
            }
            guard let completion else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion() } }
        }
    }

    private static let commandQueue = DispatchQueue(label: "Islet.Commands", qos: .userInitiated)

    /// Checks that the player really obeyed, and if not, tells Apple Music or Spotify directly.
    private func confirm(playing: Bool, bundleID: String, title: String) {
        guard let adapter, MusicApps.scriptable(bundleID) else { return }
        let requestedAt = playbackChangedAt
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            let report = await PlaybackProbe.ask(bundleID, title: title, adapter: adapter)
            guard let self, let report, report.isPlaying != playing,
                  self.playbackChangedAt == requestedAt else { return }
            self.playbackChangedAt = Date()
            Self.runScript("tell application id \"\(bundleID)\" to \(playing ? "play" : "pause")")
        }
    }

    func togglePlayPause() {
        let pinned = isShowingPinnedSource
        if pinned, let id = info?.appBundleID, !MusicApps.scriptable(id) {
            openSourceApp() // can't control it from here; let the user do it in the app
            return
        }
        if var current = info { // optimistic update so the UI reacts instantly
            current.elapsed = current.currentElapsed()
            current.timestamp = Date()
            current.isPlaying.toggle()
            info = current
            if pinned {
                lastMusic?.info = current
                holdPinned = true // before macOS confirms it, or the island would switch away
            } else {
                active?.info = current
                if lastMusic?.bundleID == current.appBundleID { lastMusic?.info = current }
            }
            playbackChangedAt = Date()
            if !pinned {
                let wanted = current
                sendToActive([wanted.isPlaying ? .play : .pause, .togglePlayPause]) { [weak self] in
                    self?.confirm(playing: wanted.isPlaying, bundleID: wanted.appBundleID, title: wanted.title)
                }
                return
            }
        }
        send(.togglePlayPause)
    }

    func seek(toFraction fraction: Double) {
        guard var current = info, current.duration > 0 else { return }
        let seconds = max(0, min(1, fraction)) * current.duration
        if isShowingPinnedSource {
            guard MusicApps.scriptable(current.appBundleID) else { return }
            current.elapsed = seconds
            current.timestamp = Date()
            info = current
            lastMusic?.info = current
            controlPinned(current.appBundleID, music: "set player position to \(seconds)", fallbackOpens: false)
            return
        }
        current.elapsed = seconds
        current.timestamp = Date()
        info = current
        runOneShot(["seek", String(max(1, Int(seconds * 1_000_000)))])
    }

    /// Controls a held music app that isn't the active Now Playing source. Apple Music and Spotify are
    /// scripted directly; other apps are brought to the front instead.
    private func controlPinned(_ bundleID: String, music command: String, fallbackOpens: Bool) {
        guard MusicApps.scriptable(bundleID) else {
            if fallbackOpens { openSourceApp() }
            return
        }
        holdPinned = true
        Self.runScript("tell application id \"\(bundleID)\" to \(command)")
    }

    private static func runScript(_ source: String) {
        scriptQueue.async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
        }
    }

    private static let scriptQueue = DispatchQueue(label: "Islet.AppleScript")

    func openSourceApp() {
        guard let id = info?.appBundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func runOneShot(_ args: [String]) {
        guard let adapter else { return }
        let p = Process()
        p.executableURL = perl
        p.arguments = [adapter.script.path, adapter.framework.path] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}
