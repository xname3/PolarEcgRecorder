import Foundation
import PDFKit
import Testing
@testable import PolarEcgRecorder

@MainActor
struct ECGReviewTests {
    private let origin: UInt64 = 1_800_000_000_000

    private func signal(seconds: Int = 12, skip: Int? = nil, motion: Int? = nil) -> [ECGSample] {
        (0..<(seconds * 130)).map { i in
            let phase = i % 104
            var value = Int32(sin(Double(i) / 5) * 55)
            if i / 104 != skip {
                if phase == 25 { value = 600 }
                if phase == 28 { value = (i / 104).isMultiple(of: 2) ? -530 : -780 }
            }
            if motion == i { value = -19_000 }
            return ECGSample(timestamp: origin + UInt64(i * 1000 / 130), microVolts: value, isEvent: false)
        }
    }

    private func analyze(_ samples: [ECGSample], enabled: Bool = true) -> ECGReview {
        ECGReview(ecg: samples, hr: [], rr: [], range: origin..<(origin + 12_000), experimental: enabled)
    }

    @Test func qualitySeparatesArtifactsFromRawFlagsAndDataLoss() throws {
        let samples = signal(motion: 195)
        let result = analyze(samples)
        #expect(result.timeline.segments[0].quality == .good)
        #expect(result.timeline.segments[1].issue == .amplitude)
        #expect(result.timeline.quality(in: origin..<(origin + 1000)) == .good)
        #expect(result.timeline.quality(in: origin..<(origin + 1001)) == .low)
        #expect(samples[195].microVolts == -19_000 && !samples[195].isCorrupt)
        var live = LiveSignalQuality()
        let grades = samples.compactMap { live.receive($0) }
        #expect(grades.prefix(2) == [.good, .low])
        let data = signal(seconds: 1)
        func classify(_ v: (Int) -> Int32) -> QualitySegment.Issue? {
            let modified = data.enumerated().map { i, sample in
                ECGSample(timestamp: sample.timestamp, microVolts: v(i), isEvent: false)
            }
            return analyze(modified).timeline.segments[0].issue
        }
        #expect(classify { _ in 2 } == .flat)
        #expect(classify { $0.isMultiple(of: 2) ? 250 : -250 } == .noise)
        #expect(classify { $0 < 50 ? 0 : 3200 } == .baseline)
        let hr = [HRSample(timestamp: origin + 10, bpm: 73, contact: .lost)]
        let timeline = QualityTimeline(ecg: samples, hr: hr, range: origin..<(origin + 12_000))
        #expect(timeline.segments[0].issue == .contact)
        #expect(timeline.quality(in: (origin - 10)..<(origin + 5)) == .unknown)
        let missing = QualityTimeline(ecg: [], hr: [], range: 0..<UInt64.max)
        #expect(missing.segments.count <= 2)
        #expect(missing.quality(in: 1..<2) == .unknown)
    }

    @Test func aMissingTickAtTheSecondBoundaryStillBreaksContinuity() {
        var samples = signal(seconds: 4)
        samples.remove(at: 130)
        let timeline = analyze(samples).timeline
        #expect(timeline.segments[0].quality == .good)
        #expect(timeline.segments[1].issue == .gap)
        #expect(timeline.segments[2].quality == .good)
        var live = LiveSignalQuality()
        #expect(samples.compactMap { live.receive($0) } == [.good, .low, .good])
    }

    @Test func intervalReviewRequiresUsableSignalAndKeepsBiphasicFiducial() throws {
        let samples = signal(skip: 7)
        let observed = analyze(samples)
        let item = try #require(observed.intervals.first)
        #expect(item.kind == .long)
        #expect(item.duration == 1600 && item.typical == 800)
        #expect(observed.intervals.count == 1)
        #expect(analyze(signal()).intervals.isEmpty)
        #expect(analyze(samples, enabled: false).peaks.isEmpty)
        var gap = samples
        gap.remove(at: 754)
        #expect(analyze(gap).intervals.isEmpty)
        #expect(analyze(signal(skip: 7, motion: 754)).intervals.isEmpty)
        var flagged = samples
        flagged[754] = ECGSample(timestamp: samples[754].timestamp, microVolts: 50, isEvent: false, isCorrupt: true)
        #expect(analyze(flagged).intervals.isEmpty)
        let inverted = samples.map { ECGSample(timestamp: $0.timestamp, microVolts: -$0.microVolts, isEvent: false) }
        #expect(analyze(inverted).intervals.first?.duration == 1600)
    }

    @Test func delayedPacketDoesNotBecomeABeatAndAmbiguousTimesRemainEmpty() throws {
        let peaks = analyze(signal(skip: 7)).peaks
        let peak = try #require(peaks.first { $0.separation == 1600 })
        let received = peak.time + 1800
        let packets = [HRVSample(timestamp: received, rmssd: nil, rrIntervals: [800, 800, 1601, 800], contact: .detected)]
        let range = origin..<(origin + 12_000)
        let result = RRAlignment.align(packets, peaks: peaks, range: range)
        #expect(result.map(\.duration) == [800, 800, 1601, 800])
        #expect(result[2].packetTime == received)
        #expect(result[2].estimatedEnd == received - 800)
        #expect(result[2].ecgTime == peak.time)
        #expect(result[2].errorMS == -1)
        let even = HRVSample(timestamp: received, rmssd: nil, rrIntervals: [800, 800, 800, 800])
        #expect(RRAlignment.align([even], peaks: analyze(signal()).peaks, range: range).allSatisfy { $0.ecgTime == nil })
        let lost = HRVSample(timestamp: received, rmssd: nil, rrIntervals: [800, 800, 1601, 800], contact: .lost)
        #expect(RRAlignment.align([lost], peaks: peaks, range: range).allSatisfy { $0.estimatedEnd == nil && $0.ecgTime == nil })
        #expect(RRAlignment.align(packets, peaks: peaks, range: origin..<received).isEmpty)
    }

    @Test func firstWindowIncludesDelayedPressAndDoesNotShiftTheMark() throws {
        let mark = origin + 30_000
        for span in [ECGViewingWindow.long, .event] {
            let view = ECGRecordingViewport(samples: [], events: [mark], window: span, isEventClip: true)
            #expect(view.eventOffset(for: mark) == (span == .long ? 20 : 0))
            #expect(view.origin == origin && view.end == mark + 15_000)
        }
        let note = SymptomNote(symptom: .missed, text: "example", position: .changing, activity: .lifting,
                               intensity: 3, secondsBeforePress: 5, accompanying: [.strongBeat])
        #expect(note.estimatedTime(for: mark) == mark - 5000)
        #expect(note.estimatedTime(for: 1000) == nil)
        #expect(SymptomNote(secondsBeforePress: 0).estimatedTime(for: mark) == mark)
        #expect(SymptomNote(secondsBeforePress: -1).estimatedTime(for: mark) == nil)
        #expect(SymptomNote(secondsBeforePress: 31).estimatedTime(for: mark) == nil)
        #expect(try JSONDecoder().decode(SymptomNote.self, from: JSONEncoder().encode(note)) == note)
    }

    @Test func calipersUseRealSamplesAndRejectGaps() throws {
        var samples = signal()
        var cursors = ECGCalipers(snap: true)
        cursors.place(at: samples[24].timestamp, samples: samples)
        #expect(cursors.first == 25)
        cursors.place(at: samples[129].timestamp, samples: samples)
        let m = try #require(cursors.measurement(in: samples))
        #expect(m.duration == 800 && m.difference == 0)
        cursors.step(1, samples: samples)
        #expect(cursors.second == 130)
        let missing = samples.remove(at: 155)
        cursors.place(at: missing.timestamp, samples: samples)
        #expect(cursors.second == 130)
        #expect(ECGMeasurement(m.b, m.a) == m)
        #expect(ECGMeasurement(m.a, m.a) == nil)
    }

    @Test func reassessAfterBadIntervals() {
        #expect(RRVariability.assess([820, 810]) == .insufficient)
        #expect(RRVariability.assess([810, 1600]) == .irregular)
        #expect(RRVariability.assess([1600] + Array(repeating: 800, count: 38)) == .available(0))
    }

    @Test func measurementExcerptRespectsRecordingAndSelectionBoundaries() throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try PrivateFiles.prepareDirectory(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: Double(origin) / 1000)))
        let samples = signal(seconds: 4)
        storage.appendECGBatch(samples.map { ($0.timestamp, $0.microVolts, false) })
        storage.stopSession()
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        let entry = try #require(catalog.entries.first)
        let extent = try #require(entry.extent)
        let measurement = try #require(ECGMeasurement(.init(samples[1]), .init(samples[518])))
        let request = ReportRequest(catalog: catalog, selection: catalog.selection(group: entry.group),
                                    measurement: measurement, measurementRoot: entry.group.recordingRootKey)
        let document = try ReportDocument(request)
        #expect(document.sections.count == 1)
        let section = try #require(document.sections.first)
        #expect(section.range == extent)
        #expect(section.measurement == measurement)
        #expect(!ReportSignalReader(catalog: catalog).read(section, includeVitals: false).incomplete(in: extent))
        let period = (origin + 1000)..<(origin + 4000)
        let restricted = ReportRequest(catalog: catalog, selection: catalog.selection(period: period, includingRecordings: true),
                                       measurement: measurement, measurementRoot: entry.group.recordingRootKey)
        #expect(throws: DataIntegrityError.self) { try ReportDocument(restricted) }
    }

    @Test func optionalAnalysisAndContextAreScopedToTheSelectedEvent() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try PrivateFiles.prepareDirectory(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: Double(origin) / 1000)))
        let data = signal(seconds: 45, skip: 31, motion: 1800)
        storage.appendECGBatch(data.map { ($0.timestamp, $0.microVolts, false) })
        let mark = origin + 30_000
        for i in 1...44 {
            storage.appendHeartRate(.init(timestamp: origin + UInt64(i * 1000), bpm: 75,
                                          rrIntervals: i == 27 ? [1600, 800] : [800], contact: .detected))
        }
        #expect(storage.markEvent(timestamp: mark))
        #expect(storage.markEvent(timestamp: mark + 7000))
        storage.stopSession()
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        let group = try #require(catalog.entries.first?.group)
        let note = SymptomNote(symptom: .pause, text: "ChosenNote", position: .seated, activity: .resting,
                               intensity: 2, secondsBeforePress: 5, accompanying: [.strongBeat])
        let a = ECGMeasurement.Point(data[3145]), b = ECGMeasurement.Point(data[3353])
        var request = ReportRequest(catalog: catalog, selection: ReportSelection(marks: [mark]),
                                    notes: [mark: note, mark + 7000: SymptomNote(text: "ExcludedNote")],
                                    localization: AppLocalization(language: "sk"), trace: .both,
                                    rrGraph: true, detail: true, measurement: ECGMeasurement(a, b),
                                    measurementRoot: group.recordingRootKey)
        let pdf = try await ReportExporter.create(request)
        defer { try? FileManager.default.removeItem(at: pdf.deletingLastPathComponent()) }
        let document = try #require(PDFDocument(url: pdf))
        let text = try #require(document.string)
        #expect(text.contains("ChosenNote") && !text.contains("ExcludedNote"))
        #expect(text.contains("50 mm/s") && text.contains("25 mm/s"))
        #expect(text.contains("Odhadovaný čas pocitu"))
        #expect(text.contains("Moje meranie"))
        #expect(document.pageCount <= 4)
        Attachment.record(Array(try Data(contentsOf: pdf)), named: "review-fixture.pdf")
        request.analysis = true
        request.csv = true
        let anonymous = try await ReportExporter.create(request)
        defer { try? FileManager.default.removeItem(at: anonymous.deletingLastPathComponent()) }
        let archive = try Data(contentsOf: anonymous)
        #expect(archive.range(of: Data("Event-Context.json".utf8)) == nil)
        request.includeContext = true
        let url = try await ReportExporter.create(request)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let zip = try Data(contentsOf: url)
        for file in ["ECG-RAW.csv","Signal-Quality.csv","RR-Alignment.csv","Interval-Candidates.csv",
                     "ECG-Peaks.csv","Metadata.json","Event-Context.json"] {
            #expect(zip.range(of: Data(file.utf8)) != nil)
        }
        Attachment.record(Array(zip), named: "review-fixture.zip")
        request.measurementRoot = "not-selected"
        #expect(throws: DataIntegrityError.self) { try ReportDocument(request) }
    }
}
