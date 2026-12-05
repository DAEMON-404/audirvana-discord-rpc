import Foundation

/// Discord local IPC opcodes (8-byte little-endian header: uint32 opcode, uint32 length; then JSON).
public enum IPCOpcode: UInt32 { case handshake = 0, frame = 1, close = 2, ping = 3, pong = 4 }

public enum IPCFrameCodec {
    public static func encode(op: IPCOpcode, payload: Data) -> Data {
        var d = Data(capacity: 8 + payload.count)
        var o = op.rawValue.littleEndian, l = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &o) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: &l) { d.append(contentsOf: $0) }
        d.append(payload)
        return d
    }

    /// Consumes one complete frame from `buffer`; returns nil (buffer untouched) if incomplete.
    public static func decode(buffer: inout Data) -> (op: UInt32, payload: Data)? {
        guard buffer.count >= 8 else { return nil }
        let op: UInt32 = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }.littleEndian
        let len: UInt32 = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }.littleEndian
        let total = 8 + Int(len)
        guard buffer.count >= total else { return nil }
        let payload = buffer.subdata(in: 8..<total)
        buffer.removeSubrange(0..<total)
        return (op, payload)
    }
}
