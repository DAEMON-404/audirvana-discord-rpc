import Foundation
import CommonCrypto

/// Finds a public https URL for the cover art of (artist, album[, title]) via keyless providers.
/// Blocking; call from a background queue. Results (including misses) are cached on disk.
final class ArtworkResolver {
    private let config: AppConfig
    private let cache: ArtCacheStore
    private let userAgent: String
    private let session: URLSession
    private let noRedirectSession: URLSession
    private var lastRequestAt: [String: Date] = [:]
    private let lock = NSLock()

    init(config: AppConfig, cacheURL: URL, userAgent: String) {
        self.config = config
        self.cache = ArtCacheStore(fileURL: cacheURL)
        self.userAgent = userAgent
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        session = URLSession(configuration: cfg)
        noRedirectSession = URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
    }

    /// `localArtwork` is only invoked when the online providers fail and `artUpload` is enabled;
    /// it must return a JPEG (it may hop to the main thread internally).
    func resolve(artist: String, album: String, title: String, localArtwork: (() -> Data?)? = nil) -> String? {
        let artist = MetadataNormalizer.primaryArtist(artist)
        if artist.isEmpty && album.isEmpty && title.isEmpty { return nil }
        let cacheAlbum = album.isEmpty ? title : album
        if let cached = cache.get(artist: artist, album: cacheAlbum) {
            Log.d("art cache \(cached == nil ? "miss" : "hit") for \(artist) – \(cacheAlbum)")
            return cached
        }
        var found: ArtCandidate?
        for p in config.artProviders where found == nil {
            switch p {
            case "itunes": found = itunes(artist: artist, album: album, title: title)
            case "deezer": found = deezer(artist: artist, album: album, title: title)
            case "musicbrainz": found = musicbrainz(artist: artist, album: album)
            default: Log.w("unknown art provider '\(p)'")
            }
        }
        if let f = found {
            Log.i("art: \(f.provider) matched '\(f.artist) – \(f.album)' score \(String(format: "%.2f", f.score))")
            cache.put(artist: artist, album: cacheAlbum, url: f.url)
            return f.url
        }
        // last resort: Audirvana's own artwork → public URL
        if config.artUpload != .none, let getJPEG = localArtwork {
            guard let jpeg = getJPEG() else {
                Log.i("art: no online match and Audirvana has no artwork for \(artist) – \(cacheAlbum)")
                cache.put(artist: artist, album: cacheAlbum, url: nil)
                return nil
            }
            let digest = sha256Hex(jpeg)
            if let known = cache.get(artist: "sha256", album: digest), let url = known {
                Log.i("art: reusing uploaded artwork \(url)")
                cache.put(artist: artist, album: cacheAlbum, url: url)
                return url
            }
            if let url = upload(jpeg: jpeg) {
                Log.i("art: uploaded Audirvana artwork (\(jpeg.count / 1024) KiB) → \(url)")
                let ttl: TimeInterval? = url.contains("litter.catbox.moe") ? 70 * 3600 : nil   // litterbox files live 72 h
                cache.put(artist: artist, album: cacheAlbum, url: url, ttl: ttl)
                cache.put(artist: "sha256", album: digest, url: url, ttl: ttl)
                return url
            }
            Log.w("art: upload failed for \(artist) – \(cacheAlbum) (will retry on next track change)")
            return nil   // transient: do not cache the miss
        }
        Log.i("art: no match for \(artist) – \(cacheAlbum)")
        cache.put(artist: artist, album: cacheAlbum, url: nil)
        return nil
    }

    // MARK: upload

    private func upload(jpeg: Data) -> String? {
        switch config.artUpload {
        case .catbox:
            return post("https://catbox.moe/user/api.php", fields: [("reqtype", "fileupload"), ("userhash", "")], jpeg: jpeg)
                ?? post("https://litterbox.catbox.moe/resources/internals/api.php", fields: [("reqtype", "fileupload"), ("time", "72h")], jpeg: jpeg)
        case .litterbox:
            return post("https://litterbox.catbox.moe/resources/internals/api.php", fields: [("reqtype", "fileupload"), ("time", "72h")], jpeg: jpeg)
        case .none:
            return nil
        }
    }

    private func post(_ urlString: String, fields: [(String, String)], jpeg: Data) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        let boundary = "----audirvana-rpc-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(MultipartForm.contentType(boundary: boundary), forHTTPHeaderField: "Content-Type")
        req.httpBody = MultipartForm.build(boundary: boundary, fields: fields,
                                           file: (field: "fileToUpload", filename: "cover.jpg", mime: "image/jpeg", data: jpeg))
        req.timeoutInterval = 30
        let sem = DispatchSemaphore(value: 0)
        var out: String?
        session.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err = err { Log.w("upload \(url.host ?? "") failed: \(err.localizedDescription)"); return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code), let d = data else { Log.w("upload \(url.host ?? "") HTTP \(code)"); return }
            out = UploadResponseParser.url(from: d)
            if out == nil { Log.w("upload \(url.host ?? "") unexpected body: \(String(decoding: d.prefix(120), as: UTF8.self))") }
        }.resume()
        _ = sem.wait(timeout: .now() + 40)
        return out
    }

    private func sha256Hex(_ d: Data) -> String {
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        d.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(d.count), &hash) }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: providers

    private func itunes(artist: String, album: String, title: String) -> ArtCandidate? {
        let q = MetadataNormalizer.stripQualifiers(album)
        if !q.isEmpty,
           let data = get(host: "itunes", "https://itunes.apple.com/search", [
                "term": "\(artist) \(q)", "entity": "album", "media": "music", "limit": "5", "country": config.itunesCountry]),
           let c = ITunesParser.bestMatch(data: data, artist: artist, album: q) { return c }
        let t = MetadataNormalizer.stripQualifiers(title)
        if !t.isEmpty,
           let data = get(host: "itunes", "https://itunes.apple.com/search", [
                "term": "\(artist) \(t)", "entity": "song", "media": "music", "limit": "5", "country": config.itunesCountry]) {
            // song search: match on the collection (album) when we know it, else on the track title
            return ITunesParser.bestMatch(data: data, artist: artist, album: q.isEmpty ? t : q)
        }
        return nil
    }

    private func deezer(artist: String, album: String, title: String) -> ArtCandidate? {
        let q = MetadataNormalizer.stripQualifiers(album)
        guard !q.isEmpty || !title.isEmpty else { return nil }
        let query = q.isEmpty ? "artist:\"\(artist)\" track:\"\(MetadataNormalizer.stripQualifiers(title))\""
                              : "artist:\"\(artist)\" album:\"\(q)\""
        let endpoint = q.isEmpty ? "https://api.deezer.com/search" : "https://api.deezer.com/search/album"
        guard let data = get(host: "deezer", endpoint, ["q": query, "limit": "5"]) else { return nil }
        if q.isEmpty {
            // track search results nest the album: {"data":[{"title":..,"album":{"title":..,"cover_xl":..},"artist":{..}}]}
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = obj["data"] as? [[String: Any]] else { return nil }
            let albums = rows.compactMap { r -> [String: Any]? in
                guard var a = r["album"] as? [String: Any] else { return nil }
                a["artist"] = r["artist"]; a["record_type"] = "album"; return a
            }
            guard let wrapped = try? JSONSerialization.data(withJSONObject: ["data": albums]) else { return nil }
            return DeezerParser.bestMatch(data: wrapped, artist: artist, album: MetadataNormalizer.stripQualifiers(title))
        }
        return DeezerParser.bestMatch(data: data, artist: artist, album: q)
    }

    /// MusicBrainz release-group search → Cover Art Archive. Covers obscure releases that iTunes/Deezer
    /// lack, and archive.org URLs are fetched by Discord's image proxy (catbox ones show as "?").
    private func musicbrainz(artist: String, album: String) -> ArtCandidate? {
        let q = MetadataNormalizer.stripQualifiers(album)
        guard !q.isEmpty, !artist.isEmpty,
              let data = get(host: "musicbrainz", "https://musicbrainz.org/ws/2/release-group/", [
                "query": "releasegroup:\(MusicBrainzParser.phrase(q)) AND artist:\(MusicBrainzParser.phrase(artist))",
                "fmt": "json", "limit": "5"]) else { return nil }
        for var c in MusicBrainzParser.matches(data: data, artist: artist, album: q).prefix(3) {
            guard let direct = redirectTarget(c.url) else { continue }   // 404 = no cover uploaded
            c.url = direct
            return c
        }
        return nil
    }

    /// One hop of the Cover Art Archive redirect: a stable archive.org/download URL, not the
    /// ephemeral iaNNNN node it bounces to next.
    private func redirectTarget(_ urlString: String) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        throttle("coverartarchive")
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var out: String?
        noRedirectSession.dataTask(with: req) { _, resp, err in
            defer { sem.signal() }
            if let err = err { Log.w("coverartarchive request failed: \(err.localizedDescription)"); return }
            guard let http = resp as? HTTPURLResponse else { return }
            if (300..<400).contains(http.statusCode), let loc = http.value(forHTTPHeaderField: "Location"), loc.hasPrefix("https://") {
                out = loc
            } else if (200..<300).contains(http.statusCode) {
                out = urlString
            }
        }.resume()
        _ = sem.wait(timeout: .now() + 25)
        return out
    }

    // MARK: http

    private func get(host: String, _ base: String, _ params: [String: String]) -> Data? {
        throttle(host)
        guard var comps = URLComponents(string: base) else { return nil }
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var out: Data?
        let task = session.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err = err { Log.w("\(host) request failed: \(err.localizedDescription)"); return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { Log.w("\(host) HTTP \(code)"); return }
            out = data
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 25)
        return out
    }

    /// Polite spacing between calls to the same provider (iTunes ≈ 20/min, MusicBrainz 1/s).
    private func throttle(_ host: String) {
        lock.lock()
        let minGap: TimeInterval = host == "itunes" ? 3.0 : host == "musicbrainz" ? 1.1 : 0.5
        let last = lastRequestAt[host] ?? .distantPast
        let wait = minGap - Date().timeIntervalSince(last)
        lastRequestAt[host] = Date().addingTimeInterval(max(wait, 0))
        lock.unlock()
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
