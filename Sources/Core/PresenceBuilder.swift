import Foundation

/// Wire shape of a Discord activity for SET_ACTIVITY. Field names are Discord's (snake_case) on purpose.
public struct DiscordActivity: Codable, Equatable {
    public struct Timestamps: Codable, Equatable {
        public var start: Int64?
        public var end: Int64?
        public init(start: Int64?, end: Int64?) { self.start = start; self.end = end }
    }
    public struct Assets: Codable, Equatable {
        public var large_image: String?
        public var large_text: String?
        public var small_image: String?
        public var small_text: String?
        public init(large_image: String? = nil, large_text: String? = nil, small_image: String? = nil, small_text: String? = nil) {
            self.large_image = large_image; self.large_text = large_text; self.small_image = small_image; self.small_text = small_text
        }
        var isEmpty: Bool { large_image == nil && large_text == nil && small_image == nil && small_text == nil }
    }
    public var name: String?
    public var type: Int
    public var details: String?
    public var state: String?
    public var timestamps: Timestamps?
    public var assets: Assets?
    public var status_display_type: Int?
}

public struct PresenceOptions: Equatable {
    public var clientName = "Audirvana"
    public var includeName = false
    public var statusDisplay: StatusDisplay = .name
    public var pausedPrefix = "⏸ "
    public init() {}
}

public enum PresenceBuilder {
    public static let listeningType = 2

    /// nil means "clear presence".
    public static func build(snapshot: PlayerSnapshot, artURL: String?, now: Date, options: PresenceOptions) -> DiscordActivity? {
        guard snapshot.state != .stopped, let t = snapshot.track else { return nil }
        guard clampField(t.title) != nil || clampField(t.artist) != nil else { return nil }

        var act = DiscordActivity(name: nil, type: listeningType, details: nil, state: nil,
                                  timestamps: nil, assets: nil, status_display_type: options.statusDisplay.discordValue)
        if options.includeName { act.name = options.clientName }
        act.details = clampField(t.title)
        let artist = t.artist.trimmingCharacters(in: .whitespaces)
        act.state = clampField(snapshot.state == .paused ? options.pausedPrefix + artist : artist)

        if snapshot.state == .playing {
            let startMs = Int64((now.timeIntervalSince1970 - snapshot.positionSec) * 1000)
            let endMs: Int64? = t.durationSec > 0 ? startMs + Int64(t.durationSec) * 1000 : nil
            act.timestamps = .init(start: startMs, end: endMs)
        }

        let assets = DiscordActivity.Assets(large_image: artURL, large_text: clampField(t.album))
        act.assets = assets.isEmpty ? nil : assets
        return act
    }

    /// Discord requires 2…128 chars for details/state/large_text. Empty → nil (omit field).
    public static func clampField(_ s: String) -> String? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if trimmed.count == 1 { return trimmed + "\u{00A0}" }
        if trimmed.count > 128 { return String(trimmed.prefix(127)) + "…" }
        return trimmed
    }
}
