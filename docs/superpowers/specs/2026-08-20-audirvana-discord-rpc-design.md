# audirvana-discord-rpc — Design

Date: 2026-08-20 · Status: approved (autonomous session) · Target: macOS 26.x, Audirvana Studio 3.3.x, Discord (official client or Equibop/Vesktop + arRPC)

## Problem
Audirvana Studio has no Discord Rich Presence. No maintained third-party tool exists (see "Prior art"). Audirvana does not publish to macOS Now Playing, so generic bridges (Music Presence) cannot see it. It *does* expose an AppleScript dictionary and distributed notifications.

## Prior art (researched 2026-08-20)
- TrungNguyen1909/AudirvanaDiscordRPC — 2020, dylib injection into Audirvana Plus, Discord Game SDK, app id `692960586387947521` (Discord application publicly named "Audirvana"). Dead; cannot work on Studio.
- reiserFSs/discord-roon-audirvana-rpc — Apr 2026, Node/JXA 2 s polling, uploads art to public hosts, no launchd, 1 star, no license.
- ungive/discord-music-presence — does not support Audirvana (issue #79 closed: Audirvana doesn't report now-playing).

## Inputs (verified live)
- AppleScript (`Audirvana.sdef`, app name "Audirvana Studio", bundle `com.audirvana.Audirvana-Studio`): read-only `player state` (Stopped/Playing/Paused, enum codes kPSS/kPSP/kPSp), `player position` (s), `playing track title/artist/album/duration/url`, `playing track airfoillogo` (TIFF, 1500×1500), rw `event types reported` (None/TrackChanged/TrackAndPosition). `control type` throws -10000 (unimplemented). One batched `get {…}` ≈ 0.3 s.
- Distributed notifications when `event types reported = TrackChanged`: `com.audirvana.audirvana-plus.playerStatus` userInfo `{PlayerStatus: "Playing"|"Paused"|"Stopped", PlayingTrackURL: String}`. `TrackAndPosition` additionally pushes `…playerPosition {posInSec}` every second (not used; too chatty).
- Caveat: `tell application "Audirvana Studio"` LAUNCHES the app if not running → every Apple Event is gated on `NSRunningApplication`.
- Discord IPC: `$TMPDIR/discord-ipc-0` (Aqua LaunchAgents inherit the same TMPDIR). Served here by arrpc-bun 1.4.0 bundled in Equibop 3.2.2. arRPC: lenient client_id, `...activity` spread after defaults (so `type`, `name`, `status_display_type` pass through), assets resolved client-side by `ApplicationAssetUtils.fetchAssetIds` (https → `mp:external`, requires a real application id or image is silently dropped), closing socket clears presence. Official client: `type` 0/2/3/5 allowed for SET_ACTIVITY (since 2024-07-25), external https image URLs allowed, `status_display_type` + `*_url` fields (2025-07-17), timestamps in ms, start+end → progress bar for Listening.
- TCC: bare Mach-O LaunchAgent must embed Info.plist with `NSAppleEventsUsageDescription` (else silent -1743). Ad-hoc signature ⇒ DR is cdhash ⇒ re-prompt after each rebuild (acceptable; `CODESIGN_IDENTITY` override supported). Pre-flight with `AEDeterminePermissionToAutomateTarget(askUserIfNeeded: true)`.
- Cover art: iTunes Search API (keyless, ~20 req/min, `artworkUrl100` → `600x600bb` rewrite works), Deezer (`cover_xl` 1000×1000, 50 req/5 s, errors arrive as HTTP 200 `{"error":{"code":4}}`). MusicBrainz/CAA slow + UA rules → not used. Last resort (added after first live test: self-released albums miss both): Audirvana's `playing track airfoillogo` TIFF → 600 px JPEG → catbox.moe (permanent; returns 412 "Invalid uploader" from some networks) → litterbox (72 h, cache TTL 70 h). Only the cover image is uploaded; `artUpload: none` disables.

## Architecture
Single Swift executable `audirvana-rpc` (swiftc + Makefile; SPM unusable on CLT-only install).

```
Sources/Core   pure logic, testable, Foundation only
  Models.swift            PlayerState, TrackInfo, PlayerSnapshot
  Config.swift            AppConfig (Codable, defaults, load/merge)
  Normalize.swift         MetadataNormalizer (strip qualifiers, diacritics), Similarity (token ratio)
  ArtMatch.swift          ITunesParser / DeezerParser → best ArtCandidate by score; ArtCacheStore
  PresenceBuilder.swift   DiscordActivity (Codable) + PresenceBuilder.build(snapshot, art, now, options)
  IPCFrame.swift          IPCOpcode, IPCFrameCodec encode/decode (partial-frame safe)
  SocketLocator.swift     DiscordSocketLocator.candidatePaths(env)
  PositionTracker.swift   seek/drift detection
Sources/App    macOS glue
  Log.swift               leveled logger → stderr
  AudirvanaClient.swift   NSRunningApplication gate, NSAppleScript batched read, armEvents, DNC + NSWorkspace observers, TCC preflight
  DiscordIPC.swift        unix socket client, handshake/READY (arRPC detection), setActivity/clear, ping/pong, reconnect
  ArtworkResolver.swift   URLSession GET, provider chain itunes→deezer, cache (~/Library/Caches/audirvana-rpc/art-cache.json)
  Controller.swift        state machine + timers + rate limiting + pause timeout
  main.swift              CLI: run | probe | version
Tests/         custom assertion runner (no XCTest on CLT) → `make test`
launchd/       xyz.daemon-sec.audirvana-rpc.plist.in
scripts/       install.sh / uninstall.sh
```

## Behaviour
- Idle when Audirvana not running (NSWorkspace didLaunch wakes it). On launch/arm: set `event types reported = TrackChanged`.
- On playerStatus notification, or every `pollIntervalSec` (15) while playing: read snapshot; build activity; send if changed (min 2 s between sends). Resync timestamps if position drift > 3 s (seek).
- Playing → type 2 Listening, details=title, state=artist, large_image=art URL (if found), large_text=album, timestamps start/end (ms). Paused → same without timestamps, state prefixed "⏸ "; cleared after `pauseClearAfterSec` (600). Stopped/quit/no track → clear.
- `name` sent when arRPC detected (READY user `arrpc`) or `sendName = always`; omitted on official client (app name shown from application). `status_display_type` from config (`name|state|details`, default `name`).
- Discord not running: retry connect w/ backoff (5 s → 60 s). Socket drop → reconnect; re-send current activity on READY.
- Errors: -1743 → log TCC instructions (System Settings › Privacy & Security › Automation) + retry every 60 s; -600/ not running → idle.

## Config `~/.config/audirvana-rpc/config.json` (all optional)
`clientId` "692960586387947521" · `clientName` "Audirvana" · `sendName` "auto"|"always"|"never" · `statusDisplay` "name"|"state"|"details" · `pollIntervalSec` 15 · `pauseClearAfterSec` 600 · `itunesCountry` "US" · `artProviders` ["itunes","deezer"] · `artUpload` "catbox"|"litterbox"|"none" · `logLevel` "info"

## Testing
- `make test`: Core unit tests (normalizer, similarity, parsers w/ fixture JSON, presence builder incl. pause/stop/clamping, frame codec round-trip + partial frames, socket locator, config merge, position tracker).
- Manual: `audirvana-rpc probe` prints Audirvana snapshot, Discord socket + READY identity, art lookup. Then `make install` → check Discord profile.
