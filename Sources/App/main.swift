import Foundation
import AppKit

// MARK: - paths

let home = FileManager.default.homeDirectoryForCurrentUser
let configDir = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
    ?? home.appendingPathComponent(".config")
let configURL = configDir.appendingPathComponent("audirvana-rpc/config.json")
let cacheURL = home.appendingPathComponent("Library/Caches/audirvana-rpc/art-cache.json")
let userAgent = "audirvana-rpc/\(appVersion) (+https://github.com/DAEMON-404/audirvana-discord-rpc)"

func loadConfig() -> AppConfig {
    do {
        let data = try? Data(contentsOf: configURL)
        let cfg = try AppConfig.load(jsonData: data)
        if data == nil { Log.i("no config at \(configURL.path) — using defaults") }
        return cfg
    } catch {
        Log.e("config \(configURL.path) is invalid (\(error)) — using defaults")
        return .defaults
    }
}

// MARK: - commands

func usage() -> Never {
    print("""
    audirvana-rpc \(appVersion) — Discord Rich Presence for Audirvana Studio

    usage: audirvana-rpc [run]                 run the daemon (foreground; launchd does this)
           audirvana-rpc probe                 one-shot diagnostic report
           audirvana-rpc probe --art ARTIST ALBUM [TITLE]   test the cover-art lookup only
           audirvana-rpc version

    config: \(configURL.path)
    """)
    exit(0)
}

func runDaemon() -> Never {
    let config = loadConfig()
    Log.level = LogLevel(name: config.logLevel)
    Log.i("audirvana-rpc \(appVersion) starting (pid \(getpid())) clientId=\(config.clientId) statusDisplay=\(config.statusDisplay.rawValue)")

    let audirvana = AudirvanaClient()
    let discord = DiscordIPC(clientId: config.clientId)
    let art = ArtworkResolver(config: config, cacheURL: cacheURL, userAgent: userAgent)
    let controller = Controller(config: config, audirvana: audirvana, discord: discord, art: art)

    signal(SIGPIPE, SIG_IGN)
    signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN)
    let sources: [DispatchSourceSignal] = [SIGTERM, SIGINT].map { sig in
        let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        s.setEventHandler {
            Log.i("signal \(sig) — clearing presence and exiting")
            controller.shutdown()
            exit(0)
        }
        s.resume()
        return s
    }
    _ = sources

    controller.start()
    RunLoop.main.run()
    exit(0)
}

func probe(args: [String]) -> Never {
    let config = loadConfig()
    Log.level = .warn
    print("audirvana-rpc \(appVersion) — probe")
    print("config: \(configURL.path) (\(FileManager.default.fileExists(atPath: configURL.path) ? "present" : "absent, defaults"))")
    print("  clientId=\(config.clientId) clientName=\(config.clientName) sendName=\(config.sendName.rawValue) statusDisplay=\(config.statusDisplay.rawValue) poll=\(config.pollIntervalSec)s pauseClear=\(config.pauseClearAfterSec)s art=\(config.artProviders)+upload:\(config.artUpload.rawValue) country=\(config.itunesCountry)")

    let art = ArtworkResolver(config: config, cacheURL: cacheURL, userAgent: userAgent)
    if let i = args.firstIndex(of: "--art"), args.count >= i + 3 {
        let artist = args[i + 1], album = args[i + 2], title = args.count > i + 3 ? args[i + 3] : ""
        print("art lookup for \(artist) – \(album) \(title.isEmpty ? "" : "(\(title))")…")
        Log.level = .debug
        let url = art.resolve(artist: artist, album: album, title: title)
        print("  → \(url ?? "no match")")
        exit(0)
    }

    let audirvana = AudirvanaClient()
    print("\nAudirvana Studio: installed=\(audirvana.isInstalled) running=\(audirvana.isRunning)")
    var snapshot: PlayerSnapshot?
    if audirvana.isRunning {
        let st = audirvana.preflightAutomationPermission(ask: false)
        print("  Automation permission (no prompt): \(st == 0 ? "granted" : st == -1744 ? "not yet asked (-1744) — the daemon will prompt" : "status \(st)")")
        switch audirvana.snapshot() {
        case .success(let s):
            snapshot = s
            print("  state=\(s.state.rawValue) position=\(String(format: "%.1f", s.positionSec))s")
            if let t = s.track { print("  title=\(t.title)\n  artist=\(t.artist)\n  album=\(t.album)\n  duration=\(t.durationSec)s\n  url=\(t.url)") }
            else { print("  (no track)") }
        case .failure(let e):
            print("  snapshot FAILED: \(e)")
            if case .notPermitted = e {
                print("  → approve audirvana-rpc in System Settings › Privacy & Security › Automation › Audirvana Studio")
            }
        }
    }

    print("\nDiscord IPC: candidate sockets present: \(DiscordIPC.existingCandidatePaths())")
    let discord = DiscordIPC(clientId: config.clientId)
    let sem = DispatchSemaphore(value: 0)
    var ready: (Bool, String)?
    discord.onReady = { a, u in ready = (a, u); sem.signal() }
    if discord.connect() {
        _ = sem.wait(timeout: .now() + 4)
        if let r = ready { print("  READY as '\(r.1)'\(r.0 ? " — this is arRPC (Equibop/Vesktop/arrpc); name will be sent explicitly" : " — official Discord client") at \(discord.connectedPath ?? "?")") }
        else { print("  connected to \(discord.connectedPath ?? "?") but no READY within 4 s (wrong/blocked client id?)") }
    } else {
        print("  not connected (Discord/Equibop not running?)")
    }

    if let s = snapshot, let t = s.track {
        print("\nCover art lookup…")
        Log.level = .info
        let url = art.resolve(artist: t.artist, album: t.album, title: t.title, localArtwork: { audirvana.artworkJPEG(maxPixel: 600) })
        Log.level = .warn
        print("  → \(url ?? "no match")")
        var opts = PresenceOptions(); opts.clientName = config.clientName; opts.statusDisplay = config.statusDisplay
        opts.includeName = config.sendName == .always || (config.sendName == .auto && (ready?.0 ?? false))
        if let act = PresenceBuilder.build(snapshot: s, artURL: url, now: s.takenAt, options: opts) {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            print("\nActivity that would be sent:\n" + String(decoding: (try? enc.encode(act)) ?? Data(), as: UTF8.self))
        } else { print("\nActivity: (clear — stopped / nothing playing)") }
    }
    discord.close()
    exit(0)
}

// MARK: - main

let argv = Array(CommandLine.arguments.dropFirst())
switch argv.first ?? "run" {
case "run": runDaemon()
case "probe": probe(args: argv)
case "version", "--version", "-v": print(appVersion); exit(0)
default: usage()
}
