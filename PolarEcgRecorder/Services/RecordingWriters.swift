import Foundation

/// A timed recording still owns the writer while its last packet is in flight.
/// The UI countdown ending must never make that writer available for reuse.
@MainActor
struct ContinuousRecorder {
    let storage: StorageManager
    private(set) var window: ContinuousWindow?

    mutating func start(at date: Date, duration: TimeInterval?) -> Bool {
        guard window == nil, storage.startNewSession(at: date) else { return false }
        window = ContinuousWindow(startedAt: date, duration: duration)
        return true
    }

    /// Returns true when every sample before the deadline has been processed.
    func receive(_ batch: [PreEventBuffer.Voltage]) -> Bool {
        guard let window, let last = batch.last else { return false }
        storage.appendECGBatch(batch.filter { window.contains($0.timestamp) })
        return window.end.map { last.timestamp >= $0 } ?? false
    }

    mutating func stop() {
        guard window != nil else { return }
        storage.stopSession()
        window = nil
    }
}

/// A press before the end extends the clip. A later press starts its own file
/// even if the previous clip is still waiting for its final Bluetooth packet.
@MainActor
final class EventClipRecorder {
    private struct Clip {
        var window: EventCaptureWindow
        let storage: StorageManager
    }

    private let directory: URL
    private var clips: [Clip] = []
    var onFailure: ((LocalizedMessage) -> Void)?

    init(directory: URL = PrivateFiles.root) {
        self.directory = directory
    }

    var end: UInt64? { clips.last?.window.end }
    var nextTimeout: UInt64? { clips.first?.window.drainDeadline }
    var latestECGFile: URL? { clips.last?.storage.latestECGFile }

    func mark(at timestamp: UInt64, history: PreEventBuffer) -> Bool {
        expire(at: timestamp)
        if let index = clips.indices.last, timestamp < clips[index].window.end {
            guard clips[index].storage.markEvent(timestamp: timestamp) else { return false }
            clips[index].window.extend(markedAt: timestamp)
            return true
        }

        let storage = StorageManager(directory: directory)
        storage.onFailure = { [weak self, weak storage] message in
            // A delayed failure on an older file must not close a newer clip.
            self?.clips.removeAll { $0.storage === storage }
            self?.onFailure?(message)
        }
        let date = Date(timeIntervalSince1970: Double(timestamp) / 1000)
        guard storage.startNewSession(mode: .event, at: date) else { return false }
        let window = EventCaptureWindow(markedAt: timestamp)
        history.write(window, to: storage)
        guard storage.markEvent(timestamp: timestamp) else {
            storage.stopSession()
            return false
        }
        clips.append(Clip(window: window, storage: storage))
        return true
    }

    func heartRateStorage(at timestamp: UInt64) -> StorageManager? {
        // HR and RR are timestamped on receipt. An older draining clip has
        // already received its HR data, and the new clip copied the prefix.
        guard let latest = clips.last, latest.window.contains(timestamp) else { return nil }
        return latest.storage
    }

    /// Accepted ECG batches advance monotonically. Write to every overlapping
    /// window before making a completed clip visible to history and export.
    func receive(_ batch: [PreEventBuffer.Voltage]) -> Bool {
        guard !clips.isEmpty, let last = batch.last else { return false }
        for clip in clips {
            clip.storage.appendECGBatch(batch.filter { clip.window.contains($0.timestamp) })
        }
        return close { $0.end <= last.timestamp }
    }

    @discardableResult
    func expire(at timestamp: UInt64) -> Bool {
        close { $0.drainDeadline <= timestamp }
    }

    func stop() {
        _ = close { _ in true }
    }

    private func close(where finished: (EventCaptureWindow) -> Bool) -> Bool {
        let count = clips.count
        while let first = clips.first, finished(first.window) {
            first.storage.stopSession()
            clips.removeFirst()
        }
        return clips.count != count
    }
}
