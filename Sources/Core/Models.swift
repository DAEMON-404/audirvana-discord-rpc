import Foundation

/// Audirvana playback state. Raw values match the AppleScript enumerator names;
/// `enumCode` values are the four-char codes from Audirvana.sdef (kPSS / kPSP / kPSp).
public enum PlayerState: String, Equatable {
    case stopped = "Stopped"
    case playing = "Playing"
    case paused  = "Paused"

    public init?(enumCode: UInt32) {
        switch enumCode {
        case 0x6B50_5353: self = .stopped   // 'kPSS'
        case 0x6B50_5350: self = .playing   // 'kPSP'
        case 0x6B50_5370: self = .paused    // 'kPSp'
        default: return nil
        }
    }

    public init?(name: String) { self.init(rawValue: name) }
}

public struct TrackInfo: Equatable {
    public var title: String
    public var artist: String
    public var album: String
    public var durationSec: Int
    public var url: String

    public init(title: String, artist: String, album: String, durationSec: Int, url: String) {
        self.title = title; self.artist = artist; self.album = album
        self.durationSec = durationSec; self.url = url
    }
}

public struct PlayerSnapshot: Equatable {
    public var state: PlayerState
    public var track: TrackInfo?
    public var positionSec: Double
    public var takenAt: Date

    public init(state: PlayerState, track: TrackInfo?, positionSec: Double, takenAt: Date) {
        self.state = state; self.track = track; self.positionSec = positionSec; self.takenAt = takenAt
    }
}
