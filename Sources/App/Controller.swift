import Foundation

/// Glue: Audirvana events/polls → PresenceBuilder → Discord IPC. Main-thread confined.
final class Controller {
    private let config: AppConfig
    private let audirvana: AudirvanaClient
    private let discord: DiscordIPC
    private let art: ArtworkResolver
    private let artQueue = DispatchQueue(label: "xyz.daemon-sec.audirvana-rpc.art", qos: .utility)

    private var lastSnapshot: PlayerSnapshot?
    private var currentArt: String?? = nil          // nil = unknown/in flight, .some(nil) = none, .some(url)
    private var artKey: String?
    private var lastSent: DiscordActivity? = nil
    private var lastSentWasClear = true
    private var everSent = false
    private var lastSendAt = Date.distantPast
    private var pendingSend: DispatchWorkItem?
    private var pauseClearWork: DispatchWorkItem?
    private var pausedSince: Date?
    private var isArRPC = false
    private var permissionProblem = false
    private var preflightInFlight = false
    private var reconnectDelay: TimeInterval = 5
    private var reconnectWork: DispatchWorkItem?
    private var pollTimer: DispatchSourceTimer?

    static let minSendInterval: TimeInterval = 2
    static let timestampTolerance: Int64 = 2000  // ms of jitter that does not warrant a re-send

    init(config: AppConfig, audirvana: AudirvanaClient, discord: DiscordIPC, art: ArtworkResolver) {
        self.config = config; self.audirvana = audirvana; self.discord = discord; self.art = art
    }

    func start() {
        discord.onReady = { [weak self] isArRPC, _ in
            DispatchQueue.main.async { guard let self = self else { return }
                self.isArRPC = isArRPC; self.reconnectDelay = 5
                self.lastSent = nil; self.lastSentWasClear = true; self.everSent = false   // force re-send
                self.render(force: true)
            }
        }
        discord.onDisconnect = { [weak self] in
            DispatchQueue.main.async { self?.scheduleReconnect() }
        }
        audirvana.start(
            onPlayerStatus: { [weak self] status, url in
                Log.d("Audirvana event: \(status) \(url ?? "")")
                self?.refresh(reason: "event \(status)")
            },
            onLaunch: { [weak self] in
                Log.i("Audirvana launched")
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.arm(); self?.refresh(reason: "launch") }
            },
            onTerminate: { [weak self] in
                Log.i("Audirvana quit")
                self?.lastSnapshot = nil; self?.pausedSince = nil
                self?.render(force: true)
            })

        connectDiscord()
        if audirvana.isRunning { arm(); refresh(reason: "startup") }
        else { Log.i(audirvana.isInstalled ? "Audirvana not running — idle until it launches" : "Audirvana Studio not installed!") }

        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + config.pollIntervalSec, repeating: config.pollIntervalSec, leeway: .seconds(1))
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        pollTimer = t
    }

    func shutdown() {
        pendingSend?.cancel()
        if discord.isConnected { discord.setActivity(nil) }
        discord.close()
    }

    // MARK: Discord connection

    private func connectDiscord() {
        reconnectWork?.cancel(); reconnectWork = nil
        if discord.connect() { return }
        Log.d("Discord not reachable (no IPC socket) — retry in \(Int(reconnectDelay))s")
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        reconnectWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.connectDiscord() }
        reconnectWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + reconnectDelay, execute: w)
        reconnectDelay = min(reconnectDelay * 2, 60)
    }

    // MARK: Audirvana

    private func arm() {
        switch audirvana.armEvents() {
        case .success: Log.i("Audirvana push events armed (TrackChanged)")
        case .failure(let e): handleAudirvanaError(e)
        }
    }

    private func poll() {
        guard audirvana.isRunning else { return }
        if lastSnapshot == nil || lastSnapshot?.state != .stopped { refresh(reason: "poll") }
    }

    private func refresh(reason: String) {
        guard audirvana.isRunning else {
            if lastSnapshot != nil { lastSnapshot = nil; render(force: true) }
            return
        }
        switch audirvana.snapshot() {
        case .success(let snap):
            if permissionProblem { Log.i("Apple Events permission OK now"); permissionProblem = false }
            handle(snap, reason: reason)
        case .failure(let e):
            handleAudirvanaError(e)
        }
    }

    private func handleAudirvanaError(_ e: AudirvanaError) {
        switch e {
        case .notPermitted:
            if !permissionProblem {
                permissionProblem = true
                Log.e("macOS denied Automation access to Audirvana Studio (-1743). Approve 'audirvana-rpc' under System Settings › Privacy & Security › Automation › Audirvana Studio. Requesting permission now…")
            }
            requestPermission()
        case .notRunning:
            if lastSnapshot != nil { lastSnapshot = nil; render(force: true) }
        case .notInstalled:
            Log.e("\(e)")
        case .scriptError:
            Log.w("\(e)")
        }
    }

    private func requestPermission() {
        guard !preflightInFlight else { return }
        preflightInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let st = self.audirvana.preflightAutomationPermission(ask: true)   // blocks while prompt is shown
            DispatchQueue.main.async {
                self.preflightInFlight = false
                Log.i("Automation preflight result: \(st == 0 ? "granted" : "status \(st)")")
                if st == 0 { self.permissionProblem = false; self.arm(); self.refresh(reason: "permission granted") }
                else { DispatchQueue.main.asyncAfter(deadline: .now() + 60) { self.refresh(reason: "permission retry") } }
            }
        }
    }

    private func handle(_ snap: PlayerSnapshot, reason: String) {
        let prev = lastSnapshot
        var force = false

        if snap.track?.url != prev?.track?.url || snap.track?.title != prev?.track?.title {
            Log.i("track: \(snap.state.rawValue) — \(snap.track.map { "\($0.artist) – \($0.title) [\($0.album)]" } ?? "none") (\(reason))")
            pausedSince = nil
            startArtLookup(for: snap.track)
        } else if snap.state != prev?.state {
            Log.i("state: \(snap.state.rawValue) (\(reason))")
        }

        if snap.state == .paused && prev?.state != .paused { pausedSince = snap.takenAt; schedulePauseClear() }
        if snap.state != .paused { pausedSince = nil; pauseClearWork?.cancel() }

        if let p = prev, p.state == .playing, snap.state == .playing, p.track?.url == snap.track?.url,
           PositionTracker.needsResync(lastPos: p.positionSec, lastAt: p.takenAt, newPos: snap.positionSec, newAt: snap.takenAt) {
            Log.i("seek detected (\(Int(p.positionSec))s → \(Int(snap.positionSec))s)")
            force = true
        }

        lastSnapshot = snap
        render(force: force)
    }

    private func startArtLookup(for track: TrackInfo?) {
        guard let t = track, !(t.artist.isEmpty && t.album.isEmpty && t.title.isEmpty) else {
            currentArt = .some(nil); artKey = nil; return
        }
        let key = ArtCacheStore.key(artist: t.artist, album: t.album.isEmpty ? t.title : t.album)
        if artKey == key, currentArt != nil { return }
        artKey = key
        currentArt = nil
        artQueue.async { [weak self] in
            guard let self = self else { return }
            let url = self.art.resolve(artist: t.artist, album: t.album, title: t.title, localArtwork: {
                // AppleScript must run on the main thread; only reached if online lookup failed
                var jpeg: Data?
                DispatchQueue.main.sync { jpeg = self.audirvana.artworkJPEG(maxPixel: 600) }
                return jpeg
            })
            DispatchQueue.main.async {
                guard self.artKey == key else { return }
                self.currentArt = .some(url)
                self.render(force: false)
            }
        }
    }

    private func schedulePauseClear() {
        pauseClearWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.render(force: false) }
        pauseClearWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + config.pauseClearAfterSec + 1, execute: w)
    }

    // MARK: presence

    private var options: PresenceOptions {
        var o = PresenceOptions()
        o.clientName = config.clientName
        o.statusDisplay = config.statusDisplay
        switch config.sendName { case .always: o.includeName = true; case .never: o.includeName = false; case .auto: o.includeName = isArRPC }
        return o
    }

    private func desiredActivity() -> DiscordActivity? {
        guard let snap = lastSnapshot else { return nil }
        if snap.state == .paused, let since = pausedSince, Date().timeIntervalSince(since) > config.pauseClearAfterSec { return nil }
        return PresenceBuilder.build(snapshot: snap, artURL: currentArt ?? nil, now: snap.takenAt, options: options)
    }

    private func render(force: Bool) {
        let act = desiredActivity()
        if !force && everSent && Controller.equivalent(act, lastSent, bothClear: act == nil && lastSentWasClear) { return }
        scheduleSend(act)
    }

    static func equivalent(_ a: DiscordActivity?, _ b: DiscordActivity?, bothClear: Bool) -> Bool {
        if bothClear { return true }
        guard var x = a, var y = b else { return false }
        let xs = x.timestamps, ys = y.timestamps
        x.timestamps = nil; y.timestamps = nil
        guard x == y else { return false }
        switch (xs, ys) {
        case (nil, nil): return true
        case (let s?, let t?):
            return abs((s.start ?? 0) - (t.start ?? 0)) <= timestampTolerance && abs((s.end ?? 0) - (t.end ?? 0)) <= timestampTolerance
        default: return false
        }
    }

    private func scheduleSend(_ act: DiscordActivity?) {
        pendingSend?.cancel()
        let delay = max(0, Controller.minSendInterval - Date().timeIntervalSince(lastSendAt))
        let w = DispatchWorkItem { [weak self] in self?.send(act) }
        pendingSend = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func send(_ act: DiscordActivity?) {
        pendingSend = nil
        guard discord.isConnected else { Log.d("Discord not connected; will send on READY"); return }
        discord.setActivity(act)
        lastSent = act; lastSentWasClear = act == nil; everSent = true; lastSendAt = Date()
        if let a = act { Log.i("presence → \(a.details ?? "") / \(a.state ?? "")\(a.timestamps == nil ? "" : " ⏱")\(a.assets?.large_image == nil ? "" : " 🖼")") }
        else { Log.i("presence cleared") }
    }
}
