/// Descriptive statistics for a single recording part. A missing HR reading
/// contributes neither a zero nor an inferred beat to the average.
nonisolated public struct SessionSummary: Sendable {
    public let artifactPercent: Double
    public let minHRBpm: Double
    public let maxHRBpm: Double
    public let avgHRBpm: Double
    public let warnings: [String]
}
