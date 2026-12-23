/// Turns a microphone power reading into how full the level meter is.
public enum MicLevel {
    /// The quietest reading that still shows on the meter.
    static let floorDecibels = -50.0

    /// 0 (silent) to 1 (full scale). A reading that is not a number shows as silent.
    public static func fraction(decibels: Double) -> Double {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels - floorDecibels) / -floorDecibels))
    }
}
