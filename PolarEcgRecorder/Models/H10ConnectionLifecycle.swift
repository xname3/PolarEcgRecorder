import Foundation

nonisolated struct H10Sensor: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let rssi: Int
    let connectable: Bool

    static func isH10(name: String, id: String) -> Bool {
        let parts = name.uppercased().split(separator: " ")
        guard validID(id), parts.contains("H10") else { return false }
        if let printed = parts.last, validID(String(printed)) {
            return printed == id.uppercased()
        }
        return true
    }

    static func validID(_ value: String) -> Bool {
        (6...8).contains(value.count) && value.allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

/// One desired sensor, one transport connection, and one start per ready service.
/// Generation tokens also guard delayed async stream work after disconnect/retry.
nonisolated struct H10ConnectionLifecycle {
    enum Feature: Hashable, Sendable { case heartRate, ecg }
    private(set) var targetID: String?
    private(set) var generation = UUID()
    private(set) var transportConnected = false
    private(set) var reconnecting = false
    private var requested: Set<Feature> = []

    mutating func begin(_ id: String) {
        targetID = id; generation = UUID()
        transportConnected = false; reconnecting = false; requested.removeAll()
    }

    mutating func cancel() -> String? {
        let old = targetID
        targetID = nil; generation = UUID()
        transportConnected = false; reconnecting = false; requested.removeAll()
        return old
    }

    mutating func connected(_ id: String) -> Bool {
        guard targetID == id, !transportConnected else { return false }
        transportConnected = true; reconnecting = false; requested.removeAll()
        return true
    }

    mutating func disconnected(_ id: String) -> Bool {
        guard targetID == id, !reconnecting else { return false }
        transportConnected = false; reconnecting = true
        generation = UUID(); requested.removeAll()
        return true
    }

    mutating func request(_ feature: Feature, id: String) -> Bool {
        guard targetID == id, transportConnected else { return false }
        return requested.insert(feature).inserted
    }

    func accepts(id: String, generation: UUID) -> Bool {
        targetID == id && transportConnected && self.generation == generation
    }
}
