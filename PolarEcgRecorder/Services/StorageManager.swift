import Foundation
import SwiftUI
import Combine

// MARK: - Storage Manager
public class StorageManager {
    public static let shared = StorageManager()
    public var eventState: EventState?

    private var ecgHandle: FileHandle?
    private var hrHandle:  FileHandle?
    private var rrHandle:  FileHandle?

    private var sessionStart: Date?
    private let splitInterval: TimeInterval = 3600
    private let ioQ = DispatchQueue(label: "com.ecgpolar.io", qos: .background)
    
    // CRIT-5: Periodic fsync counter
    private var writesSinceSync = 0
    private let syncThreshold = 260  // ~2 seconds of ECG data at 130 Hz
    
    // CRIT-6: Guard against double session start
    private var isSessionActive = false

    private init() {}

    // MARK: - Session lifecycle
    public func startNewSession() { ioQ.async { self.internalStart() } }
    public func stopSession()      { ioQ.async { self.internalStop()  } }

    private func internalStart() {
        // CRIT-6: Guard against double start
        if isSessionActive {
            print("⚠️ StorageManager: startNewSession called while session already active — ignoring")
            return
        }
        internalStop()
        let now = Date()
        sessionStart = now
        isSessionActive = true
        writesSinceSync = 0
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let ts = f.string(from: now)

        ecgHandle = makeHandle(prefix: "ECG", ts: ts, header: "timestamp,microvolts,event\n")
        hrHandle  = makeHandle(prefix: "HR",  ts: ts, header: "timestamp,bpm,event\n")
        rrHandle  = makeHandle(prefix: "HRV", ts: ts, header: "timestamp,rmssd,rr_intervals_ms\n")
        print("✅ Session started: \(ts)")
    }

    private func internalStop() {
        // CRIT-5: Final sync before closing
        ecgHandle?.synchronizeFile()
        hrHandle?.synchronizeFile()
        rrHandle?.synchronizeFile()
        [ecgHandle, hrHandle, rrHandle].forEach { $0?.closeFile() }
        ecgHandle = nil; hrHandle = nil; rrHandle = nil; sessionStart = nil
        isSessionActive = false
        writesSinceSync = 0
    }

    private func rotateIfNeeded() {
        guard let s = sessionStart, Date().timeIntervalSince(s) >= splitInterval else { return }
        isSessionActive = false  // Allow internalStart to proceed
        internalStart()
    }

    private func makeHandle(prefix: String, ts: String, header: String) -> FileHandle? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url  = docs.appendingPathComponent("\(prefix)_\(ts).csv")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: header.data(using: .utf8))
        }
        let h = try? FileHandle(forWritingTo: url)
        h?.seekToEndOfFile()
        return h
    }
    
    // MARK: - Periodic fsync (CRIT-5)
    private func syncIfNeeded() {
        writesSinceSync += 1
        if writesSinceSync >= syncThreshold {
            ecgHandle?.synchronizeFile()
            hrHandle?.synchronizeFile()
            rrHandle?.synchronizeFile()
            writesSinceSync = 0
        }
    }

    // MARK: - Event tag
    private var ecgEventTimestamp: UInt64? = nil
    private var hrEventTimestamp: UInt64? = nil

    public func markEvent() {
        let ts = UInt64(Date().timeIntervalSince1970 * 1000)
        ioQ.async {
            self.ecgEventTimestamp = ts
            self.hrEventTimestamp = ts
        }
    }

    private func consumeEcgEventTag(for ts: UInt64) -> String {
        guard let et = ecgEventTimestamp else { return "" }
        if ts >= et { ecgEventTimestamp = nil; return "EVENT" }
        return ""
    }

    private func consumeHrEventTag(for ts: UInt64) -> String {
        guard let et = hrEventTimestamp else { return "" }
        if ts >= et { hrEventTimestamp = nil; return "EVENT" }
        return ""
    }

    // MARK: - Append helpers
    public func appendECG(timestamp: UInt64, microVolts: Int32) {
        ioQ.async {
            self.rotateIfNeeded()
            let tag = self.consumeEcgEventTag(for: timestamp)
            self.write("\(timestamp),\(microVolts),\(tag)\n", to: self.ecgHandle)
            self.syncIfNeeded()
        }
    }

    /// Batch append with optional CORRUPT flag per sample.
    /// Tuple: (timestamp_ms, raw_voltage, isCorrupt)
    public func appendECGBatch(_ batch: [(UInt64, Int32, Bool)]) {
        ioQ.async {
            self.rotateIfNeeded()
            var chunk = ""
            for (ts, v, isCorrupt) in batch {
                let eventTag = self.consumeEcgEventTag(for: ts)
                // Combine tags: EVENT and/or CORRUPT
                var tags: [String] = []
                if !eventTag.isEmpty { tags.append(eventTag) }
                if isCorrupt { tags.append("CORRUPT") }
                chunk.append("\(ts),\(v),\(tags.joined(separator: "|"))\n")
            }
            self.write(chunk, to: self.ecgHandle)
            self.syncIfNeeded()
        }
    }
    
    /// Legacy batch append without corrupt flag (backward compatible)
    public func appendECGBatch(_ batch: [(UInt64, Int32)]) {
        appendECGBatch(batch.map { ($0.0, $0.1, false) })
    }

    public func appendHR(timestamp: UInt64, bpm: UInt8) {
        ioQ.async {
            self.rotateIfNeeded()  // EDGE-3: rotation now in all append methods
            let tag = self.consumeHrEventTag(for: timestamp)
            self.write("\(timestamp),\(bpm),\(tag)\n", to: self.hrHandle)
            self.syncIfNeeded()
        }
    }

    /// Writes RMSSD and raw RR intervals (ms) to a dedicated HRV file.
    public func appendRR(timestamp: UInt64, rrIntervals: [Int], rmssd: Double) {
        ioQ.async {
            self.rotateIfNeeded()  // EDGE-3: rotation now in all append methods
            let rrs = rrIntervals.map(String.init).joined(separator: ";")
            self.write("\(timestamp),\(String(format: "%.2f", rmssd)),\(rrs)\n", to: self.rrHandle)
            self.syncIfNeeded()
        }
    }

    private func write(_ line: String, to handle: FileHandle?) {
        guard let d = line.data(using: .utf8) else { return }
        handle?.write(d)
    }

    // MARK: - File management
    public func getAllSavedFiles() -> [URL] {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let all  = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "csv" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Groups ECG / HR / HRV files by session timestamp.
    public func getGroupedSessions() -> [SessionGroup] {
        var groups: [String: SessionGroup] = [:]
        for url in getAllSavedFiles() {
            let name = url.deletingPathExtension().lastPathComponent
            // Format: PREFIX_YYYY-MM-DD_HH-mm-ss  →  split on first "_"
            guard let cut = name.firstIndex(of: "_") else { continue }
            let prefix = String(name[name.startIndex..<cut])
            let key    = String(name[name.index(after: cut)...])
            if groups[key] == nil { groups[key] = SessionGroup(sessionKey: key) }
            switch prefix {
            case "ECG": groups[key]?.ecgURL = url
            case "HR":  groups[key]?.hrURL  = url
            case "HRV": groups[key]?.hrvURL = url
            default: break
            }
        }
        return groups.values.filter { !$0.allURLs.isEmpty }.sorted { $0.sessionKey > $1.sessionKey }
    }

    public func deleteFile(at url: URL)            { try? FileManager.default.removeItem(at: url) }
    public func deleteGroup(_ g: SessionGroup) {
        g.allURLs.forEach { deleteFile(at: $0) }
        
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let pdfURL = docs.appendingPathComponent("ECG_Report_\(g.sessionKey).pdf")
        deleteFile(at: pdfURL)
    }
}
