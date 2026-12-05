import Foundation

/// Detects seeks: if the observed position drifted from the expected (last + elapsed) by more than `tolerance` seconds.
public enum PositionTracker {
    public static func needsResync(lastPos: Double, lastAt: Date, newPos: Double, newAt: Date, tolerance: Double = 3) -> Bool {
        let expected = lastPos + newAt.timeIntervalSince(lastAt)
        return abs(newPos - expected) > tolerance
    }
}
