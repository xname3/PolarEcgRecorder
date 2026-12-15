import Foundation
import Testing
import PDFKit
@testable import PolarEcgRecorder

@MainActor
struct ExportTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func cancelledExportStopsBeforeReadingOrCreatingOutput() async {
        let request = ReportRequest(catalog: ReportCatalog(groups: []), selection: ReportSelection(marks: []))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ReportExporter.create(request)
        }
        do {
            _ = try await task.value
            Issue.record("Cancelled report produced a file")
        } catch { #expect(error is CancellationError) }
    }

    @Test func customPeriodIncludesTheWholeLocalDayAcrossFallBack() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Bratislava"))
        let noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 12)))
        let period = try #require(ReportScope.custom.interval(now: noon, calendar: calendar, from: noon, through: noon))
        #expect(period.upperBound - period.lowerBound == 25 * 3_600_000)
        let day = try #require(ReportScope.lastDay.interval(now: noon, calendar: calendar, from: noon, through: noon))
        #expect(day.upperBound - day.lowerBound == 24 * 3_600_000)
        #expect(!period.contains(period.upperBound))
    }

    @Test func jitterCanPutTheFastestAndSlowestWindowsBetweenReadings() throws {
        // The 25th and 85th updates arrive 100 ms early. Windows aligned only
        // to readings miss both extrema and pick the wrong minutes.
        let rates = (0..<240).map { i -> HRSample in
            let time = (i == 25 || i == 85) ? i * 1000 - 100 : i * 1000
            let bpm: UInt8 = switch i {
            case 10...24: 100
            case 70...84: 40
            case 120...134: 99
            case 180...194: 41
            default: 70
            }
            return HRSample(timestamp: UInt64(time), bpm: bpm)
        }
        let results = HeartRateExcerptSelector.select(hr: rates, coverage: [0..<240_000], averageSeconds: 15)
        let slow = try #require(results.first)
        let fast = try #require(results.last)
        #expect(slow.bpm == 40)
        #expect(slow.average == 69_001..<84_001)
        #expect(fast.bpm == 100)
        #expect(fast.average == 9_001..<24_001)
        #expect(fast.range == 0..<60_000)
    }

    @Test func truncatedLastRowDoesNotHideTheRecordingFromPeriodReports() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ECG_test_part0001.csv")
        let group = SessionGroup(sessionKey: "test_part0001", ecgURL: url)
        let start: UInt64 = 1_800_000_000_000
        var csv = "timestamp,microvolts,event\n"
        for i in 0..<7800 { csv += "\(start + UInt64(i * 1000 / 130)),300,\n" }
        let period = start..<(start + 60_000)
        for tail in ["180000006", "\(start + 60_000),123", "\(start + 60_000),bad,\n"] {
            try Data((csv + tail).utf8).write(to: url)
            let catalog = ReportCatalog(groups: [group])
            #expect(catalog.entries.first?.extent == period)
            let selected = catalog.selection(period: period, includingRecordings: true)
            #expect(selected.roots == [group.recordingRootKey])
            #expect(ECGAnalyzer.parseECG(url).count == 7800)
        }
    }

    @Test func fullMinuteBetweenSensorTicksRetainsEverySample() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let start: UInt64 = 1_800_000_000_000
        let minute = start..<(start + 60_000)
        // A 130.47 Hz clock with no tick at the beginning of the selection.
        let batch: [(UInt64, Int32, Bool)] = (1...7_828).map { i in
            (start + UInt64(i * 100_000 / 13_047), Int32(i), false)
        }
        let storage = StorageManager(directory: directory)
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: Double(start) / 1000)))
        storage.appendECGBatch(batch)
        for i in 0..<60 {
            storage.appendHeartRate(.init(timestamp: start + UInt64(i * 1000 + 500), bpm: 80))
        }
        storage.stopSession()
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        func document(_ period: Range<UInt64>?) throws -> ReportDocument {
            let selection = catalog.selection(period: period, includingRecordings: true)
            return try ReportDocument(ReportRequest(catalog: catalog, selection: selection, averageSeconds: 60))
        }
        let reader = ReportSignalReader(catalog: catalog)
        for period in [minute, nil] {
            let report = try document(period)
            let section = try #require(report.sections.first)
            #expect(report.sections.count == 1)
            #expect(section.excerpts.map(\.bpm) == [80, 80])
            #expect(section.range.count == 60_000)
            if let period { #expect(section.range == period) }
            let signal = reader.read(section, includeVitals: true)
            #expect(!signal.incomplete(in: section.range))
            #expect(signal.ecg.map(\.timestamp) == batch.map(\.0))
            #expect(signal.ecg.map(\.microVolts) == batch.map(\.1))
            #expect(signal.hr.count == 60)
        }
        #expect(try document((start + 1)..<minute.upperBound).sections.isEmpty)
    }

    @Test func minuteCoverageHonorsBothSampleEdgesAndSelectionBounds() {
        let start: UInt64 = 120_000
        let end = start + 60_000
        for leading: UInt64 in 0...9 {
            for trailing: UInt64 in 1...9 {
                let span = ReportECGTiming.minuteCoverage(first: start + leading, last: end - trailing,
                                                          lowerLimit: start, upperLimit: end)
                if leading <= 8 && trailing <= 8 {
                    #expect(span == start..<end)
                } else {
                    #expect(span == nil)
                }
            }
        }
        // A flag at the start, an earlier gap, or an adjacent flag at the
        // right edge must never be treated as normal sampling phase.
        #expect(ReportECGTiming.minuteCoverage(first: start + 7, last: end - 2,
                                               lowerLimit: start + 7, upperLimit: end) == nil)
        #expect(ReportECGTiming.minuteCoverage(first: start, last: end - 8,
                                               lowerLimit: start, upperLimit: end - 1) == nil)
    }

    @Test func minuteWithMissingOrFlaggedSamplesCannotContributeExtrema() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let start: UInt64 = 1_800_000_000_000
        let storage = StorageManager(directory: directory)
        for badIndex in [0, 3_900, 7_799, nil] {
            #expect(storage.startNewSession(at: Date(timeIntervalSince1970: Double(start) / 1000)))
            let batch: [(UInt64, Int32, Bool)] = (0..<7_800).compactMap { i in
                if badIndex == nil && i == 3_900 { return nil }
                return (start + UInt64(i * 1_000 / 130), 100, i == badIndex)
            }
            storage.appendECGBatch(batch)
            for i in 0..<60 {
                storage.appendHeartRate(.init(timestamp: start + UInt64(i * 1_000 + 500), bpm: 80))
            }
            storage.stopSession()
        }
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        let selection = catalog.selection(period: start..<(start + 60_000), includingRecordings: true)
        let report = try ReportDocument(ReportRequest(catalog: catalog, selection: selection))
        #expect(report.summaries.count == 4)
        #expect(report.summaries.allSatisfy { $0.hasGaps })
        #expect(report.sections.isEmpty)
    }

    @Test func meanRateRejectsSpikesAndRequiresContinuousSignalAndSensorCoverage() {
        let readings = (0..<180).map { i in
            let rate = i == 3 ? 230 : (i < 45 ? 60 : (i >= 120 ? 140 : 90))
            return HRSample(timestamp: UInt64(i * 1000), bpm: UInt8(rate))
        }
        let result = HeartRateExcerptSelector.select(hr: readings, coverage: [0..<180_000])
        #expect(result.map(\.bpm) == [60, 140])
        #expect(result.allSatisfy { $0.range.upperBound - $0.range.lowerBound == 60_000 })
        #expect(result.allSatisfy { $0.average.upperBound - $0.average.lowerBound == 30_000 })
        for seconds in [15, 60] {
            let custom = HeartRateExcerptSelector.select(hr: readings, coverage: [0..<180_000], averageSeconds: seconds)
            #expect(custom.count == 2)
            #expect(custom.allSatisfy { $0.average.upperBound - $0.average.lowerBound == UInt64(seconds * 1000) })
        }
        #expect(HeartRateExcerptSelector.select(hr: readings, coverage: [0..<50_000, 51_000..<110_000]).isEmpty)
        let gap = readings.filter { !(25_000..<36_000).contains($0.timestamp) }
        #expect(HeartRateExcerptSelector.select(hr: gap, coverage: [0..<60_000]).isEmpty)
        #expect(HeartRateExcerptSelector.select(hr: [readings[0], readings[40]], coverage: [0..<180_000]).isEmpty)
    }

    @Test func contactLossSplitsEligibleRunsEvenWithinTheEdgeAllowance() {
        let hr = (0..<60).map { HRSample(timestamp: UInt64($0 * 1000), bpm: 70) }
        for time: UInt64 in [0, 29_500, 59_999] {
            let missing = HRSample(timestamp: time, bpm: 205, contact: .lost)
            let excerpts = HeartRateExcerptSelector.select(hr: hr + [missing], coverage: [0..<60_000])
            #expect(excerpts.isEmpty)
        }
    }

    @Test func sameMillisecondReadingsKeepLaterExtremaAndSurviveOverlappingSources() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        let start: UInt64 = 1_800_000_000_000
        let press = start + 30_000
        let arrival = start + 5_000
        let readings = (0..<120).map {
            HRSample(timestamp: start + UInt64($0 * 1000), bpm: $0 < 60 ? 60 : 110)
        } + [HRSample(timestamp: arrival, bpm: 64)]
        let excerpts = HeartRateExcerptSelector.select(hr: readings, coverage: [start..<(start + 120_000)])
        #expect(excerpts.map(\.bpm) == [60, 110])

        for mode in [RecordingMode.continuous, .event] {
            let date = Date(timeIntervalSince1970: Double(mode == .event ? press : start) / 1000)
            #expect(storage.startNewSession(mode: mode, at: date))
            storage.appendECG(timestamp: arrival, microVolts: 100)
            for (bpm, rr) in [(60, 1000), (64, 938)] {
                storage.appendHeartRate(.init(timestamp: arrival, bpm: UInt8(bpm), rrIntervals: [rr]))
            }
            #expect(storage.markEvent(timestamp: press))
            storage.stopSession()
        }
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        let events = ReportSection.events(selection: ReportSelection(marks: [press]), catalog: catalog)
        let section = try #require(events.first)
        #expect(section.roots.count == 2)
        let signal = ReportSignalReader(catalog: catalog).read(section, includeVitals: true)
        #expect(signal.hr.map(\.bpm) == [60, 64])
        #expect(signal.rr.map(\.rrIntervals) == [[1000], [938]])
    }

    @Test func repeatedCSVStripsUseActualVitalTimesAndBoundedReads() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let start: UInt64 = 1_800_000_000_000
        let hour: UInt64 = 3_600_000
        let storage = StorageManager(directory: directory)
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: Double(start) / 1000)))
        for i in 0..<24 {
            let t = start + UInt64(i) * hour
            // Some parts have ECG far away from their HR rows. Include two
            // arrivals with the same timestamp and a reading at the right edge.
            storage.appendECG(timestamp: t + 300_000, microVolts: -50)
            for offset: UInt64 in [0, 0, 200_000, hour - 1] {
                storage.appendHeartRate(.init(timestamp: t + offset, bpm: UInt8(60 + i), rrIntervals: [800]))
            }
        }
        storage.stopSession()
        let groups = storage.getGroupedSessions()
        let root = try #require(groups.first?.recordingRootKey)
        var loads = 0
        let vitals = ReportVitalIndex { group in
            loads += 1
            return ReportVitalIndex.Rows(group: group)
        }
        let reader = ReportSignalReader(catalog: ReportCatalog(groups: groups), vitals: vitals)
        let edge = start + 12 * hour
        let section = ReportSection(range: (edge - 1)..<(edge + 200_000), marks: [], roots: [root])
        _ = reader.read(section, includeVitals: false)
        #expect(loads == 0)
        for _ in 0..<100 {
            let strip = reader.read(section, includeVitals: true)
            #expect(strip.hr.map(\.bpm) == [71, 72, 72])
            #expect(strip.rr.map(\.timestamp) == [edge - 1, edge, edge])
        }
        #expect(loads == 24)
        let later = ReportSection(range: (edge + hour)..<(edge + hour + 500), marks: [], roots: [root])
        #expect(reader.read(later, includeVitals: true).hr.map(\.bpm) == [73, 73])
        #expect(loads == 25)
    }

    @Test func reportJoinsHourlyBoundariesAndUsesMatchingEventClipOnly() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        let start: UInt64 = 1_800_000_000_000
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: Double(start) / 1000)))
        let boundary = start + 3_600_000
        let batch: [(UInt64, Int32, Bool)] = (0..<7_800).map { i in
            (boundary - 30_000 + UInt64(i * 1000 / 130), Int32(i % 100), false)
        }
        storage.appendECGBatch(batch)
        for i in 0..<60 { storage.appendHeartRate(.init(timestamp: boundary - 30_000 + UInt64(i * 1000), bpm: 65)) }
        #expect(storage.markEvent(timestamp: boundary - 2_000))
        storage.stopSession()
        let clip = StorageManager(directory: directory)
        #expect(clip.startNewSession(mode: .event, at: Date(timeIntervalSince1970: Double(boundary) / 1000)))
        clip.appendECGBatch([(boundary - 32_000, 777, false), (boundary - 31_992, 778, false), (boundary, 999, false)])
        #expect(clip.markEvent(timestamp: boundary - 2_000))
        clip.stopSession()
        let groups = storage.getGroupedSessions()
        let first = try #require(groups.first { $0.partNumber == 1 })
        let catalog = ReportCatalog(groups: groups)
        let selection = catalog.selection(group: first)
        let report = try ReportDocument(ReportRequest(catalog: catalog, selection: selection))
        #expect(catalog.marks == [boundary - 2_000])
        #expect(report.sections.count == 2)
        let reader = ReportSignalReader(catalog: catalog)
        let context = reader.read(try #require(report.sections.first), includeVitals: false)
        #expect(context.ecg.first?.microVolts == 777)
        #expect(context.ecg.filter { $0.timestamp == boundary }.count == 1)
        #expect(context.ecg.first { $0.timestamp == boundary }?.microVolts != 999)
        let excerpt = try #require(report.sections.last)
        #expect(excerpt.excerpts.map(\.bpm) == [65, 65])
        #expect(excerpt.range == (boundary - 30_000)..<(boundary + 30_000))
        #expect(reader.read(excerpt, includeVitals: false).ecg.first?.timestamp == boundary - 30_000)
    }

    @Test func curatedPDFContainsEveryMarkAndOneMinuteMeanExcerptsAtActualScale() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        let start: UInt64 = 1_800_000_000_000
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: Double(start) / 1000)))
        let batch: [(UInt64, Int32, Bool)] = (0..<23_400).map { i in
            (start + UInt64(i * 1000 / 130), Int32(sin(Double(i) / 4) * 600), false)
        }
        storage.appendECGBatch(batch)
        for i in 0..<180 { storage.appendHeartRate(.init(timestamp: start + UInt64(i * 1000), bpm: i < 90 ? 60 : 110)) }
        for mark in [start + 30_123, start + 150_456] { #expect(storage.markEvent(timestamp: mark)) }
        storage.stopSession()
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        let selection = catalog.selection(period: nil, includingRecordings: true)
        let request = ReportRequest(catalog: catalog, selection: selection, localization: AppLocalization(language: "en"))
        let url = try await ReportExporter.create(request)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let pdf = try #require(PDFDocument(url: url))
        let page = try #require(pdf.page(at: 0))
        #expect(abs(page.bounds(for: .mediaBox).width * 25.4 / 72 - 297) < 0.1)
        #expect(abs(page.bounds(for: .mediaBox).height * 25.4 / 72 - 210) < 0.1)
        let text = try #require(pdf.string)
        #expect(text.contains("MANUAL EVENT 1 / 2"))
        #expect(text.contains("MANUAL EVENT 2 / 2"))
        #expect(text.contains(".123"))
        #expect(text.contains(".456"))
        #expect(text.contains("25 mm/s"))
        #expect(text.contains("10 mm/mV"))
        #expect(text.contains("SLOWEST HR"))
        #expect(text.contains("FASTEST HR"))
        #expect(!text.contains("FULL RECORDED ECG"))
        #expect(!text.contains("2027-01-15_08-00-00"))
        Attachment.record(Array(try Data(contentsOf: url)), named: "polar-curated-report.pdf")
    }

    @Test func overlappingEventsStayIndependentOfRecordingExtremaAndUnselectedNotes() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        let start: UInt64 = 1_800_000_000_000
        let first = start + 30_000, second = first + 20_000
        #expect(storage.startNewSession(mode: .event, at: Date(timeIntervalSince1970: Double(start) / 1000)))
        let batch: [(UInt64, Int32, Bool)] = (0..<8_450).map { i in
            (start + UInt64(i * 1000 / 130), Int32(i), false)
        }
        storage.appendECGBatch(batch)
        for i in 0..<65 {
            let rr = i == 1 ? [800, 810] : (i == 2 ? [810, 810] : [])
            storage.appendHeartRate(.init(timestamp: start + UInt64(i * 1000), bpm: 65,
                                          rrIntervals: rr, rmssd: i == 2 ? 0 : nil,
                                          contact: i == 1 ? .lost : .detected))
        }
        #expect(storage.markEvent(timestamp: first))
        #expect(storage.markEvent(timestamp: second))
        storage.stopSession()
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        let selection = catalog.selection(period: start..<(second + 1), includingRecordings: true)
        let request = ReportRequest(catalog: catalog, selection: selection)
        let document = try ReportDocument(request)
        #expect(document.summaries.isEmpty)
        #expect(document.sections.count == 1)
        let section = try #require(document.sections.first)
        #expect(section.marks == [first, second])
        #expect(section.range == start..<(start + 65_000))
        let one = catalog.selection(period: start..<second, includingRecordings: false)
        #expect(one.marks == [first])
        var onlyFirst = ReportRequest(catalog: catalog, selection: one,
                                      notes: [first: SymptomNote(text: "IncludeThis"), second: SymptomNote(text: "OmitThis")])
        let single = try #require(try ReportDocument(onlyFirst).sections.first)
        let signal = ReportSignalReader(catalog: catalog).read(single, includeVitals: true)
        #expect(signal.ecg.count == 5_850)
        #expect(signal.hr.count == 45)
        #expect(!signal.incomplete(in: single.range))
        let url = try await ReportExporter.create(onlyFirst)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let text = try #require(PDFDocument(url: url)?.string)
        #expect(text.contains("IncludeThis"))
        #expect(!text.contains("OmitThis"))
        #expect(!text.contains(AppLocalization.current.text("SLOWEST HR")))
        onlyFirst.ishne = true
        let archive = try await ReportExporter.create(onlyFirst)
        defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
        let zip = try Data(contentsOf: archive)
        for name in ["ECG_Report_RAW_", "ECG-001_Event_", "_ISHNE-130Hz.ecg", "_Sample-Times.csv", "_Event-Marks.csv"] {
            #expect(zip.range(of: Data(name.utf8)) != nil)
        }
        for name in ["_EDF-Plus.edf", "_HRV-RR.csv", "_HR-BPM.csv", "_ECG-RAW.csv"] {
            #expect(zip.range(of: Data(name.utf8)) == nil)
        }
        onlyFirst.edf = true
        onlyFirst.csv = true
        let full = try await ReportExporter.create(onlyFirst)
        defer { try? FileManager.default.removeItem(at: full.deletingLastPathComponent()) }
        Attachment.record(Array(try Data(contentsOf: full)), named: "polar-selected.zip")
    }

    @Test func ishnePreservesIntegerMicrovoltsAndRejectsGapsFlagsAndOverflow() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("signal.ecg")
        let start: UInt64 = 1_800_000_000_123
        let first = ECGSample(timestamp: start, microVolts: -50, isEvent: false)
        let last = ECGSample(timestamp: start + 8, microVolts: 150, isEvent: false)
        for bad in [ECGSample(timestamp: start + 15, microVolts: 0, isEvent: false),
                    ECGSample(timestamp: start + 8, microVolts: 0, isEvent: false, isCorrupt: true),
                    ECGSample(timestamp: start + 8, microVolts: 40_000, isEvent: false)] {
            #expect(throws: ISHNEExporter.Failure.self) { try ISHNEExporter.write(samples: [first, bad], to: url) }
        }
        try ISHNEExporter.write(samples: [first, last], to: url)
        let data = try Data(contentsOf: url)
        #expect(data.count == 526)
        #expect(String(decoding: data.prefix(8), as: UTF8.self) == "ISHNE1.0")
        #expect(Array(data[206...207]) == [0xe8, 0x03])
        #expect(Array(data[272...273]) == [130, 0])
        #expect(Array(data.suffix(4)) == [206, 255, 150, 0])
    }

    @Test func edfMarksUnavailablePreludeAndFollowUpWhenOnlyEightSecondsAreAvailable() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("partial.edf")
        let start: UInt64 = 1_800_000_000_123
        let samples = (0..<1040).map { offset in
            ECGSample(timestamp: start + 22_000 + UInt64(offset * 1000 / 130), microVolts: 10, isEvent: false)
        }
        try EDFExporter.write(samples: samples, events: [start + 30_000], to: url,
                              requestedRange: start..<(start + 45_000))
        let data = try Data(contentsOf: url)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("+0.1230000\u{15}22.0000000\u{14}BAD ECG: missing samples"))
        #expect(text.contains("+30.1230000\u{15}15.0000000\u{14}BAD ECG: missing samples"))
        #expect(text.contains("+30.1230000\u{14}User button press"))
    }

    @Test func edfHasCorrectCalibrationTimingGapsAndRepeatedEvents() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.edf")
        let start: UInt64 = 1_800_000_000_123
        var samples: [ECGSample] = []
        for i in 0..<300 where !(90..<170).contains(i) {
            let timestamp = start + UInt64(i * 1000 / 130)
            let voltage = Int32(i * 2000 - 250_000)
            samples.append(ECGSample(timestamp: timestamp, microVolts: voltage, isEvent: false, isCorrupt: i == 200))
        }
        try EDFExporter.write(samples: samples, events: [start + 1000, start + 1000, start + 2333], to: url, timeZone: TimeZone(secondsFromGMT: 0)!)
        let data = try Data(contentsOf: url)
        func field(_ offset: Int, _ length: Int) -> String { String(decoding: data[offset..<(offset + length)], as: UTF8.self).trimmingCharacters(in: .whitespaces) }
        #expect(field(184, 8) == "1024")
        #expect(field(192, 44) == "EDF+C")
        #expect(field(236, 8) == "3")
        #expect(field(244, 8) == "1")
        #expect(field(252, 4) == "3")
        #expect(field(256 + 32, 16) == "EDF Annotations")
        let annotationSamples = try #require(Int(field(256 + 3 * 216 + 16, 8)))
        let recordBytes = 520 + annotationSamples * 2
        #expect(data.count == 1024 + 3 * recordBytes)
        func int16(_ offset: Int) -> Int16 { Int16(bitPattern: UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)) }
        let physicalMin = try #require(Double(field(256 + 3 * 104, 8)))
        let physicalMax = try #require(Double(field(256 + 3 * 112, 8)))
        let step = (physicalMax - physicalMin) / 65535
        for sample in samples {
            let index = Int((Double(sample.timestamp - start) * 130 / 1000).rounded())
            let record = 1024 + index / 130 * recordBytes
            let status = int16(record + 260 + index % 130 * 2)
            #expect(status == (sample.isCorrupt ? 2 : 1))
            if !sample.isCorrupt {
                let physical = (Double(int16(record + index % 130 * 2)) + 32768) * step + physicalMin
                #expect(abs(physical - Double(sample.microVolts)) <= step / 2 + 0.0001)
            }
        }
        for index in Array(90..<170) + Array(300..<390) {
            #expect(int16(1024 + index / 130 * recordBytes + 260 + index % 130 * 2) == 0)
        }
        let allText = String(decoding: data, as: UTF8.self)
        #expect(allText.contains("+0.1230000\u{14}\u{14}\0"))
        #expect(allText.components(separatedBy: "+1.1230000\u{14}User button press").count - 1 == 2)
        #expect(allText.contains("+2.4560000\u{14}User button press"))
        #expect(allText.contains("BAD ECG: missing samples"))
        #expect(allText.contains("BAD ECG: end padding"))
        Attachment.record(Array(data), named: "polar-validation.edf")
    }

    @Test func edfRejectsCollidingTimestampsAndPreservesExistingFiles() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("keep.edf")
        try Data("keep".utf8).write(to: url)
        let start: UInt64 = 1_800_000_000_000
        let invalid = [ECGSample(timestamp: start, microVolts: 1, isEvent: false), ECGSample(timestamp: start + 1, microVolts: 2, isEvent: false)]
        #expect(throws: (any Error).self) { try EDFExporter.write(samples: invalid, events: [], to: url) }
        let valid = [invalid[0], ECGSample(timestamp: start + 8, microVolts: 2, isEvent: false)]
        #expect(throws: (any Error).self) { try EDFExporter.write(samples: valid, events: [], to: url) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "keep")
    }

    @Test func realWorldClockDriftDoesNotDropOrDuplicateSamples() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Synthetic reproduction of ~130.47 Hz with integer millisecond stamps.
        let start: UInt64 = 1_800_000_000_123
        var samples = [ECGSample]()
        for i in 0..<9899 {
            let time = start + UInt64(i * 100_000 / 13_047)
            samples.append(ECGSample(timestamp: time, microVolts: Int32(i - 4900), isEvent: false))
        }
        let clock = try ECGExportClock(samples: samples)
        #expect(abs(clock.frequency - 130.47) < 0.01)
        let edf = directory.appendingPathComponent("drift.edf")
        let ishne = directory.appendingPathComponent("drift.ecg")
        try EDFExporter.write(samples: samples, events: [start + 30_000], to: edf)
        try ISHNEExporter.write(samples: samples, to: ishne)
        let data = try Data(contentsOf: edf)
        let binary = try Data(contentsOf: ishne)
        let field = String(decoding: data[244..<252], as: UTF8.self)
        #expect(field == clock.durationField)
        let annotations = String(decoding: data[920..<928], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        let bytes = 520 + 2 * (try #require(Int(annotations)))
        func value(_ d: Data, _ i: Int) -> Int32 {
            Int32(Int16(bitPattern: UInt16(d[i]) | (UInt16(d[i+1]) << 8)))
        }
        let offset = Int(binary.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 22, as: Int32.self)) })
        try #require(offset > 522 && offset < binary.count)
        #expect(String(decoding: binary[522..<offset], as: UTF8.self).contains(clock.durationField))
        let valid = samples.enumerated().allSatisfy { i, sample in
            let pos = 1024 + i / 130 * bytes + i % 130 * 2
            return value(data, pos) == sample.microVolts && value(data, pos + 260) == 1
                && value(binary, offset + i * 2) == sample.microVolts
        }
        #expect(valid)
        #expect(binary.count == offset + 2 * samples.count)
        Attachment.record(Array(data), named: "clock-drift.edf")
        samples.remove(at: 500)
        #expect(throws: ISHNEExporter.Failure.self) {
            try ISHNEExporter.write(samples: samples, to: directory.appendingPathComponent("gap.ecg"))
        }
        let gap = directory.appendingPathComponent("gap.edf")
        try EDFExporter.write(samples: samples, events: [], to: gap)
        #expect(String(decoding: try Data(contentsOf: gap), as: UTF8.self).contains("BAD ECG: missing samples"))
    }

    @Test func sourceExportPreservesEveryByteAndOnlyIncludesSelectedFiles() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        let start: UInt64 = 1_800_000_000_000
        #expect(storage.startNewSession(at: Date(timeIntervalSince1970: Double(start) / 1000)))
        storage.appendECGBatch([(start, -30, false), (start + 8, 999, true)])
        #expect(storage.markEvent(timestamp: start + 8))
        storage.stopSession()
        let files = SourceFile.files(try #require(storage.getGroupedSessions().first))
        let ecg = try #require(files.first { $0.kind == .ecg })
        let original = try Data(contentsOf: ecg.url)
        let copy = try await SourceFile.export([ecg])
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(copy.lastPathComponent.hasPrefix("ECG_RAW_Continuous_"))
        #expect(try Data(contentsOf: copy) == original)
        let selected = files.filter { $0.kind == .ecg || $0.kind == .events }
        let archive = try await SourceFile.export(selected)
        defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
        let data = try Data(contentsOf: archive)
        for file in files {
            #expect((data.range(of: Data(file.name.utf8)) != nil) == selected.contains { $0.url == file.url })
        }
        #expect(try Data(contentsOf: ecg.url) == original)
        await #expect(throws: DataIntegrityError.self) { try await SourceFile.export([]) }
    }

    @Test func summaryWithoutStripsStillOffersThePDFWhenAttachmentsAreRequested() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        #expect(storage.startNewSession())
        storage.appendECG(timestamp: 1_800_000_000_000, microVolts: -55)
        storage.stopSession()
        let groups = storage.getGroupedSessions()
        let catalog = ReportCatalog(groups: groups)
        let group = try #require(groups.first)
        let request = ReportRequest(catalog: catalog, selection: catalog.selection(group: group),
                                    csv: true, edf: true, ishne: true, localization: AppLocalization(language: "sk"))
        let result = try await ReportExporter.prepare(request)
        defer { try? FileManager.default.removeItem(at: result.url.deletingLastPathComponent()) }
        let data = try Data(contentsOf: result.url)
        Attachment.record(Array(data), named: "summary-only.zip")
        #expect(result.url.pathExtension == "zip")
        #expect(data.range(of: Data(".pdf".utf8)) != nil)
        #expect(data.range(of: Data("Omitted-files.txt".utf8)) != nil)
        for format in ["CSV", "EDF+", "ISHNE"] {
            #expect(result.omitted.contains { $0.contains(format) })
        }
        for suffix in ["_ECG-RAW.csv", "_EDF-Plus.edf", "_ISHNE-130Hz.ecg"] {
            #expect(data.range(of: Data(suffix.utf8)) == nil)
        }
    }

    @Test func bothTracesAreLabeledAndPartialExportDisclosesOmittedFiles() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StorageManager(directory: directory)
        let start: UInt64 = 1_800_000_000_000
        #expect(storage.startNewSession(mode: .event, at: Date(timeIntervalSince1970: Double(start) / 1000)))
        let batch: [(UInt64, Int32, Bool)] = (0..<1300).map { i in
            let timestamp = start + UInt64(i * 1000 / 130)
            let voltage: Int32 = i % 100 == 80 ? 1500 : 20
            return (timestamp, voltage, false)
        }
        storage.appendECGBatch(batch)
        #expect(storage.markEvent(timestamp: start + 5000))
        storage.stopSession()
        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        var request = ReportRequest(catalog: catalog, selection: ReportSelection(marks: catalog.marks),
                                    localization: AppLocalization(language: "en"), trace: .both)
        let pdf = try await ReportExporter.create(request)
        defer { try? FileManager.default.removeItem(at: pdf.deletingLastPathComponent()) }
        let text = try #require(PDFDocument(url: pdf)?.string)
        #expect(text.contains("RAW"))
        #expect(text.contains("Stabilized"))
        #expect(text.contains("0.67 Hz"))
        Attachment.record(Array(try Data(contentsOf: pdf)), named: "dual-trace.pdf")
        request.csv = true
        request.ishne = true
        request.edf = true
        let result = try await ReportExporter.prepare(request)
        defer { try? FileManager.default.removeItem(at: result.url.deletingLastPathComponent()) }
        #expect(result.omitted.count == 1)
        #expect(result.omitted[0].contains("ISHNE"))
        let data = try Data(contentsOf: result.url)
        for name in ["_ECG-RAW.csv", "_EDF-Plus.edf", "Omitted-files.txt"] {
            #expect(data.range(of: Data(name.utf8)) != nil)
        }
    }

    @Test func filterContextNeverExpandsTheSharedWindowOrBridgesARepeatedTimestamp() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ECG_test.csv")
        var csv = "timestamp,microvolts,event\n"
        for i in 0..<2600 {
            let time = 10_000 + i * 1000 / 130
            csv += "\(time),\(i == 1300 ? 1500 : 20),\n"
        }
        try Data(csv.utf8).write(to: url)
        let catalog = ReportCatalog(groups: [SessionGroup(sessionKey: "test", ecgURL: url)])
        let section = ReportSection(range: 20_000..<22_000, marks: [], roots: ["test"])
        let strip = ReportSignalReader(catalog: catalog).read(section, includeVitals: false, stabilize: true)
        #expect(strip.ecg.count == 260)
        #expect(strip.ecg.allSatisfy { section.range.contains($0.timestamp) })
        #expect(strip.ecg.first?.microVolts == 1500)
        let filtered = try #require(strip.stabilized)
        let full = RecordedECGFilter.values(ECGAnalyzer.parseECG(url))
        #expect(abs(filtered[0] - full[1300]) < 0.1)
        #expect(filtered[0] > 1400)
        csv += "20000,100,\n"
        try Data(csv.utf8).write(to: url)
        let repeated = ReportSignalReader(catalog: catalog).read(section, includeVitals: false)
        #expect(repeated.ecg.count == 261)
        #expect(repeated.incomplete(in: section.range))
        #expect(throws: EDFExporter.ExportError.self) {
            try EDFExporter.write(samples: repeated.ecg, events: [], to: directory.appendingPathComponent("bad.edf"))
        }
    }
}
