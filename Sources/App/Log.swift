import Foundation

enum LogLevel: Int, Comparable {
    case debug = 0, info, warn, error
    static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }
    init(name: String) {
        switch name.lowercased() {
        case "debug": self = .debug
        case "warn", "warning": self = .warn
        case "error": self = .error
        default: self = .info
        }
    }
    var tag: String { switch self { case .debug: return "DEBUG"; case .info: return "INFO"; case .warn: return "WARN"; case .error: return "ERROR" } }
}

/// Timestamped line logger to stderr (launchd redirects it to ~/Library/Logs/audirvana-rpc.log).
enum Log {
    nonisolated(unsafe) static var level: LogLevel = .info
    private static let fmt: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()
    private static let lock = NSLock()

    static func log(_ lvl: LogLevel, _ msg: @autoclosure () -> String) {
        guard lvl >= level else { return }
        let line = "\(fmt.string(from: Date())) [\(lvl.tag)] \(msg())\n"
        lock.lock(); defer { lock.unlock() }
        FileHandle.standardError.write(Data(line.utf8))
    }
    static func d(_ m: @autoclosure () -> String) { log(.debug, m()) }
    static func i(_ m: @autoclosure () -> String) { log(.info, m()) }
    static func w(_ m: @autoclosure () -> String) { log(.warn, m()) }
    static func e(_ m: @autoclosure () -> String) { log(.error, m()) }
}
