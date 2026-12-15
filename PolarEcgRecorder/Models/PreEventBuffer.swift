import Foundation

/// A volatile history of sensor readings. A mark copies exactly the available
/// prefix into the event writer, even with no continuous recording or preview.
nonisolated struct PreEventBuffer {
    typealias Voltage = (timestamp: UInt64, microVolts: Int32, flagged: Bool)
    private var ecg: [Voltage] = []
    private var heartRate: [HeartRatePacket] = []

    private func cutoff(_ timestamp: UInt64) -> UInt64 {
        timestamp - min(timestamp, UInt64(RecordingPolicy.preEventSeconds * 1_000))
    }

    mutating func receive(_ batch: ArraySlice<Voltage>, at now: UInt64) {
        ecg.append(contentsOf: batch)
        let lower = cutoff(now)
        let count = ecg.prefix(while: { $0.timestamp < lower }).count
        if count > 0 { ecg.removeFirst(count) }
    }

    mutating func receive(_ packet: HeartRatePacket) {
        heartRate.append(packet)
        let lower = cutoff(packet.timestamp)
        heartRate.removeAll { $0.timestamp < lower }
    }

    func write(_ window: EventCaptureWindow, to storage: StorageManager) {
        storage.appendECGBatch(ecg.filter { window.contains($0.timestamp) })
        for packet in heartRate where window.contains(packet.timestamp) {
            storage.appendHeartRate(packet)
        }
    }
}
