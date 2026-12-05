# audirvana-discord-rpc

Discord Rich Presence for **Audirvana Studio** on macOS — "Listening to Audirvana" with track, artist, album, cover art and a live progress bar.

<p align="center">
  <img src="screenshots/discord-profile-activity.jpg" alt="Discord profile › Activity tab showing Listening to Audirvana with cover art and progress bar" width="720">
</p>
<p align="center">
  <img src="screenshots/discord-profile-popout.jpg" alt="Discord profile popout showing the Audirvana listening card" width="340">
</p>

Works with the official Discord client **and** Equibop / Vesktop / arRPC. Single Swift binary, no runtime dependencies, runs as a per-user LaunchAgent, idles when Audirvana is closed.

## How it works

- Audirvana Studio exposes its player over AppleScript (`player state`, `playing track title/artist/album/duration`, `player position`) and, when asked (`event types reported = TrackChanged`), pushes a distributed notification on every track/state change. The daemon listens for those pushes and does one batched AppleScript read (~0.3 s) per change, plus a 15 s safety poll while playing (catches seeks).
- Presence is sent over Discord's local IPC socket (`$TMPDIR/discord-ipc-N`) as a **Listening** activity (`type: 2`) with millisecond `start`/`end` timestamps → Discord renders the progress bar.
- Cover art: Discord needs a public https URL, so the daemon looks the album up on the **iTunes Search API**, then **Deezer** (both keyless, no account) and fuzzy-matches artist+album. If neither knows the release (self-released, bootleg, obscure), it falls back to **Audirvana's own artwork**: the embedded cover (exposed by Audirvana over AppleScript) is downscaled to a 600 px JPEG and uploaded to catbox.moe (permanent) or litterbox (72 h) and that URL is used. Only the cover image leaves your machine — never track names, files or listening history. Set `"artUpload": "none"` to disable. Results (hits, misses, upload URLs) are cached in `~/Library/Caches/audirvana-rpc/art-cache.json`.
- Paused → timestamps dropped and artist prefixed with ⏸; cleared after 10 min paused (configurable). Stopped / Audirvana quit → presence cleared.

## Install

Requirements: macOS 14+, Xcode Command Line Tools (`swiftc`), Audirvana Studio, Discord or Equibop/Vesktop running.

```sh
git clone https://github.com/DAEMON-404/audirvana-discord-rpc ~/git/audirvana-discord-rpc
cd ~/git/audirvana-discord-rpc
make test        # pure-logic unit tests
make install     # builds, codesigns, installs ~/.local/bin/audirvana-rpc + LaunchAgent, starts it
```

The first time the daemon talks to Audirvana, macOS asks **"audirvana-rpc wants access to control Audirvana Studio"** → *Allow*. (If you miss it: System Settings › Privacy & Security › Automation.) The binary is ad-hoc signed, so macOS forgets the grant when the binary changes — re-approve after each `make install`. Set `CODESIGN_IDENTITY="Apple Development: …"` at build time to get a stable grant.

```sh
audirvana-rpc probe                      # what the daemon sees: Audirvana state, Discord socket/identity, art lookup, activity JSON
tail -f ~/Library/Logs/audirvana-rpc.log
launchctl print gui/$UID/xyz.daemon-sec.audirvana-rpc | grep -E 'state|pid|last exit'
make uninstall                           # stop + remove agent and binary (config kept; scripts/uninstall.sh --purge removes everything)
```

## Configuration — `~/.config/audirvana-rpc/config.json`

Every key is optional (see `config.example.json`):

| key | default | meaning |
|---|---|---|
| `clientId` | `692960586387947521` | Discord application id. The default is a public application named **"Audirvana"** (registered in 2020 by TrungNguyen1909's AudirvanaDiscordRPC). It works out of the box, but it is not yours: if you want control (or it ever disappears), create your own at <https://discord.com/developers/applications> → *New Application* → name it `Audirvana` → copy *Application ID* here. No bot, no OAuth needed. |
| `clientName` | `Audirvana` | Activity name sent explicitly when talking to arRPC (it can't resolve app names reliably) or when `sendName` = `always`. |
| `sendName` | `auto` | `auto` (only for arRPC), `always`, `never`. The official client shows the application's registered name regardless. |
| `statusDisplay` | `name` | What the member-list status line shows: `name` → "Listening to Audirvana", `state` → "Listening to Sun Kil Moon", `details` → "Listening to Half Moon Bay". |
| `pollIntervalSec` | `15` | Safety poll while playing (push events cover track/state changes). |
| `pauseClearAfterSec` | `600` | Clear presence after this long paused. |
| `itunesCountry` | `US` | iTunes storefront for art lookup (affects which releases exist). |
| `artProviders` | `["itunes","deezer","musicbrainz"]` | Order of online cover-art providers; `[]` skips online lookup. `musicbrainz` = MusicBrainz search + Cover Art Archive (archive.org), which covers releases that are not on iTunes/Deezer. |
| `artUpload` | `catbox` | Fallback when online lookup fails: upload Audirvana's embedded cover to `catbox` (permanent, falls back to litterbox), `litterbox` (72 h, re-uploaded when expired) or `none`. |
| `logLevel` | `info` | `debug` / `info` / `warn` / `error`. |

Restart after editing: `launchctl kickstart -k gui/$UID/xyz.daemon-sec.audirvana-rpc`.

## Equibop / Vesktop / arRPC notes

Verified against Equibop 3.2.2 (bundled arrpc-bun 1.4.0): arRPC accepts any client id for the handshake, passes `type`/`name`/`status_display_type` through, and the client resolves https cover URLs via Discord's `fetchAssetIds` — which requires a **real** application id (the default one qualifies); with a bogus id the image is silently dropped. Discord's image proxy does not render `files.catbox.moe` URLs (the card shows a "?" tile), so the catbox upload is a last resort behind the `musicbrainz` provider. The daemon detects arRPC from the READY payload and sends `name` explicitly.

## Build / develop

```
make build     # .build/audirvana-rpc (swiftc -O; Info.plist embedded via -sectcreate; ad-hoc codesign)
make test      # Tests/*.swift + Sources/Core compiled into a tiny runner (no XCTest needed)
make probe     # build + probe
```

Layout: `Sources/Core` = pure logic (models, config, normalizer, art parsers, presence builder, IPC framing, socket locator, seek detection); `Sources/App` = macOS glue (AppleScript client, IPC socket, artwork resolver, controller, CLI); `Tests/` = unit tests; `launchd/` + `scripts/` = install bits.

## Troubleshooting

| symptom | check |
|---|---|
| log says `-1743` / not permitted | Approve in System Settings › Privacy & Security › Automation › audirvana-rpc → Audirvana Studio. `tccutil reset AppleEvents xyz.daemon-sec.audirvana-rpc` to re-prompt. |
| no presence, log says `Discord not reachable` | Discord/Equibop not running, or its IPC socket is elsewhere — `audirvana-rpc probe` lists candidates. |
| presence without cover art | Online lookup failed *and* upload failed/disabled (see log: `art: …`). `audirvana-rpc probe --art "Artist" "Album"` tests the online lookup; `audirvana-rpc probe` while playing also tries the upload path; delete the cache file to retry. |
| Audirvana launched by itself | Should never happen — every Apple Event is gated on the app already running. Please file an issue with the log. |

## License

MIT
