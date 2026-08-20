import Foundation
import AppKit
import ApplicationServices
import ImageIO

enum AudirvanaError: Error, CustomStringConvertible {
    case notInstalled
    case notRunning
    case notPermitted          // TCC Automation denied (-1743)
    case scriptError(Int, String)

    var description: String {
        switch self {
        case .notInstalled: return "Audirvana Studio is not installed"
        case .notRunning: return "Audirvana Studio is not running"
        case .notPermitted: return "not permitted to send Apple Events to Audirvana Studio (-1743)"
        case .scriptError(let n, let m): return "AppleScript error \(n): \(m)"
        }
    }
}

/// Reads Audirvana Studio state via its AppleScript dictionary and listens for its distributed notifications.
/// Every Apple Event is gated on `isRunning`, because `tell application …` would otherwise launch the app.
/// All methods are main-thread only (NSAppleScript is not thread-safe).
final class AudirvanaClient {
    static let bundleID = "com.audirvana.Audirvana-Studio"
    static let statusNotification = Notification.Name("com.audirvana.audirvana-plus.playerStatus")

    private var snapshotScript: NSAppleScript?
    private var armScript: NSAppleScript?
    private var observers: [NSObjectProtocol] = []

    var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: AudirvanaClient.bundleID) != nil }
    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: AudirvanaClient.bundleID).isEmpty }

    init() {}

    private func compiled(_ source: String, cache: inout NSAppleScript?) -> Result<NSAppleScript, AudirvanaError> {
        if let s = cache { return .success(s) }
        guard let s = NSAppleScript(source: source) else { return .failure(.scriptError(0, "cannot create script")) }
        var err: NSDictionary?
        guard s.compileAndReturnError(&err) else { return .failure(Self.map(err)) }
        cache = s
        return .success(s)
    }

    private static func map(_ err: NSDictionary?) -> AudirvanaError {
        let n = (err?[NSAppleScript.errorNumber] as? Int) ?? 0
        let m = (err?[NSAppleScript.errorMessage] as? String) ?? "unknown"
        switch n {
        case -1743, -1744: return .notPermitted
        case -600, -609: return .notRunning
        default: return .scriptError(n, m)
        }
    }

    /// One batched round-trip (~0.3 s): state, title, artist, album, duration, position, url.
    func snapshot() -> Result<PlayerSnapshot, AudirvanaError> {
        guard isInstalled else { return .failure(.notInstalled) }
        guard isRunning else { return .failure(.notRunning) }
        let src = """
        tell application id "\(AudirvanaClient.bundleID)"
            get {player state, playing track title, playing track artist, playing track album, playing track duration, player position, playing track url}
        end tell
        """
        switch compiled(src, cache: &snapshotScript) {
        case .failure(let e): return .failure(e)
        case .success(let script):
            var err: NSDictionary?
            let res = script.executeAndReturnError(&err)
            if let err = err { return .failure(Self.map(err)) }
            guard res.numberOfItems >= 7 else { return .failure(.scriptError(0, "unexpected result \(res)")) }
            let takenAt = Date()
            let stateDesc = res.atIndex(1)
            let state = stateDesc.flatMap { PlayerState(enumCode: $0.enumCodeValue) }
                ?? stateDesc.flatMap { $0.stringValue }.flatMap { PlayerState(name: $0) } ?? .stopped
            let title = res.atIndex(2)?.stringValue ?? ""
            let artist = res.atIndex(3)?.stringValue ?? ""
            let album = res.atIndex(4)?.stringValue ?? ""
            let duration = Int(res.atIndex(5)?.int32Value ?? 0)
            let position = res.atIndex(6)?.doubleValue ?? 0
            let url = res.atIndex(7)?.stringValue ?? ""
            let track = (title.isEmpty && artist.isEmpty && url.isEmpty) ? nil
                : TrackInfo(title: title, artist: artist, album: album, durationSec: duration, url: url)
            return .success(PlayerSnapshot(state: state, track: track, positionSec: position, takenAt: takenAt))
        }
    }

    private var artScript: NSAppleScript?

    /// Audirvana's own cover art for the playing track (TIFF, ~1500×1500), downscaled to a JPEG ≤ maxPixel.
    /// nil when no art / not running / not permitted.
    func artworkJPEG(maxPixel: Int = 600) -> Data? {
        guard isRunning else { return nil }
        let src = "tell application id \"\(AudirvanaClient.bundleID)\" to get playing track airfoillogo"
        guard case .success(let script) = compiled(src, cache: &artScript) else { return nil }
        var err: NSDictionary?
        let res = script.executeAndReturnError(&err)
        if err != nil { return nil }
        let tiff = res.data
        guard tiff.count > 64 else { return nil }
        return AudirvanaClient.jpegThumbnail(from: tiff, maxPixel: maxPixel)
    }

    static func jpegThumbnail(from data: Data, maxPixel: Int, quality: CGFloat = 0.85) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// Ask Audirvana to push `…playerStatus` distributed notifications on track/state changes.
    func armEvents() -> Result<Void, AudirvanaError> {
        guard isRunning else { return .failure(.notRunning) }
        let src = "tell application id \"\(AudirvanaClient.bundleID)\" to set event types reported to TrackChanged"
        switch compiled(src, cache: &armScript) {
        case .failure(let e): return .failure(e)
        case .success(let script):
            var err: NSDictionary?
            script.executeAndReturnError(&err)
            if let err = err { return .failure(Self.map(err)) }
            return .success(())
        }
    }

    /// noErr (0) = allowed; -1743 denied; -1744 needs consent (only when ask == false); -600 target not running.
    /// With ask == true this BLOCKS until the user answers the Automation prompt — call off the main thread.
    func preflightAutomationPermission(ask: Bool) -> OSStatus {
        guard isRunning else { return OSStatus(procNotFound) }
        let target = NSAppleEventDescriptor(bundleIdentifier: AudirvanaClient.bundleID)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc!, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
    }

    /// Observe Audirvana's push notifications and launch/terminate. Callbacks arrive on the main queue.
    func start(onPlayerStatus: @escaping (_ status: String, _ trackURL: String?) -> Void,
               onLaunch: @escaping () -> Void,
               onTerminate: @escaping () -> Void) {
        let dnc = DistributedNotificationCenter.default()
        observers.append(dnc.addObserver(forName: AudirvanaClient.statusNotification, object: nil, queue: .main) { note in
            let status = (note.userInfo?["PlayerStatus"] as? String) ?? "?"
            let url = note.userInfo?["PlayingTrackURL"] as? String
            onPlayerStatus(status, url)
        })
        let wnc = NSWorkspace.shared.notificationCenter
        observers.append(wnc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == AudirvanaClient.bundleID else { return }
            onLaunch()
        })
        observers.append(wnc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == AudirvanaClient.bundleID else { return }
            onTerminate()
        })
    }
}
