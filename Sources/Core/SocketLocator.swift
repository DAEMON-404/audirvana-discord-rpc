import Foundation

/// Where Discord (or arRPC) listens: {XDG_RUNTIME_DIR|TMPDIR|TMP|TEMP|/tmp}/discord-ipc-{0…9}.
public enum DiscordSocketLocator {
    public static func candidatePaths(env: [String: String], confstrTmp: String?) -> [String] {
        var bases: [String] = []
        func add(_ s: String?) {
            guard var b = s?.trimmingCharacters(in: .whitespaces), !b.isEmpty else { return }
            while b.hasSuffix("/") && b.count > 1 { b.removeLast() }
            if !bases.contains(b) { bases.append(b) }
        }
        add(env["XDG_RUNTIME_DIR"]); add(env["TMPDIR"]); add(confstrTmp); add(env["TMP"]); add(env["TEMP"]); add("/tmp")
        return bases.flatMap { b in (0..<10).map { "\(b)/discord-ipc-\($0)" } }
    }
}
