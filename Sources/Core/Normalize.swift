import Foundation

/// Cleans track/album/artist strings before searching cover-art providers and comparing results.
public enum MetadataNormalizer {
    private static let qualifierWords = "remaster|remastered|deluxe|edition|version|explicit|clean|bonus|anniversary|expanded|reissue|re-issue|mono|stereo|live|feat\\.?|ft\\.?|featuring|with|single|ep|album|edit|radio|disc|disk|cd"

    private static let rxBracketQualifier = try! NSRegularExpression(
        pattern: "\\s*[\\(\\[][^\\)\\]]*\\b(?:\(qualifierWords))\\b[^\\)\\]]*[\\)\\]]", options: [.caseInsensitive])
    private static let rxDashRemaster = try! NSRegularExpression(
        pattern: "\\s*[-–—]\\s*(?:\\d{4}\\s*)?(?:digital\\s*)?remaster(?:ed)?\\b.*$", options: [.caseInsensitive])
    private static let rxFeat = try! NSRegularExpression(
        pattern: "\\s+(?:feat\\.?|ft\\.?|featuring)\\s+.*$", options: [.caseInsensitive])
    private static let rxDisc = try! NSRegularExpression(
        pattern: "\\s*[-–—:]?\\s*\\b(?:disc|disk|cd)\\s*\\d+\\b.*$", options: [.caseInsensitive])
    private static let rxNonAlnum = try! NSRegularExpression(pattern: "[^a-z0-9]+", options: [])

    private static func replace(_ rx: NSRegularExpression, in s: String, with t: String = "") -> String {
        rx.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: t)
    }

    /// Removes "(Remastered 2015)", "[Deluxe Edition]", "- 2009 Remaster", "feat. X", "Disc 2" style qualifiers.
    public static func stripQualifiers(_ s: String) -> String {
        var out = s
        out = replace(rxBracketQualifier, in: out)
        out = replace(rxDashRemaster, in: out)
        out = replace(rxFeat, in: out)
        out = replace(rxDisc, in: out)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Lowercase, ASCII-fold, strip qualifiers, collapse punctuation to single spaces.
    public static func normalize(_ s: String) -> String {
        var out = stripQualifiers(s)
        out = out.replacingOccurrences(of: "Æ", with: "AE").replacingOccurrences(of: "æ", with: "ae")
            .replacingOccurrences(of: "Ø", with: "O").replacingOccurrences(of: "ø", with: "o")
            .replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "Œ", with: "OE")
            .replacingOccurrences(of: "œ", with: "oe").replacingOccurrences(of: "&", with: " and ")
        out = out.applyingTransform(.toLatin, reverse: false) ?? out
        out = out.applyingTransform(.stripDiacritics, reverse: false) ?? out
        out = out.lowercased()
        out = replace(rxNonAlnum, in: out, with: " ")
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// "A feat. B" → "A"; "A; B" → "A"; keeps "A & B" (bands).
    public static func primaryArtist(_ s: String) -> String {
        var out = replace(rxFeat, in: s)
        if let r = out.range(of: ";") { out = String(out[..<r.lowerBound]) }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 0…1 string similarity on normalized token sets (order-insensitive).
public enum Similarity {
    public static func ratio(_ a: String, _ b: String) -> Double {
        let ta = tokens(a), tb = tokens(b)
        if ta.isEmpty && tb.isEmpty { return 1 }
        if ta.isEmpty || tb.isEmpty { return 0 }
        let sa = Set(ta), sb = Set(tb)
        let jaccard = Double(sa.intersection(sb).count) / Double(sa.union(sb).count)
        let containment = Double(sa.intersection(sb).count) / Double(min(sa.count, sb.count))
        let sortedA = sa.sorted().joined(separator: " "), sortedB = sb.sorted().joined(separator: " ")
        let lev = levenshtein(Array(sortedA), Array(sortedB))
        let levRatio = 1.0 - Double(lev) / Double(max(sortedA.count, sortedB.count, 1))
        // containment rewards "superset" titles (e.g. "in rainbows disk 2") without letting it dominate
        return max(levRatio, jaccard, 0.85 * containment)
    }

    static func tokens(_ s: String) -> [String] {
        MetadataNormalizer.normalize(s).split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }; if b.isEmpty { return a.count }
        var prev = Array(0...b.count), cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count {
                let cost = a[i-1] == b[j-1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j-1] + 1, prev[j-1] + cost)
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }
}
