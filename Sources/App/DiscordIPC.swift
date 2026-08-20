import Foundation
import Darwin

/// Minimal Discord local-IPC client (works with the official client and arRPC).
/// Callbacks (`onReady`, `onDisconnect`) fire on the reader thread — hop to your own queue.
final class DiscordIPC {
    let clientId: String
    var onReady: ((_ isArRPC: Bool, _ username: String) -> Void)?
    var onDisconnect: (() -> Void)?
    private(set) var isConnected = false
    private(set) var connectedPath: String?

    private var fd: Int32 = -1
    private var reader: Thread?
    private let writeLock = NSLock()

    init(clientId: String) { self.clientId = clientId }

    static func confstrTempDir() -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        return n > 0 ? String(cString: buf) : nil
    }

    static func existingCandidatePaths() -> [String] {
        DiscordSocketLocator.candidatePaths(env: ProcessInfo.processInfo.environment, confstrTmp: confstrTempDir())
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// Tries every existing `discord-ipc-N` path; on success performs the handshake and starts the reader.
    @discardableResult
    func connect() -> Bool {
        if isConnected { return true }
        for path in DiscordIPC.existingCandidatePaths() {
            let s = socket(AF_UNIX, SOCK_STREAM, 0)
            guard s >= 0 else { continue }
            var one: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let ok = withUnsafeMutablePointer(to: &addr.sun_path) { p -> Bool in
                p.withMemoryRebound(to: CChar.self, capacity: 104) { dst in
                    guard path.utf8.count < 104 else { return false }
                    _ = path.withCString { strcpy(dst, $0) }
                    return true
                }
            }
            guard ok else { Darwin.close(s); continue }
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard rc == 0 else { Log.d("connect \(path) failed: \(String(cString: strerror(errno)))"); Darwin.close(s); continue }
            fd = s
            connectedPath = path
            isConnected = true
            send(op: .handshake, json: ["v": 1, "client_id": clientId])
            let t = Thread { [weak self] in self?.readLoop(fd: s) }
            t.name = "discord-ipc-reader"
            reader = t
            t.start()
            Log.i("connected to Discord IPC at \(path)")
            return true
        }
        return false
    }

    /// SET_ACTIVITY; nil clears the presence.
    func setActivity(_ activity: DiscordActivity?) {
        guard isConnected else { return }
        var actObj: Any = NSNull()
        if let a = activity, let data = try? JSONEncoder().encode(a),
           let obj = try? JSONSerialization.jsonObject(with: data) { actObj = obj }
        send(op: .frame, json: ["cmd": "SET_ACTIVITY",
                                "args": ["pid": Int(getpid()), "activity": actObj],
                                "nonce": UUID().uuidString])
    }

    func close() {
        guard fd >= 0 else { return }
        let s = fd
        fd = -1
        isConnected = false
        shutdown(s, SHUT_RDWR)
        Darwin.close(s)
    }

    private func send(op: IPCOpcode, json: [String: Any]) {
        guard let payload = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return }
        sendRaw(IPCFrameCodec.encode(op: op, payload: payload))
    }

    private func sendRaw(_ data: Data) {
        writeLock.lock(); defer { writeLock.unlock() }
        guard fd >= 0 else { return }
        var sent = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            while sent < data.count {
                let n = Darwin.send(fd, raw.baseAddress!.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { Log.w("IPC write failed: \(String(cString: strerror(errno)))"); break }
                sent += n
            }
        }
    }

    private func readLoop(fd s: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        defer {
            if fd == s { fd = -1; isConnected = false; Darwin.close(s) }
            Log.i("Discord IPC disconnected")
            onDisconnect?()
        }
        while true {
            let n = read(s, &chunk, chunk.count)
            if n <= 0 { return }
            buffer.append(chunk, count: n)
            while let (op, payload) = IPCFrameCodec.decode(buffer: &buffer) {
                handle(op: op, payload: payload)
            }
        }
    }

    private func handle(op: UInt32, payload: Data) {
        let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
        switch IPCOpcode(rawValue: op) {
        case .ping:
            sendRaw(IPCFrameCodec.encode(op: .pong, payload: payload))
        case .close:
            Log.w("Discord closed IPC: \(String(decoding: payload, as: UTF8.self))")
            close()
        case .frame:
            let evt = obj?["evt"] as? String
            if evt == "READY" {
                let user = (obj?["data"] as? [String: Any])?["user"] as? [String: Any]
                let username = (user?["username"] as? String) ?? "?"
                let isArRPC = username == "arrpc" || (user?["id"] as? String) == "1045800378228281345"
                Log.i("Discord READY as \(username)\(isArRPC ? " (arRPC)" : "")")
                onReady?(isArRPC, username)
            } else if evt == "ERROR" {
                Log.w("Discord ERROR: \(String(decoding: payload, as: UTF8.self))")
            } else {
                Log.d("IPC frame: \(String(decoding: payload.prefix(300), as: UTF8.self))")
            }
        default:
            Log.d("IPC op \(op) ignored")
        }
    }
}
