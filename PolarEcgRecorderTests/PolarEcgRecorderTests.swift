import Foundation
import Testing
import PDFKit
@testable import PolarEcgRecorder

@MainActor
struct PolarEcgRecorderTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func liveActivityIntentRejectsAnEventWithoutECG() async {
        #expect(!PolarManager.shared.isECGReady)
        var rejected = false
        do { _ = try await MarkEventIntent().perform() }
        catch { rejected = true }
        #expect(rejected)
    }

    @Test func recordingPreservesRawSamplesFlagsAndEveryEvent() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        #expect(storage.startNewSession())
        #expect(!storage.startNewSession())
        #expect(storage.getGroupedSessions().isEmpty)
        storage.appendECGBatch([(1000, 300_123, false), (1008, Int32.min, true)])
        storage.markEvent(timestamp: 1010)
        storage.markEvent(timestamp: 1010)
        storage.appendECG(timestamp: 1016, microVolts: -321)
        storage.markEvent(timestamp: 1020) // No later ECG sample: the event must still survive.
        storage.stopSession()
        let group = try #require(storage.getGroupedSessions().first)
        let samples = ECGAnalyzer.parseECG(group.ecgURL)
        #expect(samples.map(\.microVolts) == [300_123, Int32.min, -321])
        #expect(samples[1].isCorrupt)
        #expect(samples[2].isEvent)
        #expect(ECGAnalyzer.eventTimestamps(group: group) == [1010, 1010, 1020])
        #expect(group.allURLs.count == 4)
        #expect(storage.startNewSession())
        storage.appendECG(timestamp: 2000, microVolts: 42)
        storage.stopSession()
        #expect(storage.getGroupedSessions().count == 2)
        #expect(ECGAnalyzer.parseECG(group.ecgURL).count == 3)
    }

    @Test func eventWindowKeepsThirtySecondsBeforeAndFifteenAfterLatestMark() {
        var window = EventCaptureWindow(markedAt: 100_000)
        #expect(window.start == 70_000)
        #expect(window.end == 115_000)
        #expect(!window.contains(69_999))
        #expect(window.contains(70_000))
        #expect(window.contains(114_999))
        #expect(!window.contains(115_000))
        window.extend(markedAt: 120_000)
        #expect(window.start == 70_000)
        #expect(window.end == 135_000)
        window.extend(markedAt: 110_000)
        #expect(window.end == 135_000)
    }

    @Test func hourlyRotationPreservesBoundarySamplesAndDelayedPackets() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: 0)))
        storage.appendECGBatch([(3_599_992, 101, false), (3_600_000, 202, true), (3_600_008, 303, false)])
        storage.appendHeartRate(.init(timestamp: 3_600_001, bpm: 80, rrIntervals: [750], rmssd: 0))
        storage.appendHeartRate(.init(timestamp: 3_599_500, bpm: 75)) // Delivered after the ECG crossed the boundary.
        #expect(storage.markEvent(timestamp: 3_600_003))
        storage.appendECG(timestamp: 3_600_016, microVolts: 404)
        #expect(storage.getGroupedSessions().isEmpty)
        storage.stopSession()
        let groups = storage.getGroupedSessions().sorted { ($0.partNumber ?? 0) < ($1.partNumber ?? 0) }
        #expect(groups.count == 2)
        let first = try #require(groups.first)
        let second = try #require(groups.last)
        #expect(first.recordingRootKey == second.recordingRootKey)
        #expect(first.partNumber == 1 && second.partNumber == 2)
        #expect(ECGAnalyzer.parseECG(first.ecgURL).map(\.microVolts) == [101])
        #expect(ECGAnalyzer.parseECG(second.ecgURL).map(\.microVolts) == [202, 303, 404])
        #expect(ECGAnalyzer.parseECG(second.ecgURL).last?.isEvent == true)
        #expect(ECGAnalyzer.parseHR(first.hrURL).map(\.bpm) == [75])
        #expect(ECGAnalyzer.parseHR(second.hrURL).map(\.bpm) == [80])
        #expect(ECGAnalyzer.parseHRV(second.hrvURL).first?.rrIntervals == [750])
        let raw = try String(contentsOf: #require(first.ecgURL), encoding: .utf8)
        #expect(raw.components(separatedBy: "timestamp,microvolts,event").count == 2)
    }

    @Test func eventClipRemainsWholeAcrossContinuousPartBoundary() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let continuous = StorageManager(directory: folder)
        let event = StorageManager(directory: folder)
        #expect(continuous.startNewSession(at: Date(timeIntervalSince1970: 0)))
        #expect(event.startNewSession(mode: .event, at: Date(timeIntervalSince1970: 3600)))
        let window = EventCaptureWindow(markedAt: 3_600_000)
        let samples: [(UInt64, Int32, Bool)] = [
            (window.start, 100, false), (3_599_992, 200, false),
            (3_600_008, 300, false), (window.end - 1, 400, false)
        ]
        continuous.appendECGBatch(samples)
        event.appendECGBatch(samples)
        #expect(event.markEvent(timestamp: 3_600_000))
        #expect(continuous.getGroupedSessions().isEmpty)
        event.stopSession()
        let clip = try #require(continuous.getGroupedSessions().first)
        #expect(clip.isEventClip)
        #expect(clip.partNumber == nil)
        #expect(ECGAnalyzer.parseECG(clip.ecgURL).map(\.timestamp) == samples.map { $0.0 })
        #expect(ECGAnalyzer.eventTimestamps(group: clip) == [3_600_000])
        continuous.stopSession()
        #expect(continuous.getGroupedSessions().count == 3)
    }

    @Test func reconnectGapDoesNotCreateInventedHourlyData() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: 0)))
        storage.appendECGBatch([(1000, 10, false), (10_800_000, 20, false)])
        storage.stopSession()
        let groups = storage.getGroupedSessions()
        #expect(Set(groups.compactMap(\.partNumber)) == Set([1, 4]))
        #expect(groups.flatMap { ECGAnalyzer.parseECG($0.ecgURL) }.count == 2)
    }

    @Test func failedRotationPreservesTheCompletedPart() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: 0)))
        let firstURL = try #require(storage.getAllSavedFiles().first { $0.lastPathComponent.hasPrefix("ECG_") })
        let collisionURL = folder.appendingPathComponent(firstURL.lastPathComponent.replacingOccurrences(of: "part0001", with: "part0002"))
        try Data("existing file".utf8).write(to: collisionURL)
        storage.appendECGBatch([(1000, 123, false), (3_600_000, 456, false)])
        storage.stopSession()
        #expect(ECGAnalyzer.parseECG(firstURL).map(\.microVolts) == [123])
        #expect(try String(contentsOf: collisionURL, encoding: .utf8) == "existing file")
    }

    @Test func eventPDFPrintsTheLastFiveSecondPartialRow() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        #expect(storage.startNewSession(mode: .event, at: Date(timeIntervalSince1970: 1030)))
        let batch: [(UInt64, Int32, Bool)] = (0...11_700).map { index in
            let timestamp = UInt64(1_000_000 + index * 1000 / 130)
            return (timestamp, Int32((index % 30) * 10), false)
        }
        storage.appendECGBatch(batch)
        #expect(storage.markEvent(timestamp: 1_030_000))
        storage.stopSession()
        let group = try #require(storage.getGroupedSessions().first)
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        let request = ReportRequest(catalog: catalog, selection: catalog.selection(group: group))
        let pdfURL = try await ReportExporter.create(request)
        defer { try? FileManager.default.removeItem(at: pdfURL.deletingLastPathComponent()) }
        let pdf = try #require(PDFDocument(url: pdfURL))
        let text = try #require(pdf.string)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
        // At fixed paper speed the final row starts at +10 s and ends at +15 s.
        let lastStrip = formatter.string(from: Date(timeIntervalSince1970: 1040))
        #expect(text.contains(lastStrip))
        #expect(text.contains("5 s"))
        #expect(!text.contains(formatter.string(from: Date(timeIntervalSince1970: 1050))))
        #expect(!text.contains(AppLocalization.current.text("SLOWEST HR")))
        #expect(pdf.pageCount >= 2)
    }

    @Test func failedStartDoesNotClaimRecordingOrOverwriteFiles() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("not-a-directory")
        try Data("keep".utf8).write(to: file)
        let storage = StorageManager(directory: file)
        #expect(!storage.startNewSession())
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
    }

    @Test func missingRRAndInterruptedLedgerKeepECGAndOnlyCompleteMarks() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ECG_test.csv")
        try Data("timestamp,microvolts,event\n1000,100,EVENT|CORRUPT\n1008,110,\n1016,120,\n".utf8).write(to: url)
        var ecg = ECGAnalyzer.parseECG(url)
        var hr: [HRSample] = []
        var hrv: [HRVSample] = []
        let warnings = try ECGAnalyzer.validateDataIntegrity(ecg: &ecg, hr: &hr, hrv: &hrv)
        #expect(!warnings.isEmpty)
        #expect(ecg.first?.isEvent == true && ecg.first?.isCorrupt == true)
        let ledger = folder.appendingPathComponent("EVENT_test.csv")
        try Data("timestamp\n999\n10".utf8).write(to: ledger)
        let group = SessionGroup(sessionKey: "test", ecgURL: url, eventURL: ledger)
        #expect(ECGAnalyzer.eventTimestamps(group: group) == [999])
    }

    @Test func windowUsesTimestampsAndExcludesRightBoundary() {
        let samples = [1000, 1008, 1016, 50_000].map { ECGSample(timestamp: UInt64($0), microVolts: 1, isEvent: false) }
        #expect(ECGWindow.indices(in: samples, from: 1008, to: 1016) == 1..<2)
        #expect(ECGWindow.indices(in: samples, from: 2000, to: 12_000).isEmpty)
        #expect(ECGWindow.indices(in: [], from: 0, to: 10_000).isEmpty)
    }

    @Test func filterRejectsCorruptionAndRestartsAfterGaps() {
        var filter = ECGDisplayFilter()
        #expect(filter.process(ECGSample(timestamp: 1000, microVolts: 300_000, isEvent: false)) == 0)
        let peak = filter.process(ECGSample(timestamp: 1008, microVolts: 301_000, isEvent: false))
        #expect((peak ?? 0) > 900)
        #expect(filter.process(ECGSample(timestamp: 1016, microVolts: Int32.min, isEvent: false, isCorrupt: true)) == nil)
        #expect(filter.process(ECGSample(timestamp: 1024, microVolts: 300_000, isEvent: false)) == 0)
        #expect(filter.process(ECGSample(timestamp: 10_000, microVolts: -200_000, isEvent: false)) == 0)
    }

    @Test func timestampsAnchorNewestSampleAndPreserveGaps() {
        var mapper = ECGTimestampMapper()
        let wall = Date(timeIntervalSince1970: 1000)
        #expect(mapper.map([1_000_000_000, 1_008_000_000], receivedAt: wall) == [999_992, 1_000_000])
        #expect(mapper.map([1_016_000_000], receivedAt: wall.addingTimeInterval(0.5)) == [1_000_008])
        #expect(mapper.map([3_008_000_000], receivedAt: wall.addingTimeInterval(2)) == [1_002_000])
        #expect(mapper.map([0, 8_000_000], receivedAt: wall.addingTimeInterval(3)) == [1_002_992, 1_003_000])
    }

    @Test func flatSignalAndGapsHaveNoInventedHeartRate() {
        let ecg = (0..<650).map { ECGSample(timestamp: UInt64($0 * 8 + ($0 > 300 ? 5000 : 0)), microVolts: 0, isEvent: false) }
        let summary = ECGAnalyzer.analyze(ecgData: ecg)
        #expect(summary.minHRBpm == 0)
        #expect(summary.maxHRBpm == 0)
        #expect(summary.avgHRBpm == 0)
    }

    @Test func pdfExplainsUnavailableExcerptsAndUsesECGDuration() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        #expect(storage.startNewSession())
        let batch: [(UInt64, Int32, Bool)] = (0..<260).map { index in
            let timestamp = UInt64(1_000_000 + index * 1000 / 130)
            let voltage = Int32((index % 20) * 25)
            return (timestamp, voltage, false)
        }
        storage.appendECGBatch(batch)
        storage.stopSession()
        let group = try #require(storage.getGroupedSessions().first)
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        let request = ReportRequest(catalog: catalog, selection: catalog.selection(group: group))
        let pdfURL = try await ReportExporter.create(request)
        defer { try? FileManager.default.removeItem(at: pdfURL.deletingLastPathComponent()) }
        let pdf = try #require(PDFDocument(url: pdfURL))
        let text = try #require(pdf.string)
        #expect(pdf.pageCount >= 1)
        #expect(!text.contains("FULL RECORDED ECG"))
        let l = AppLocalization.current
        #expect(text.contains(l.text("Heart rate excerpts unavailable. A full minute with continuous ECG and sensor heart rate is required.")))
        #expect(text.contains(String(format: l.text("Duration: %.1f s"), locale: .current, 2.0)))
        #expect(!text.contains("No structural anomalies"))
    }
}
