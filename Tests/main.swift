import Foundation

suite("Models") {
    checkEq(PlayerState(enumCode: 0x6B505350 /* 'kPSP' */), .playing, "kPSP → playing")
    checkEq(PlayerState(enumCode: 0x6B505353 /* 'kPSS' */), .stopped, "kPSS → stopped")
    checkEq(PlayerState(enumCode: 0x6B505370 /* 'kPSp' */), .paused, "kPSp → paused")
    checkEq(PlayerState(name: "Playing"), .playing, "name → playing")
    checkEq(PlayerState(enumCode: 0), nil, "unknown code → nil")
}

suite("Config") {
    let d = try AppConfig.load(jsonData: nil)
    checkEq(d, AppConfig.defaults, "nil → defaults")
    checkEq(d.clientId, "692960586387947521", "default clientId")
    checkEq(d.pollIntervalSec, 15, "default poll")
    checkEq(d.statusDisplay, .name, "default statusDisplay")
    let c = try AppConfig.load(jsonData: Data("{\"clientId\":\"1\",\"statusDisplay\":\"state\",\"artProviders\":[\"deezer\"]}".utf8))
    checkEq(c.clientId, "1", "override clientId")
    checkEq(c.statusDisplay, .state, "override statusDisplay")
    checkEq(c.statusDisplay.discordValue, 1, "state → 1")
    checkEq(c.pollIntervalSec, 15, "untouched default survives partial JSON")
    checkEq(c.artProviders, ["deezer"], "override providers")
    checkEq(try AppConfig.load(jsonData: Data("   ".utf8)), AppConfig.defaults, "blank → defaults")
    checkEq(d.artUpload, .catbox, "default artUpload catbox")
    checkEq(try AppConfig.load(jsonData: Data("{\"artUpload\":\"none\"}".utf8)).artUpload, ArtUploadHost.none, "override artUpload none")
}

suite("MultipartForm") {
    let body = MultipartForm.build(boundary: "XYZ", fields: [("reqtype", "fileupload"), ("time", "72h")],
                                   file: (field: "fileToUpload", filename: "cover.jpg", mime: "image/jpeg", data: Data([0xFF, 0xD8, 0xFF])))
    let text = String(decoding: body, as: UTF8.self)
    check(text.hasPrefix("--XYZ\r\nContent-Disposition: form-data; name=\"reqtype\"\r\n\r\nfileupload\r\n"), "first field encoded")
    check(text.contains("--XYZ\r\nContent-Disposition: form-data; name=\"time\"\r\n\r\n72h\r\n"), "second field encoded")
    check(text.contains("Content-Disposition: form-data; name=\"fileToUpload\"; filename=\"cover.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"), "file part header")
    check(text.hasSuffix("\r\n--XYZ--\r\n"), "closing boundary")
    check(body.range(of: Data([0xFF, 0xD8, 0xFF])) != nil, "binary payload intact")
    checkEq(MultipartForm.contentType(boundary: "XYZ"), "multipart/form-data; boundary=XYZ", "content type")
    checkEq(UploadResponseParser.url(from: Data("https://files.catbox.moe/abc.jpg\n".utf8)), "https://files.catbox.moe/abc.jpg", "catbox plain URL response")
    checkEq(UploadResponseParser.url(from: Data("Something went wrong".utf8)), nil, "non-URL response → nil")
}

suite("Normalize") {
    checkEq(MetadataNormalizer.normalize("Admiral Fell Promises (Remastered 2015)"), "admiral fell promises", "strip remaster")
    checkEq(MetadataNormalizer.normalize("Ænima [Deluxe Edition]"), "aenima", "ligature + deluxe")
    checkEq(MetadataNormalizer.normalize("Song (feat. X)"), "song", "feat in parens")
    checkEq(MetadataNormalizer.normalize("Song feat. X"), "song", "feat bare")
    checkEq(MetadataNormalizer.normalize("Bj\u{F6}rk - Homogenic"), "bjork homogenic", "diacritics + punct")
    checkEq(MetadataNormalizer.normalize("In Rainbows (Disk 2)"), "in rainbows", "disk N")
    checkEq(MetadataNormalizer.normalize("Kid A - 2009 Remaster"), "kid a", "dash year remaster")
    checkEq(MetadataNormalizer.normalize("Live at Pompeii"), "live at pompeii", "bare 'live' kept (not bracketed)")
    checkEq(MetadataNormalizer.primaryArtist("Sun Kil Moon feat. Someone"), "Sun Kil Moon", "primary artist feat")
    checkEq(MetadataNormalizer.primaryArtist("A & B"), "A & B", "ampersand kept")
    checkEq(MetadataNormalizer.primaryArtist("A; B"), "A", "semicolon split")
    check(Similarity.ratio("admiral fell promises", "admiral fell promises") == 1.0, "identical = 1")
    check(Similarity.ratio("in rainbows", "in rainbows disk 2") > 0.7, "superset > 0.7")
    check(Similarity.ratio("abc", "xyz") < 0.2, "different < 0.2")
    check(Similarity.ratio("sun kil moon", "moon sun kil") > 0.95, "token order irrelevant")
    check(Similarity.ratio("", "") == 1.0, "both empty = 1")
}

suite("ArtMatch") {
    let itunes = Data("""
    {"resultCount":2,"results":[
      {"wrapperType":"collection","collectionType":"Album","artistName":"Some Other Band","collectionName":"Admiral Fell Promises","artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/x/100x100bb.jpg"},
      {"wrapperType":"collection","collectionType":"Album","artistName":"Sun Kil Moon","collectionName":"Admiral Fell Promises","artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/634457529328_cover.jpg/100x100bb.jpg"}
    ]}
    """.utf8)
    let best = ITunesParser.bestMatch(data: itunes, artist: "Sun Kil Moon", album: "Admiral Fell Promises")
    checkEq(best?.artist, "Sun Kil Moon", "iTunes picks correct artist over first result")
    checkEq(best?.url, "https://is1-ssl.mzstatic.com/image/thumb/634457529328_cover.jpg/600x600bb.jpg", "iTunes upscaled URL")
    checkEq(best?.provider, "itunes", "provider tag")
    check((best?.score ?? 0) >= ArtScorer.acceptThreshold, "score above threshold")
    checkEq(ITunesParser.bestMatch(data: itunes, artist: "Radiohead", album: "Kid A"), nil, "iTunes no match → nil")
    let itunesSong = Data("""
    {"resultCount":1,"results":[{"wrapperType":"track","kind":"song","artistName":"Sun Kil Moon","trackName":"Half Moon Bay","collectionName":"Admiral Fell Promises","artworkUrl100":"https://x/100x100bb.jpg"}]}
    """.utf8)
    checkEq(ITunesParser.bestMatch(data: itunesSong, artist: "Sun Kil Moon", album: "Admiral Fell Promises")?.url, "https://x/600x600bb.jpg", "iTunes song entity uses collectionName")
    let deezer = Data("""
    {"data":[{"id":1,"title":"Admiral Fell Promises","cover_xl":"https://cdn-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg","record_type":"album","artist":{"name":"Sun Kil Moon"}}],"total":1}
    """.utf8)
    checkEq(DeezerParser.bestMatch(data: deezer, artist: "Sun Kil Moon", album: "Admiral Fell Promises")?.url, "https://cdn-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg", "Deezer cover_xl")
    checkEq(DeezerParser.bestMatch(data: Data("{\"error\":{\"code\":4,\"message\":\"Quota limit exceeded\"}}".utf8), artist: "a", album: "b"), nil, "Deezer error → nil")
    checkEq(DeezerParser.bestMatch(data: Data("not json".utf8), artist: "a", album: "b"), nil, "Deezer garbage → nil")
    let mb = Data("""
    {"release-groups":[{"id":"wrong","title":"Admiral Fell Promises","artist-credit":[{"name":"Someone Else"}]},{"id":"rg-1","title":"Admiral Fell Promises","artist-credit":[{"name":"Sun Kil Moon"}]},{"id":"rg-2","title":"Admiral Fell Promises (Deluxe)","artist-credit":[{"name":"Sun Kil Moon"}]}]}
    """.utf8)
    let mbHits = MusicBrainzParser.matches(data: mb, artist: "Sun Kil Moon", album: "Admiral Fell Promises")
    checkEq(mbHits.first?.url, "https://coverartarchive.org/release-group/rg-1/front-500", "MusicBrainz exact match first")
    check(!mbHits.contains { $0.url.contains("wrong") }, "MusicBrainz wrong artist rejected")
    checkEq(mbHits.first?.provider, "musicbrainz", "MusicBrainz provider tag")
    let mbJoin = Data("""
    {"release-groups":[{"id":"rg-3","title":"Split","artist-credit":[{"name":"A","joinphrase":" & "},{"name":"B"}]}]}
    """.utf8)
    checkEq(MusicBrainzParser.matches(data: mbJoin, artist: "A & B", album: "Split").first?.artist, "A & B", "MusicBrainz joins artist credits")
    checkEq(MusicBrainzParser.matches(data: Data("not json".utf8), artist: "a", album: "b"), [], "MusicBrainz garbage → empty")
    checkEq(MusicBrainzParser.phrase("Say \"Hi\""), "\"Say \\\"Hi\\\"\"", "Lucene phrase escaping")
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("art-cache-\(UUID().uuidString).json")
    let store = ArtCacheStore(fileURL: tmp)
    checkEq(store.get(artist: "A", album: "B"), nil, "cache miss → nil")
    store.put(artist: "A", album: "B", url: "https://x/1.jpg")
    store.put(artist: "C", album: "D", url: nil)
    let store2 = ArtCacheStore(fileURL: tmp)
    checkEq(store2.get(artist: "a", album: "b"), .some(.some("https://x/1.jpg")), "persisted hit, case-insensitive key")
    checkEq(store2.get(artist: "C", album: "D"), .some(.none), "persisted negative entry")
    store2.put(artist: "E", album: "F", url: "https://litter/x.jpg", ttl: 3600)
    checkEq(store2.get(artist: "E", album: "F"), .some(.some("https://litter/x.jpg")), "ttl entry readable before expiry")
    store2.put(artist: "G", album: "H", url: "https://litter/y.jpg", ttl: -1)
    checkEq(store2.get(artist: "G", album: "H"), nil, "expired ttl entry → treated as uncached")
    let store3 = ArtCacheStore(fileURL: tmp)
    checkEq(store3.get(artist: "E", album: "F"), .some(.some("https://litter/x.jpg")), "ttl entry survives reload")
    try? FileManager.default.removeItem(at: tmp)
}

suite("PresenceBuilder") {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let track = TrackInfo(title: "Half Moon Bay", artist: "Sun Kil Moon", album: "Admiral Fell Promises", durationSec: 413, url: "file:///x.flac")
    let playing = PlayerSnapshot(state: .playing, track: track, positionSec: 30, takenAt: now)
    var opts = PresenceOptions()
    let a = PresenceBuilder.build(snapshot: playing, artURL: "https://img/600x600bb.jpg", now: now, options: opts)
    checkEq(a?.type, 2, "type Listening")
    checkEq(a?.details, "Half Moon Bay", "details = title")
    checkEq(a?.state, "Sun Kil Moon", "state = artist")
    checkEq(a?.timestamps?.start, Int64((1_700_000_000 - 30) * 1000), "start = now - position (ms)")
    checkEq(a?.timestamps?.end, Int64((1_700_000_000 - 30 + 413) * 1000), "end = start + duration (ms)")
    checkEq(a?.assets?.large_image, "https://img/600x600bb.jpg", "large_image = art")
    checkEq(a?.assets?.large_text, "Admiral Fell Promises", "large_text = album")
    checkEq(a?.name, nil, "name omitted by default")
    checkEq(a?.status_display_type, 0, "status_display_type name → 0")
    opts.includeName = true; opts.statusDisplay = .state
    let b = PresenceBuilder.build(snapshot: playing, artURL: nil, now: now, options: opts)
    checkEq(b?.name, "Audirvana", "name included when asked")
    checkEq(b?.status_display_type, 1, "status_display_type state → 1")
    checkEq(b?.assets?.large_image, nil, "no art → no large_image")
    checkEq(b?.assets?.large_text, "Admiral Fell Promises", "no art → large_text still set")
    let paused = PlayerSnapshot(state: .paused, track: track, positionSec: 30, takenAt: now)
    let c = PresenceBuilder.build(snapshot: paused, artURL: nil, now: now, options: PresenceOptions())
    checkEq(c?.timestamps, nil, "paused → no timestamps")
    checkEq(c?.state, "⏸ Sun Kil Moon", "paused → prefixed state")
    checkEq(PresenceBuilder.build(snapshot: PlayerSnapshot(state: .stopped, track: track, positionSec: 0, takenAt: now), artURL: nil, now: now, options: opts), nil, "stopped → nil")
    checkEq(PresenceBuilder.build(snapshot: PlayerSnapshot(state: .playing, track: nil, positionSec: 0, takenAt: now), artURL: nil, now: now, options: opts), nil, "no track → nil")
    let zeroDur = PlayerSnapshot(state: .playing, track: TrackInfo(title: "T", artist: "A", album: "", durationSec: 0, url: ""), positionSec: 5, takenAt: now)
    let d = PresenceBuilder.build(snapshot: zeroDur, artURL: nil, now: now, options: opts)
    checkEq(d?.timestamps?.end, nil, "duration 0 → no end timestamp")
    checkEq(d?.timestamps?.start, Int64((1_700_000_000 - 5) * 1000), "duration 0 → start still set")
    checkEq(d?.assets, nil, "no album/no art → assets omitted")
    checkEq(PresenceBuilder.clampField("X"), "X\u{00A0}", "1 char padded to 2")
    checkEq(PresenceBuilder.clampField(""), nil, "empty → nil")
    checkEq(PresenceBuilder.clampField("  "), nil, "blank → nil")
    checkEq(PresenceBuilder.clampField(String(repeating: "a", count: 200))?.count, 128, "truncate to 128")
    check(PresenceBuilder.clampField(String(repeating: "a", count: 200))?.hasSuffix("…") == true, "truncation ellipsis")
    let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
    let json = String(decoding: try enc.encode(a!), as: UTF8.self)
    check(json.contains("\"type\":2") && json.contains("\"status_display_type\":0") && !json.contains("\"name\""), "JSON shape: \(json)")
}

suite("IPCFrame") {
    let payload = Data("{\"v\":1,\"client_id\":\"123\"}".utf8)
    let frame = IPCFrameCodec.encode(op: .handshake, payload: payload)
    checkEq(frame.count, 8 + payload.count, "header + payload length")
    checkEq(Array(frame.prefix(8)), [0,0,0,0, UInt8(payload.count),0,0,0], "LE header: op 0, len")
    var buf = frame
    let dec = IPCFrameCodec.decode(buffer: &buf)
    checkEq(dec?.op, 0, "decoded op")
    checkEq(dec?.payload, payload, "decoded payload")
    checkEq(buf.count, 0, "buffer consumed")
    var partial = frame.prefix(5)
    checkEq(IPCFrameCodec.decode(buffer: &partial)?.op, nil, "partial header → nil")
    checkEq(partial.count, 5, "partial untouched")
    var partial2 = frame.prefix(12)
    checkEq(IPCFrameCodec.decode(buffer: &partial2)?.op, nil, "partial payload → nil")
    checkEq(partial2.count, 12, "partial payload untouched")
    var two = IPCFrameCodec.encode(op: .ping, payload: Data("{}".utf8)) + IPCFrameCodec.encode(op: .frame, payload: Data("{\"a\":1}".utf8))
    checkEq(IPCFrameCodec.decode(buffer: &two)?.op, 3, "first of two frames")
    let second = IPCFrameCodec.decode(buffer: &two)
    checkEq(second?.op, 1, "second of two frames")
    checkEq(second?.payload, Data("{\"a\":1}".utf8), "second payload")
    checkEq(two.count, 0, "both consumed")
}

suite("SocketLocator") {
    let p1 = DiscordSocketLocator.candidatePaths(env: ["TMPDIR": "/var/folders/x/T/"], confstrTmp: nil)
    checkEq(p1.first, "/var/folders/x/T/discord-ipc-0", "TMPDIR first, trailing slash handled")
    checkEq(p1[9], "/var/folders/x/T/discord-ipc-9", "0…9 range")
    checkEq(p1[10], "/tmp/discord-ipc-0", "/tmp fallback after TMPDIR")
    let p2 = DiscordSocketLocator.candidatePaths(env: ["XDG_RUNTIME_DIR": "/run/u", "TMPDIR": "/t"], confstrTmp: "/t/")
    checkEq(p2.first, "/run/u/discord-ipc-0", "XDG first")
    checkEq(p2.filter { $0.hasPrefix("/t/") }.count, 10, "TMPDIR and confstr deduped")
    let p3 = DiscordSocketLocator.candidatePaths(env: [:], confstrTmp: "/var/folders/y/T/")
    checkEq(p3.first, "/var/folders/y/T/discord-ipc-0", "confstr fallback when no env")
}

suite("PositionTracker") {
    let t0 = Date(timeIntervalSince1970: 1000)
    check(!PositionTracker.needsResync(lastPos: 10, lastAt: t0, newPos: 20, newAt: t0.addingTimeInterval(10)), "advanced as expected → no resync")
    check(!PositionTracker.needsResync(lastPos: 10, lastAt: t0, newPos: 21.5, newAt: t0.addingTimeInterval(10)), "within tolerance")
    check(PositionTracker.needsResync(lastPos: 10, lastAt: t0, newPos: 50, newAt: t0.addingTimeInterval(10)), "jumped forward → resync")
    check(PositionTracker.needsResync(lastPos: 10, lastAt: t0, newPos: 5, newAt: t0.addingTimeInterval(10)), "jumped back → resync")
}

finish()
