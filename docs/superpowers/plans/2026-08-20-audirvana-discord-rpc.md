# audirvana-discord-rpc Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A launchd-managed Swift daemon that mirrors Audirvana Studio playback to Discord Rich Presence ("Listening to Audirvana" with title/artist/album, cover art, progress bar).

**Architecture:** Pure-logic `Sources/Core` (models, config, normalizer, art parsers, presence builder, IPC frame codec, socket locator, position tracker) compiled together with `Sources/App` (AppleScript client, Discord IPC socket, artwork resolver, controller, CLI) by `swiftc` via a Makefile. Tests are a second `swiftc` product (`Tests/*.swift` + Core) using a tiny assertion runner, because the CLT-only toolchain has no SwiftPM/XCTest.

**Tech Stack:** Swift 6.4 (`swiftc`, Swift 5 language mode), Foundation, AppKit (NSRunningApplication/NSWorkspace), NSAppleScript, DistributedNotificationCenter, POSIX sockets, URLSession, launchd.

**Spec:** `docs/superpowers/specs/2026-08-20-audirvana-discord-rpc-design.md`

## Global Constraints

- Never send an Apple Event unless `NSRunningApplication.runningApplications(withBundleIdentifier: "com.audirvana.Audirvana-Studio")` is non-empty (Apple Events auto-launch the app).
- Binary name `audirvana-rpc`; bundle identifier `xyz.daemon-sec.audirvana-rpc`; LaunchAgent label `xyz.daemon-sec.audirvana-rpc`.
- Embedded Info.plist must contain `NSAppleEventsUsageDescription` and `CFBundleIdentifier`.
- Activity: `type` = 2; timestamps in **milliseconds**; `details`/`state`/`large_text` clamped to 2…128 chars; omit empty fields.
- Default `clientId` = `692960586387947521`; config file `~/.config/audirvana-rpc/config.json`; log `~/Library/Logs/audirvana-rpc.log`; art cache `~/Library/Caches/audirvana-rpc/art-cache.json`.
- Minimum 2 s between SET_ACTIVITY sends; no send when activity unchanged.
- Local artwork is uploaded only as a last resort (`artUpload`, default catbox→litterbox), only the cover JPEG, never metadata. (Constraint relaxed after the first live test; see Addendum.)
- No git commits in this session (user's `commit.gpgsign=true` would block on pinentry); leave the tree staged-free for the user to commit.

---

### Task 1: Build system + test runner skeleton

**Files:**
- Create: `Makefile`, `Info.plist`, `Tests/TestRunner.swift`, `Tests/main.swift`, `Sources/Core/Models.swift`, `Sources/App/main.swift` (placeholder that prints version), `.gitignore`

**Interfaces:**
- Produces: `make build` → `.build/audirvana-rpc`; `make test` → builds & runs `.build/audirvana-rpc-tests`; `Tests/TestRunner.swift` exposes `func check(_ cond: Bool, _ msg: String, file: String = #file, line: Int = #line)`, `func checkEq<T: Equatable>(_ a: T, _ b: T, _ msg: String, ...)`, `func suite(_ name: String, _ body: () throws -> Void)`, `func finish() -> Never`.
- Produces: `PlayerState` (`stopped/playing/paused`, `init?(enumCode: UInt32)`, `init?(name: String)`), `TrackInfo`, `PlayerSnapshot`.

- [x] **Step 1: Write the failing test** (`Tests/main.swift`)

```swift
import Foundation
suite("Models") {
    checkEq(PlayerState(enumCode: 0x6B505350 /* 'kPSP' */), .playing, "kPSP → playing")
    checkEq(PlayerState(enumCode: 0x6B505353 /* 'kPSS' */), .stopped, "kPSS → stopped")
    checkEq(PlayerState(enumCode: 0x6B505370 /* 'kPSp' */), .paused, "kPSp → paused")
    checkEq(PlayerState(name: "Playing"), .playing, "name → playing")
    checkEq(PlayerState(enumCode: 0), nil, "unknown code → nil")
}
finish()
```

- [x] **Step 2: Run `make test` → fails to compile (PlayerState undefined).**
- [x] **Step 3: Implement `Sources/Core/Models.swift`**

```swift
import Foundation
public enum PlayerState: String, Equatable { case stopped = "Stopped", playing = "Playing", paused = "Paused"
    public init?(enumCode: UInt32) { switch enumCode { case 0x6B505353: self = .stopped; case 0x6B505350: self = .playing; case 0x6B505370: self = .paused; default: return nil } }
    public init?(name: String) { self.init(rawValue: name) }
}
public struct TrackInfo: Equatable { public var title, artist, album: String; public var durationSec: Int; public var url: String }
public struct PlayerSnapshot: Equatable { public var state: PlayerState; public var track: TrackInfo?; public var positionSec: Double; public var takenAt: Date }
```

- [x] **Step 4: `make test` → `ALL PASSED`.**

### Task 2: Config

**Files:** Create `Sources/Core/Config.swift`; append tests to `Tests/main.swift`.

**Interfaces:** `AppConfig: Codable, Equatable` with fields `clientId: String`, `clientName: String`, `sendName: SendNameMode (auto|always|never)`, `statusDisplay: StatusDisplay (name=0|state=1|details=2)`, `pollIntervalSec: Double`, `pauseClearAfterSec: Double`, `itunesCountry: String`, `artProviders: [String]`, `logLevel: String`; `static let defaults`; `static func load(jsonData: Data?) throws -> AppConfig` (nil/empty → defaults; partial JSON overrides only given keys).

- [x] Test: `AppConfig.load(jsonData: nil) == .defaults`; `load("{\"clientId\":\"1\",\"statusDisplay\":\"state\"}")` → clientId "1", statusDisplay .state, pollIntervalSec 15.
- [x] Implement with `init(from:)` using `decodeIfPresent` and defaults. Make `StatusDisplay: String, Codable` with `var discordValue: Int`.
- [x] `make test` passes.

### Task 3: Normalizer + similarity

**Files:** Create `Sources/Core/Normalize.swift`; tests.

**Interfaces:** `enum MetadataNormalizer { static func normalize(_ s: String) -> String; static func stripQualifiers(_ s: String) -> String; static func primaryArtist(_ s: String) -> String }`, `enum Similarity { static func ratio(_ a: String, _ b: String) -> Double /* 0…1 */ }`.

- [x] Tests:
```swift
checkEq(MetadataNormalizer.normalize("Admiral Fell Promises (Remastered 2015)"), "admiral fell promises", "strip remaster")
checkEq(MetadataNormalizer.normalize("Ænima [Deluxe Edition]"), "aenima", "diacritics+deluxe")
checkEq(MetadataNormalizer.normalize("Song (feat. X)"), "song", "feat")
checkEq(MetadataNormalizer.primaryArtist("Sun Kil Moon feat. Someone"), "Sun Kil Moon", "primary artist")
check(Similarity.ratio("admiral fell promises", "admiral fell promises") == 1.0, "identical")
check(Similarity.ratio("in rainbows", "in rainbows disk 2") > 0.7, "substring-ish")
check(Similarity.ratio("abc", "xyz") < 0.2, "different")
```
- [x] Implement: lowercase → `applyingTransform(.stripDiacritics)` → replace "æ"→"ae","ø"→"o","ß"→"ss" → remove `\s*[\(\[][^\)\]]*(remaster|deluxe|edition|version|explicit|bonus|anniversary|expanded|reissue|re-issue|mono|stereo|live|feat\.?|ft\.?|featuring|with)[^\)\]]*[\)\]]` (case-insensitive) → remove `\s*-\s*\d{4}\s*(digital\s*)?remaster(ed)?.*$` → remove `\s*(feat\.?|ft\.?|featuring)\s.*$` → remove `\s*(disc|disk|cd)\s*\d+.*$` → collapse whitespace/punct. Similarity: token-sort, Levenshtein ratio `1 - dist/max(len)`, combined with token-set Jaccard: `max(levRatio, jaccard)`.
- [x] `make test` passes.

### Task 4: Art parsers + cache store

**Files:** Create `Sources/Core/ArtMatch.swift`; tests with inline fixture JSON.

**Interfaces:** `struct ArtCandidate: Equatable { var url: String; var artist: String; var album: String; var score: Double; var provider: String }`; `enum ArtScorer { static func score(artist:album:candArtist:candAlbum:) -> Double; static let acceptThreshold = 0.80 }`; `enum ITunesParser { static func bestMatch(data: Data, artist: String, album: String) -> ArtCandidate? }` (rewrites `100x100bb` → `600x600bb`; handles entity=album `collectionName` and entity=song `trackName`+`collectionName`); `enum DeezerParser { static func bestMatch(data: Data, artist: String, album: String) -> ArtCandidate? }` (uses `cover_xl`, checks `error` key); `final class ArtCacheStore { init(fileURL: URL); func get(artist:album:) -> String?? /* .some(nil) = known-miss */; func put(artist:album:url: String?); static func key(artist:album:) -> String }`.

- [x] Tests: iTunes fixture with two results (wrong artist first) → picks correct, URL contains `600x600bb`; Deezer fixture → `cover_xl`; Deezer `{"error":{"code":4}}` → nil; cache put/get round trip in a temp dir; negative cache.
- [x] Implement with `JSONSerialization`.
- [x] `make test` passes.

### Task 5: Presence builder

**Files:** Create `Sources/Core/PresenceBuilder.swift`; tests.

**Interfaces:**
```swift
public struct DiscordActivity: Codable, Equatable {
  public struct Timestamps: Codable, Equatable { public var start: Int64?; public var end: Int64? }
  public struct Assets: Codable, Equatable { public var large_image: String?; public var large_text: String?; public var small_image: String?; public var small_text: String? }
  public var name: String?; public var type: Int; public var details: String?; public var state: String?
  public var timestamps: Timestamps?; public var assets: Assets?; public var status_display_type: Int?
}
public struct PresenceOptions: Equatable { public var clientName = "Audirvana"; public var includeName = false; public var statusDisplay: StatusDisplay = .name; public var pausedPrefix = "⏸ " }
public enum PresenceBuilder {
  public static func build(snapshot: PlayerSnapshot, artURL: String?, now: Date, options: PresenceOptions) -> DiscordActivity?
  public static func clampField(_ s: String) -> String?   // nil if empty; pad to ≥2; truncate to 128 with "…"
}
```
- [x] Tests: playing → type 2, details=title, state=artist, timestamps start = now−pos (ms), end = start+duration·1000, assets large_image/large_text; paused → timestamps nil, state "⏸ Artist"; stopped → nil; no track → nil; clamp "X" → "X\u{00A0}", 200-char → 128 ending "…", "" → nil; includeName true → name "Audirvana"; status_display_type mirrors option; artURL nil → assets.large_image nil but large_text still set.
- [x] Implement.
- [x] `make test` passes.

### Task 6: IPC frame codec + socket locator + position tracker

**Files:** Create `Sources/Core/IPCFrame.swift`, `Sources/Core/SocketLocator.swift`, `Sources/Core/PositionTracker.swift`; tests.

**Interfaces:**
```swift
public enum IPCOpcode: UInt32 { case handshake = 0, frame = 1, close = 2, ping = 3, pong = 4 }
public enum IPCFrameCodec {
  public static func encode(op: IPCOpcode, payload: Data) -> Data                  // 8-byte LE header + payload
  public static func decode(buffer: inout Data) -> (op: UInt32, payload: Data)?    // consumes one full frame, else nil
}
public enum DiscordSocketLocator { public static func candidatePaths(env: [String: String], confstrTmp: String?) -> [String] }
public enum PositionTracker { public static func needsResync(lastPos: Double, lastAt: Date, newPos: Double, newAt: Date, tolerance: Double = 3) -> Bool }
```
- [x] Tests: encode→decode round trip; decode on 5-byte buffer → nil & buffer untouched; two frames concatenated → two decodes; locator with TMPDIR only → 10 paths `TMPDIR/discord-ipc-0…9` then `/tmp/...`; XDG first; dedupe; tracker: 10 s later pos +10 → false; pos +40 → true; pos −5 → true.
- [x] Implement.
- [x] `make test` passes.

### Task 7: Logger + AudirvanaClient (App)

**Files:** Create `Sources/App/Log.swift`, `Sources/App/AudirvanaClient.swift`.

**Interfaces:**
```swift
enum LogLevel: Int { case debug, info, warn, error }
enum Log { static var level: LogLevel; static func d/i/w/e(_ msg: @autoclosure () -> String) }
enum AudirvanaError: Error { case notRunning, notPermitted, scriptError(Int, String) }
final class AudirvanaClient {
  static let bundleID = "com.audirvana.Audirvana-Studio"
  var isRunning: Bool
  func snapshot() -> Result<PlayerSnapshot, AudirvanaError>        // batched AppleScript, gated on isRunning
  func armEvents() -> Result<Void, AudirvanaError>                  // set event types reported to TrackChanged
  func preflightAutomationPermission(ask: Bool) -> OSStatus         // AEDeterminePermissionToAutomateTarget
  func start(onPlayerStatus: @escaping (String, String?) -> Void, onLaunch: @escaping () -> Void, onTerminate: @escaping () -> Void)
}
```
- Batched script: `tell application id "com.audirvana.Audirvana-Studio" to get {player state, playing track title, playing track artist, playing track album, playing track duration, player position, playing track url}` → `NSAppleEventDescriptor` list; item 1 `.enumCodeValue` → `PlayerState(enumCode:)`; strings via `.stringValue ?? ""`; duration `.int32Value`; position `.doubleValue`.
- Error dict `NSAppleScriptErrorNumber` == -1743 → `.notPermitted`; -600 → `.notRunning`.
- Observers: `DistributedNotificationCenter.default().addObserver(forName: "com.audirvana.audirvana-plus.playerStatus")` → `(userInfo["PlayerStatus"], userInfo["PlayingTrackURL"])`; `NSWorkspace.shared.notificationCenter` `didLaunchApplicationNotification` / `didTerminateApplicationNotification` filtered by bundle id.
- [x] Manual check via `probe` in Task 10.

### Task 8: DiscordIPC (App)

**Files:** Create `Sources/App/DiscordIPC.swift`.

**Interfaces:**
```swift
final class DiscordIPC {
  init(clientId: String)
  var onReady: ((_ isArRPC: Bool, _ username: String) -> Void)?
  var onDisconnect: (() -> Void)?
  var isConnected: Bool
  func connect() -> Bool                       // try candidate paths; handshake; spawn reader thread
  func setActivity(_ activity: DiscordActivity?) // nil → clear; SET_ACTIVITY with pid + nonce
  func close()
}
```
- POSIX: `socket(AF_UNIX, SOCK_STREAM, 0)`, `sockaddr_un`, `connect`, `write`, reader loop on `Thread` accumulating into `Data` and calling `IPCFrameCodec.decode`; op 1 with `evt == "READY"` → `onReady(data.user.username == "arrpc" || data.user.id == "1045800378228281345", username)`; op 3 PING → reply PONG; EOF/error → `onDisconnect`.
- Payload: `{"cmd":"SET_ACTIVITY","args":{"pid":<getpid()>,"activity":<activity or null>},"nonce":"<UUID>"}` via `JSONEncoder` (`outputFormatting = .sortedKeys`).

### Task 9: ArtworkResolver + Controller (App)

**Files:** Create `Sources/App/ArtworkResolver.swift`, `Sources/App/Controller.swift`.

**Interfaces:**
```swift
final class ArtworkResolver {
  init(config: AppConfig, cacheURL: URL)
  func resolve(artist: String, album: String, title: String) -> String?   // sync, cached; calls iTunes (album then song) then Deezer
}
final class Controller {
  init(config: AppConfig, audirvana: AudirvanaClient, discord: DiscordIPC, art: ArtworkResolver)
  func start()   // registers observers, timers; safe to call once
}
```
- Controller state: `lastSnapshot`, `lastSent: DiscordActivity??`, `lastSendAt`, `pausedSince`, `pendingSend: DispatchWorkItem?`, `isArRPC`.
- Timers (DispatchSourceTimer on a serial queue): poll every `pollIntervalSec` while Audirvana running & state != stopped; Discord reconnect timer (5 s → ×2 → cap 60 s) while disconnected; TCC retry 60 s when `.notPermitted`.
- `refresh(reason:)`: gate on running; `snapshot()`; on track URL change → `art.resolve` (on a background queue, then re-render); build activity with `now`; paused longer than `pauseClearAfterSec` → nil; compare with `lastSent`; schedule send honoring 2 s min interval; resend on READY.
- iTunes URL: `https://itunes.apple.com/search?term=<artist album>&entity=album&media=music&limit=5&country=<cc>`; fallback `entity=song&term=<artist title>`; Deezer `https://api.deezer.com/search/album?q=artist:"<artist>" album:"<album>"&limit=5`. User-Agent `audirvana-rpc/<version> (+https://github.com/DAEMON-404/audirvana-discord-rpc)`. 8 s timeout. Cache misses too.

### Task 10: CLI `main.swift`, Makefile install, launchd, scripts, README

**Files:** Modify `Sources/App/main.swift`; create `launchd/xyz.daemon-sec.audirvana-rpc.plist.in`, `scripts/install.sh`, `scripts/uninstall.sh`, `README.md`, `LICENSE`, `config.example.json`.

- `audirvana-rpc run` (default): load config (`~/.config/audirvana-rpc/config.json`), set log level, build objects, `controller.start()`, `RunLoop.main.run()`. Handle SIGTERM/SIGINT → `discord.setActivity(nil)`, close, exit 0.
- `audirvana-rpc probe`: prints JSON-ish report: Audirvana running?, TCC preflight status, snapshot, Discord socket candidates + which connected + READY identity (arRPC?), art lookup result for current track, built activity. Exit 0.
- `audirvana-rpc version`.
- Makefile: `VERSION`, `build` (swiftc -O, `-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist`, then `codesign -s "$(CODESIGN_IDENTITY)" --identifier xyz.daemon-sec.audirvana-rpc --force`), `test`, `install` (→ `scripts/install.sh`), `uninstall`, `probe`, `clean`.
- `install.sh`: build; `mkdir -p ~/.local/bin ~/.config/audirvana-rpc ~/Library/Logs`; copy binary; write `config.json` from example if missing; render plist (`@BIN@`, `@HOME@`); `launchctl bootout gui/$UID/<label>` (ignore error); `launchctl bootstrap gui/$UID <plist>`; `launchctl kickstart -k`; print `launchctl print` summary + tail of log + TCC hint.
- plist: Label, ProgramArguments [bin, run], RunAtLoad true, KeepAlive {SuccessfulExit false}, ThrottleInterval 10, ProcessType Background, LimitLoadToSessionType Aqua, StandardOutPath/StandardErrorPath `~/Library/Logs/audirvana-rpc.log`, EnvironmentVariables PATH `/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin`.
- README: what it shows, install, Discord application note (default shared "Audirvana" app id; how to create your own at discord.com/developers → General Information → Application ID → config), Equibop/arRPC note, TCC prompt + rebuild re-prompt caveat, troubleshooting (`probe`, log path, `launchctl print gui/$UID/xyz.daemon-sec.audirvana-rpc`), uninstall.

### Task 11: End-to-end verification

- [x] `make test` → ALL PASSED.
- [x] `make build && .build/audirvana-rpc probe` with Audirvana running & playing → snapshot correct, Discord READY (arRPC), art URL found, activity JSON printed.
- [x] `make install` → `launchctl print gui/$UID/xyz.daemon-sec.audirvana-rpc` shows `state = running`; log shows "READY", "SET_ACTIVITY sent".
- [x] Check Discord (Equibop) profile shows Listening to Audirvana with track + art + progress bar; pause → timestamps gone; stop → cleared.
- [x] Document residual manual steps (TCC approval click; optional own Discord app) in final report.


---

### Addendum (executed 2026-08-20)
All tasks done inline; 105 unit checks pass; launchd agent verified live (Equibop/arRPC). Added after first live test: `artUpload` fallback (Audirvana artwork → catbox/litterbox) with cache TTL; `Sources/Core/Multipart.swift`, `AudirvanaClient.artworkJPEG`, `ArtworkResolver.upload`.
