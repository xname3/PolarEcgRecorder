import Foundation

/// Every recorder has a serial file queue. The registry hides both active event
/// clips and continuous recordings from history until all their files are closed.
nonisolated private final class ActiveRecordings: @unchecked Sendable {
    private let lock = NSLock()
    private var roots: Set<URL> = []
    func insert(_ root: URL) { lock.withLock { _ = roots.insert(root) } }
    func remove(_ root: URL) { lock.withLock { _ = roots.remove(root) } }
    func contains(_ root: URL) -> Bool { lock.withLock { roots.contains(root) } }
}

/// File state is confined to ioQ; UI callbacks are main-actor isolated. Each
/// instance owns one recording; the app uses separate continuous/event instances.
nonisolated public final class StorageManager: @unchecked Sendable {
    public static let shared = StorageManager()
    private static let active = ActiveRecordings()
    @MainActor var onFailure: ((LocalizedMessage) -> Void)?

    private let directory: URL
    private let ioQ = DispatchQueue(label: "com.ecgpolar.io", qos: .utility)
    private var handles: [String: FileHandle] = [:]
    private var sessionRoot: String?
    private var startedAt: UInt64 = 0
    private var mode: RecordingMode = .continuous
    private var currentPart: Int?
    private var createdParts: Set<Int> = []
    private var lastSync = Date()
    private var ecgEvents: [UInt64] = []
    private var hrEvents: [UInt64] = []

    init(directory: URL = PrivateFiles.root) {
        self.directory = directory
    }

    var latestECGFile: URL? {
        ioQ.sync {
            guard let root = sessionRoot, let part = currentPart else { return nil }
            let key = mode == .continuous ? root + String(format: "_part%04d", part + 1) : root
            return directory.appendingPathComponent("ECG_\(key).csv")
        }
    }

    @discardableResult
    public func startNewSession(mode: RecordingMode = .continuous, at date: Date = Date()) -> Bool {
        ioQ.sync {
            guard sessionRoot == nil else { return false }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            let base = formatter.string(from: date) + (mode == .event ? "_event" : "")
            var root = base
            var suffix = 1
            func firstFile(_ root: String) -> URL {
                let key = mode == .continuous ? root + "_part0001" : root
                return directory.appendingPathComponent("ECG_\(key).csv")
            }
            while FileManager.default.fileExists(atPath: firstFile(root).path) {
                root = "\(base)_\(suffix)"; suffix += 1
            }
            self.mode = mode
            startedAt = UInt64(max(0, date.timeIntervalSince1970 * 1000))
            sessionRoot = root
            Self.active.insert(directory.appendingPathComponent(root))
            createdParts.removeAll()
            ecgEvents.removeAll(); hrEvents.removeAll()
            return openPart(0)
        }
    }

    /// Route by measurement timestamp, not arrival order. A delayed HR packet can
    /// reopen its previous part without duplicating headers or overwriting ECG.
    private func preparePart(for timestamp: UInt64) -> Bool {
        guard sessionRoot != nil else { return false }
        let elapsed = timestamp >= startedAt ? timestamp - startedAt : 0
        let part = mode == .continuous ? Int(elapsed / UInt64(RecordingPolicy.continuousPartSeconds * 1000)) : 0
        return currentPart == part || openPart(part)
    }

    private func openPart(_ part: Int) -> Bool {
        guard let root = sessionRoot else { return false }
        let key = mode == .continuous ? root + String(format: "_part%04d", part + 1) : root
        var created: [URL] = []
        do {
            try closeHandles()
            try PrivateFiles.prepareDirectory(directory)
            for kind in RecordingCSV.allCases {
                let prefix = kind.rawValue
                let url = directory.appendingPathComponent("\(prefix)_\(key).csv")
                if !createdParts.contains(part) {
                    try Data(kind.header.utf8).write(to: url, options: .withoutOverwriting)
                    created.append(url)
                    try PrivateFiles.protect(url)
                }
                let handle = try FileHandle(forWritingTo: url)
                handles[prefix] = handle
                try handle.seekToEnd()
            }
            createdParts.insert(part)
            currentPart = part
            lastSync = Date()
            return true
        } catch {
            fail(error)
            for url in created { try? FileManager.default.removeItem(at: url) }
            return false
        }
    }

    private func closeHandles() throws {
        for handle in handles.values { try handle.synchronize(); try handle.close() }
        handles.removeAll(); currentPart = nil
    }

    private func clearSession() {
        if let root = sessionRoot { Self.active.remove(directory.appendingPathComponent(root)) }
        sessionRoot = nil; currentPart = nil; createdParts.removeAll()
        ecgEvents.removeAll(); hrEvents.removeAll()
    }

    public func stopSession() {
        ioQ.sync {
            do { try closeHandles(); clearSession() }
            catch { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        for handle in handles.values { try? handle.close() }
        handles.removeAll(); clearSession()
        let message = LocalizedMessage("Recording could not be saved: \(error.localizedDescription)")
        DispatchQueue.main.async { self.onFailure?(message) }
    }

    @discardableResult
    public func markEvent(timestamp: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) -> Bool {
        ioQ.sync {
            guard preparePart(for: timestamp) else { return false }
            ecgEvents.append(timestamp); hrEvents.append(timestamp)
            write("\(timestamp)\n", prefix: "EVENT", forceSync: true)
            return sessionRoot != nil
        }
    }

    private func consumeEvent(_ events: inout [UInt64], timestamp: UInt64) -> Bool {
        guard let first = events.first, timestamp >= first else { return false }
        events.removeFirst()
        return true
    }

    public func appendECG(timestamp: UInt64, microVolts: Int32) {
        appendECGBatch([(timestamp, microVolts, false)])
    }

    public func appendECGBatch(_ batch: [(UInt64, Int32, Bool)]) {
        ioQ.async {
            var chunk = ""
            var chunkPart: Int?
            for (timestamp, voltage, corrupt) in batch {
                let elapsed = timestamp >= self.startedAt ? timestamp - self.startedAt : 0
                let part = self.mode == .continuous ? Int(elapsed / UInt64(RecordingPolicy.continuousPartSeconds * 1000)) : 0
                if chunkPart != part {
                    if !chunk.isEmpty { self.write(chunk, prefix: "ECG"); chunk = "" }
                    guard self.preparePart(for: timestamp) else { return }
                    chunkPart = part
                }
                var tags: [String] = []
                if self.consumeEvent(&self.ecgEvents, timestamp: timestamp) { tags.append("EVENT") }
                if corrupt { tags.append("CORRUPT") }
                chunk += "\(timestamp),\(voltage),\(tags.joined(separator: "|"))\n"
            }
            if !chunk.isEmpty { self.write(chunk, prefix: "ECG") }
        }
    }

    public func appendECGBatch(_ batch: [(UInt64, Int32)]) {
        appendECGBatch(batch.map { ($0.0, $0.1, false) })
    }

    func appendHeartRate(_ packet: HeartRatePacket) {
        ioQ.async {
            let timestamp = packet.timestamp
            guard self.preparePart(for: timestamp) else { return }
            let tag = self.consumeEvent(&self.hrEvents, timestamp: timestamp) ? "EVENT" : ""
            let contact = packet.contact.rawValue
            self.write("\(timestamp),\(packet.bpm),\(tag),\(contact)\n", prefix: "HR")
            guard !packet.rrIntervals.isEmpty else { return }
            let value = packet.rmssd.map { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? ""
            let intervals = packet.rrIntervals.map(String.init).joined(separator: ";")
            self.write("\(timestamp),\(value),\(intervals),\(contact)\n", prefix: "HRV")
        }
    }

    private func write(_ text: String, prefix: String, forceSync: Bool = false) {
        guard let handle = handles[prefix] else { return }
        do {
            try handle.write(contentsOf: Data(text.utf8))
            if forceSync || Date().timeIntervalSince(lastSync) >= 2 {
                for file in handles.values { try file.synchronize() }
                lastSync = Date()
            }
        } catch { fail(error) }
    }

    public func getAllSavedFiles() -> [URL] {
        ioQ.sync {
            let all = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            return all.filter { $0.pathExtension == "csv" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
    }

    public func getGroupedSessions() -> [SessionGroup] {
        var groups: [String: SessionGroup] = [:]
        for url in getAllSavedFiles() {
            let name = url.deletingPathExtension().lastPathComponent
            guard let cut = name.firstIndex(of: "_") else { continue }
            let prefix = String(name[..<cut])
            let key = String(name[name.index(after: cut)...])
            let group = SessionGroup(sessionKey: key)
            guard !Self.active.contains(directory.appendingPathComponent(group.recordingRootKey)),
                  let kind = RecordingCSV(rawValue: prefix) else { continue }
            if groups[key] == nil { groups[key] = group }
            switch kind {
            case .ecg: groups[key]?.ecgURL = url
            case .hr: groups[key]?.hrURL = url
            case .rr: groups[key]?.hrvURL = url
            case .events: groups[key]?.eventURL = url
            }
        }
        return groups.values.sorted { $0.sessionKey > $1.sessionKey }
    }

    func remove(_ recording: SavedRecording) throws {
        try remove(recording, deleteUnreferencedNotes: true)
    }

    private func remove(_ recording: SavedRecording, deleteUnreferencedNotes: Bool) throws {
        try ioQ.sync {
            guard !Self.active.contains(directory.appendingPathComponent(recording.id)) else { return }
            guard recording.files.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL }) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            // Either file can be the last copy of a mark. Automatic retention
            // has separate semantics and never requests deletion of notes.
            var unreferenced: Set<UInt64> = deleteUnreferencedNotes
                ? Set(recording.parts.flatMap(ECGAnalyzer.eventTimestamps)) : []
            if !unreferenced.isEmpty {
                // Include active files, which are deliberately hidden from history.
                let ledgers = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                for ledger in ledgers where ledger.lastPathComponent.hasPrefix("EVENT_")
                        && ledger.pathExtension == "csv" && !recording.files.contains(ledger) {
                    if unreferenced.isEmpty { break }
                    unreferenced.subtract(try ECGAnalyzer.readEventLedger(at: ledger))
                }
            }
            for file in recording.files { try FileManager.default.removeItem(at: file) }
            let details = PersonalRecords(directory: directory)
            for mark in unreferenced { try details.save(SymptomNote(), for: mark) }
        }
    }

    func removeExpired(days: Int, now: Date = Date()) throws {
        guard days > 0 else { return }
        for item in SavedRecording.group(getGroupedSessions()) where item.expired(days: days, now: now) {
            try remove(item, deleteUnreferencedNotes: false)
        }
    }
}
