import Foundation

public enum StatusDisplay: String, Codable, Equatable {
    case name, state, details
    /// Discord `status_display_type`: 0 = name, 1 = state, 2 = details.
    public var discordValue: Int { switch self { case .name: return 0; case .state: return 1; case .details: return 2 } }
}

public enum SendNameMode: String, Codable, Equatable { case auto, always, never }

/// Last-resort cover-art provider: upload Audirvana's own artwork (downscaled JPEG) to a keyless host.
public enum ArtUploadHost: String, Codable, Equatable { case catbox, litterbox, none }

/// User configuration, loaded from ~/.config/audirvana-rpc/config.json. Every key is optional.
public struct AppConfig: Codable, Equatable {
    public var clientId: String
    public var clientName: String
    public var sendName: SendNameMode
    public var statusDisplay: StatusDisplay
    public var pollIntervalSec: Double
    public var pauseClearAfterSec: Double
    public var itunesCountry: String
    public var artProviders: [String]
    public var artUpload: ArtUploadHost
    public var logLevel: String

    public static let defaults = AppConfig(
        clientId: "692960586387947521",   // public Discord application named "Audirvana" (TrungNguyen1909, 2020)
        clientName: "Audirvana",
        sendName: .auto,
        statusDisplay: .name,
        pollIntervalSec: 15,
        pauseClearAfterSec: 600,
        itunesCountry: "US",
        artProviders: ["itunes", "deezer", "musicbrainz"],
        artUpload: .catbox,
        logLevel: "info"
    )

    public init(clientId: String, clientName: String, sendName: SendNameMode, statusDisplay: StatusDisplay,
                pollIntervalSec: Double, pauseClearAfterSec: Double, itunesCountry: String,
                artProviders: [String], artUpload: ArtUploadHost = .catbox, logLevel: String) {
        self.clientId = clientId; self.clientName = clientName; self.sendName = sendName
        self.statusDisplay = statusDisplay; self.pollIntervalSec = pollIntervalSec
        self.pauseClearAfterSec = pauseClearAfterSec; self.itunesCountry = itunesCountry
        self.artProviders = artProviders; self.artUpload = artUpload; self.logLevel = logLevel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig.defaults
        clientId          = try c.decodeIfPresent(String.self, forKey: .clientId) ?? d.clientId
        clientName        = try c.decodeIfPresent(String.self, forKey: .clientName) ?? d.clientName
        sendName          = try c.decodeIfPresent(SendNameMode.self, forKey: .sendName) ?? d.sendName
        statusDisplay     = try c.decodeIfPresent(StatusDisplay.self, forKey: .statusDisplay) ?? d.statusDisplay
        pollIntervalSec   = try c.decodeIfPresent(Double.self, forKey: .pollIntervalSec) ?? d.pollIntervalSec
        pauseClearAfterSec = try c.decodeIfPresent(Double.self, forKey: .pauseClearAfterSec) ?? d.pauseClearAfterSec
        itunesCountry     = try c.decodeIfPresent(String.self, forKey: .itunesCountry) ?? d.itunesCountry
        artProviders      = try c.decodeIfPresent([String].self, forKey: .artProviders) ?? d.artProviders
        artUpload         = try c.decodeIfPresent(ArtUploadHost.self, forKey: .artUpload) ?? d.artUpload
        logLevel          = try c.decodeIfPresent(String.self, forKey: .logLevel) ?? d.logLevel
    }

    /// nil / blank data → defaults. Partial JSON overrides only the keys present.
    public static func load(jsonData: Data?) throws -> AppConfig {
        guard let data = jsonData,
              !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return defaults }
        return try JSONDecoder().decode(AppConfig.self, from: data)
    }
}
