import Foundation

public struct ArtCandidate: Equatable {
    public var url: String
    public var artist: String
    public var album: String
    public var score: Double
    public var provider: String
    public init(url: String, artist: String, album: String, score: Double, provider: String) {
        self.url = url; self.artist = artist; self.album = album; self.score = score; self.provider = provider
    }
}

public enum ArtScorer {
    public static let acceptThreshold = 0.80
    /// 50/50 weighted similarity; artist is gated so a perfect album title can't rescue a wrong artist.
    public static func score(artist: String, album: String, candArtist: String, candAlbum: String) -> Double {
        let a = Similarity.ratio(MetadataNormalizer.primaryArtist(artist), MetadataNormalizer.primaryArtist(candArtist))
        let b = Similarity.ratio(album, candAlbum)
        if a < 0.5 { return 0.5 * a + 0.5 * b * 0.5 }
        return 0.5 * a + 0.5 * b
    }

    static func pick(_ cands: [ArtCandidate]) -> ArtCandidate? {
        cands.filter { $0.score >= acceptThreshold }.max { $0.score < $1.score }
    }
}

/// Parses https://itunes.apple.com/search responses (entity=album or entity=song).
public enum ITunesParser {
    public static func upscale(_ url: String, size: Int = 600) -> String {
        url.replacingOccurrences(of: "100x100bb", with: "\(size)x\(size)bb")
    }

    public static func bestMatch(data: Data, artist: String, album: String) -> ArtCandidate? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else { return nil }
        let cands: [ArtCandidate] = results.compactMap { r in
            guard let art = r["artworkUrl100"] as? String,
                  let cArtist = r["artistName"] as? String else { return nil }
            let cAlbum = (r["collectionName"] as? String) ?? (r["trackName"] as? String) ?? ""
            let s = ArtScorer.score(artist: artist, album: album, candArtist: cArtist, candAlbum: cAlbum)
            return ArtCandidate(url: upscale(art), artist: cArtist, album: cAlbum, score: s, provider: "itunes")
        }
        return ArtScorer.pick(cands)
    }
}

/// Parses https://api.deezer.com/search/album responses. Errors arrive as HTTP 200 with an "error" object.
public enum DeezerParser {
    public static func bestMatch(data: Data, artist: String, album: String) -> ArtCandidate? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["error"] == nil,
              let results = obj["data"] as? [[String: Any]] else { return nil }
        let cands: [ArtCandidate] = results.compactMap { r in
            guard let url = (r["cover_xl"] as? String) ?? (r["cover_big"] as? String),
                  let title = r["title"] as? String,
                  let art = (r["artist"] as? [String: Any])?["name"] as? String else { return nil }
            var s = ArtScorer.score(artist: artist, album: album, candArtist: art, candAlbum: title)
            if (r["record_type"] as? String) == "album" { s += 0.01 } // tie-break toward full albums over singles
            return ArtCandidate(url: url, artist: art, album: title, score: min(s, 1), provider: "deezer")
        }
        return ArtScorer.pick(cands)
    }
}

/// Parses https://musicbrainz.org/ws/2/release-group?fmt=json responses. The candidate url is the
/// Cover Art Archive endpoint; it may 404 (no art uploaded), so callers try candidates in order.
public enum MusicBrainzParser {
    public static func coverURL(releaseGroup id: String) -> String {
        "https://coverartarchive.org/release-group/\(id)/front-500"
    }

    /// Lucene phrase for the search query: quotes and backslashes escaped.
    public static func phrase(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Accepted candidates, best first.
    public static func matches(data: Data, artist: String, album: String) -> [ArtCandidate] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let groups = obj["release-groups"] as? [[String: Any]] else { return [] }
        let cands: [ArtCandidate] = groups.compactMap { g in
            guard let id = g["id"] as? String, let title = g["title"] as? String,
                  let credits = g["artist-credit"] as? [[String: Any]] else { return nil }
            let cArtist = credits.map { (($0["name"] as? String) ?? "") + (($0["joinphrase"] as? String) ?? "") }.joined()
            let s = ArtScorer.score(artist: artist, album: album, candArtist: cArtist, candAlbum: title)
            return ArtCandidate(url: coverURL(releaseGroup: id), artist: cArtist, album: title, score: s, provider: "musicbrainz")
        }
        return cands.filter { $0.score >= ArtScorer.acceptThreshold }.sorted { $0.score > $1.score }
    }
}

/// Tiny JSON file cache: key → url ("" = known miss). Thread-safe via serial queue.
public final class ArtCacheStore {
    private let fileURL: URL
    private var map: [String: String] = [:]
    private let q = DispatchQueue(label: "xyz.daemon-sec.audirvana-rpc.artcache")

    public init(fileURL: URL) {
        self.fileURL = fileURL
        if let d = try? Data(contentsOf: fileURL),
           let m = try? JSONSerialization.jsonObject(with: d) as? [String: String] { map = m }
    }

    public static func key(artist: String, album: String) -> String {
        MetadataNormalizer.normalize(artist) + "|" + MetadataNormalizer.normalize(album)
    }

    /// nil = not cached (or expired); .some(nil) = cached miss; .some(url) = hit.
    public func get(artist: String, album: String) -> String?? {
        q.sync {
            guard let v = map[ArtCacheStore.key(artist: artist, album: album)] else { return nil }
            if v.isEmpty { return .some(nil) }
            // value format: "url" or "url|exp:<unix seconds>"
            if let r = v.range(of: "|exp:") {
                let url = String(v[..<r.lowerBound])
                let exp = Double(v[r.upperBound...]) ?? 0
                return Date().timeIntervalSince1970 < exp ? .some(url) : nil
            }
            return .some(v)
        }
    }

    /// `ttl` (seconds) marks the entry as expiring — used for short-lived upload hosts.
    public func put(artist: String, album: String, url: String?, ttl: TimeInterval? = nil) {
        q.sync {
            var value = url ?? ""
            if let u = url, let t = ttl { value = "\(u)|exp:\(Int(Date().timeIntervalSince1970 + t))" }
            map[ArtCacheStore.key(artist: artist, album: album)] = value
            if map.count > 2000 { map = Dictionary(uniqueKeysWithValues: Array(map.suffix(1000))) }
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? JSONSerialization.data(withJSONObject: map, options: [.sortedKeys]) { try? d.write(to: fileURL, options: .atomic) }
        }
    }
}
