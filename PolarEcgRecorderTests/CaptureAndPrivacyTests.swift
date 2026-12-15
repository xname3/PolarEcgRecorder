import Foundation
import Testing
@testable import PolarEcgRecorder

struct CaptureAndPrivacyTests {
    private func testFolder() throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try PrivateFiles.prepareDirectory(url)
        return url
    }

    @Test func timedRecordingEndsWhileEventContinuesAcrossTheDeadline() {
        let recording = ContinuousWindow(startedAt: Date(timeIntervalSince1970: 1000), duration: 900)
        let event = EventCaptureWindow(markedAt: 1_895_000)
        #expect(!recording.contains(999_999))
        #expect(recording.contains(1_000_000))
        #expect(recording.contains(1_899_999))
        #expect(!recording.contains(1_900_000))
        #expect(recording.phase(at: Date(timeIntervalSince1970: 1899)) == .recording)
        #expect(recording.phase(at: Date(timeIntervalSince1970: 1900)) == .draining)
        #expect(recording.phase(at: Date(timeIntervalSince1970: 1904.999)) == .draining)
        #expect(recording.phase(at: Date(timeIntervalSince1970: 1905)) == .closed)
        #expect(event.contains(1_900_000))
        #expect(event.contains(1_909_999))
        #expect(!event.contains(1_910_000))
    }

    @Test func anUnknownRMSSDStaysDistinctFromZeroWithAllRRIntervals() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        #expect(storage.startNewSession())
        storage.appendHeartRate(.init(timestamp: 1000, bpm: 75, rrIntervals: [800, 799]))
        storage.appendHeartRate(.init(timestamp: 2000, bpm: 75, rrIntervals: [800], rmssd: 0))
        storage.stopSession()
        let group = try #require(storage.getGroupedSessions().first)
        let data = ECGAnalyzer.parseHRV(group.hrvURL)
        #expect(data.map(\.rmssd) == [nil, 0])
        #expect(data.map(\.rrIntervals) == [[800, 799], [800]])
        for file in group.allURLs {
            let resource = try file.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(resource.isExcludedFromBackup == true)
        }
    }

    @Test func lostContactPreservesRawHeartRateAndIntervalsWithoutAffectingStatistics() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 100)
        let mark: UInt64 = 100_000
        let storage = StorageManager(directory: folder)
        var buffer = PreEventBuffer()
        #expect(storage.startNewSession(at: start))
        let packets: [HeartRatePacket] = [
            .init(timestamp: mark - 3000, bpm: 60, rrIntervals: [1000], rmssd: 0, contact: .detected),
            .init(timestamp: mark - 2000, bpm: 195, rrIntervals: [301, 314], rmssd: 20, contact: .lost),
            .init(timestamp: mark - 1000, bpm: 70, rrIntervals: [855], contact: .unknown)
        ]
        for packet in packets {
            storage.appendHeartRate(packet)
            buffer.receive(packet)
        }
        storage.stopSession()
        #expect(storage.startNewSession(mode: .event, at: start))
        buffer.write(EventCaptureWindow(markedAt: mark), to: storage)
        #expect(storage.markEvent(timestamp: mark))
        storage.stopSession()
        let backup = folder.appendingPathComponent("contact.ecgbackup")
        let restored = folder.appendingPathComponent("restored")
        try PersonalBackup.write(to: backup, directory: folder)
        try PersonalBackup.restore(from: backup, directory: restored)
        let groups = StorageManager(directory: restored).getGroupedSessions()
        #expect(groups.count == 2)
        for group in groups {
            let hr = ECGAnalyzer.parseHR(group.hrURL)
            let rr = ECGAnalyzer.parseHRV(group.hrvURL)
            #expect(hr.map(\.contact) == [.detected, .lost, .unknown])
            #expect(hr.map(\.bpm) == [60, 195, 70])
            #expect(rr.map(\.contact) == hr.map(\.contact))
            #expect(rr.map(\.rrIntervals) == [[1000], [301, 314], [855]])
            #expect(rr.map(\.rmssd) == [0, nil, nil])
            let summary = ECGAnalyzer.analyze(ecgData: [], hrData: hr)
            #expect(summary.minHRBpm == 60 && summary.avgHRBpm == 65 && summary.maxHRBpm == 70)
        }
    }

    @Test func automaticCleanupProtectsEveryOpenPartAndStandaloneClips() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sessions = StorageManager(directory: folder)
        let events = StorageManager(directory: folder)
        let start = Date(timeIntervalSince1970: 1000)
        let future = Date().addingTimeInterval(31 * 86400)
        #expect(sessions.startNewSession(at: start))
        sessions.appendECGBatch([(1_000_000, 110), (4_600_000, 200)])
        #expect(events.startNewSession(mode: .event, at: start))
        events.appendECG(timestamp: 1_000_000, microVolts: 110)
        #expect(events.markEvent(timestamp: 1_000_000))
        events.stopSession()
        let details = PersonalRecords(directory: folder)
        try details.save(SymptomNote(symptom: .flutter, text: "One"), for: 1_000_000)
        try events.removeExpired(days: 30, now: future)
        sessions.stopSession()
        let all = SavedRecording.group(events.getGroupedSessions())
        #expect(all.count == 2)
        let complete = try #require(all.first { !$0.isEvent })
        #expect(complete.parts.count == 2)
        #expect(complete.bytes > 0)
        try events.removeExpired(days: 0, now: future)
        #expect(events.getGroupedSessions().count == 3)
        try events.removeExpired(days: 30, now: future)
        let remaining = events.getGroupedSessions()
        #expect(remaining.count == 1)
        #expect(remaining.first?.isEventClip == true)
        #expect(try details.note(for: 1_000_000).text == "One")
        #expect(ECGAnalyzer.parseECG(remaining.first?.ecgURL).first?.microVolts == 110)
    }

    @Test func birthDaySurvivesMidnightOffsetsProfileSaveAndBackup() throws {
        let east = try #require(TimeZone(identifier: "Europe/Bratislava"))
        let west = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let early = try Date("2000-02-29T00:01:00+01:00", strategy: .iso8601)
        let late = try Date("2000-02-29T23:59:00-08:00", strategy: .iso8601)
        let birth = BirthDate(early, timeZone: east)
        #expect(birth == BirthDate(late, timeZone: west))
        #expect(BirthDate(early, timeZone: west) != birth)
        #expect(BirthDate(birth.pickerDate, timeZone: .gmt) == birth)
        #expect(String(decoding: try JSONEncoder().encode(birth), as: UTF8.self) == #""2000-02-29""#)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(BirthDate.self, from: Data(#""2001-02-29""#.utf8))
        }

        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("profile.ecgbackup")
        let restored = folder.appendingPathComponent("restored")
        let profile = PersonalProfile(name: "Fixture", birthDate: birth)
        try PersonalRecords(directory: folder).save(profile)
        try PersonalBackup.write(to: archive, directory: folder)
        try PersonalBackup.restore(from: archive, directory: restored)
        let decoded = try PersonalRecords(directory: restored).profile()
        #expect(decoded == profile)
        for language in ["en", "sk"] {
            let l = AppLocalization(language: language)
            let field = try #require(decoded.fields(l)[l.text("Date of birth")])
            #expect(field.contains("29"))
            #expect(field.contains("2000"))
        }
    }

    @Test func backupRoundTripIsIdempotentAndDoesNotIncludeActiveOrUnrelatedFiles() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        #expect(storage.startNewSession(mode: .event))
        storage.appendECG(timestamp: 1_000, microVolts: -301)
        #expect(storage.markEvent(timestamp: 1_000))
        storage.stopSession()
        let details = PersonalRecords(directory: folder)
        try details.save(PersonalProfile(name: "Fixture"))
        try details.save(SymptomNote(symptom: .missed, text: "Test"), for: 1_000)
        #expect(storage.startNewSession())
        storage.appendECG(timestamp: 2_000, microVolts: 999)
        try Data("ignore".utf8).write(to: folder.appendingPathComponent(".h10-monitoring"))
        let archive = folder.appendingPathComponent("backup.ecgbackup")
        try PersonalBackup.write(to: archive, directory: folder)
        storage.stopSession()
        let destination = folder.appendingPathComponent("restored", isDirectory: true)
        #expect(try PersonalBackup.restore(from: archive, directory: destination) == 6)
        #expect(try PersonalBackup.restore(from: archive, directory: destination) == 0)
        let restored = PersonalRecords(directory: destination)
        #expect(try restored.note(for: 1_000).symptom == .missed)
        #expect(try restored.profile().name == "Fixture")
        let groups = StorageManager(directory: destination).getGroupedSessions()
        #expect(groups.count == 1)
        #expect(ECGAnalyzer.parseECG(groups.first?.ecgURL).first?.microVolts == -301)
        try restored.save(PersonalProfile(name: "Local"))
        #expect(throws: PersonalBackup.Problem.conflict) { try PersonalBackup.restore(from: archive, directory: destination) }
        #expect(try restored.profile().name == "Local")
        var data = try Data(contentsOf: archive)
        data[data.count - 1] ^= 0x02
        try data.write(to: archive)
        let empty = folder.appendingPathComponent("empty")
        #expect(throws: PersonalBackup.Problem.damaged) { try PersonalBackup.restore(from: archive, directory: empty) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: empty.path).isEmpty)
    }
    @Test func deletingAClipKeepsTheNoteOnAnActiveRecording() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let continuous = StorageManager(directory: folder)
        let event = StorageManager(directory: folder)
        let details = PersonalRecords(directory: folder)
        #expect(continuous.startNewSession())
        defer { continuous.stopSession() }
        #expect(event.startNewSession(mode: .event))
        #expect(event.markEvent(timestamp: 100))
        #expect(event.markEvent(timestamp: 200))
        #expect(continuous.markEvent(timestamp: 200))
        event.stopSession()
        try details.save(SymptomNote(text: "Clip only"), for: 100)
        try details.save(SymptomNote(text: "Both"), for: 200)
        let clip = try #require(SavedRecording.group(continuous.getGroupedSessions()).first)
        try continuous.remove(clip)
        #expect(try details.note(for: 100).text.isEmpty)
        #expect(try details.note(for: 200).text == "Both")
    }

    @Test(arguments: [true, false])
    func deletingBothCopiesRemovesOnlyTheLastReference(clipFirst: Bool) throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        let details = PersonalRecords(directory: folder)
        let start = Date(timeIntervalSince1970: 100)
        let mark: UInt64 = 3_700_100
        for mode in [RecordingMode.continuous, .event] {
            #expect(storage.startNewSession(mode: mode, at: start))
            #expect(storage.markEvent(timestamp: mark))
            storage.stopSession()
        }
        try details.save(SymptomNote(text: "Shared"), for: mark)
        let records = SavedRecording.group(storage.getGroupedSessions())
        let first = try #require(records.first { $0.isEvent == clipFirst })
        let second = try #require(records.first { $0.isEvent != clipFirst })
        try storage.remove(first)
        #expect(try details.note(for: mark).text == "Shared")
        try storage.remove(second)
        #expect(try details.note(for: mark) == SymptomNote())
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func manualDeletionProtectsAnOpenEventAndCleanupKeepsNotes() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        let openClip = StorageManager(directory: folder)
        let details = PersonalRecords(directory: folder)
        #expect(openClip.startNewSession(mode: .event))
        defer { openClip.stopSession() }
        #expect(openClip.markEvent(timestamp: 100))
        #expect(storage.startNewSession())
        #expect(storage.markEvent(timestamp: 100))
        storage.stopSession()
        try details.save(SymptomNote(text: "Shared"), for: 100)
        let recording = try #require(SavedRecording.group(storage.getGroupedSessions()).first)
        try storage.remove(recording)
        #expect(try details.note(for: 100).text == "Shared")

        #expect(storage.startNewSession())
        #expect(storage.markEvent(timestamp: 200))
        storage.stopSession()
        try details.save(SymptomNote(text: "Keep on automatic cleanup"), for: 200)
        try storage.removeExpired(days: 7, now: Date().addingTimeInterval(8 * 86400))
        #expect(storage.getGroupedSessions().isEmpty)
        #expect(try details.note(for: 200).text == "Keep on automatic cleanup")
    }

    @Test func abandonedBackupIsRemovedEvenIfNoShareSheetAppears() async throws {
        let directory = try testFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let records = PersonalRecords(directory: directory)
        let profile = PersonalProfile(name: "Temporary backup test")
        try records.save(profile)
        let destination = directory.appendingPathComponent("restore")
        var file: TemporaryShareFile? = try await PersonalBackup.prepareForSharing(directory: directory)
        let url = try #require(file?.url)
        #expect(try PersonalBackup.restore(from: url, directory: destination) == 1)
        #expect(try PersonalRecords(directory: destination).profile() == profile)
        file = nil
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        #expect(try records.profile() == profile)
        #expect(try PersonalRecords(directory: destination).profile() == profile)
    }

    @Test func cancelledBackupCannotBePresentedOrRemoveTheOriginal() async throws {
        let directory = try testFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let records = PersonalRecords(directory: directory)
        let profile = PersonalProfile(name: "Cancelled backup test")
        try records.save(profile)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PersonalBackup.prepareForSharing(directory: directory)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try records.profile() == profile)
    }

    @Test func refuseToShareABackupThatCannotBeReadBack() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = folder.appendingPathComponent(PersonalRecords.profileName)
        try Data().write(to: profile)
        let archive = folder.appendingPathComponent("invalid.ecgbackup")
        #expect(throws: PersonalBackup.Problem.damaged) { try PersonalBackup.write(to: archive, directory: folder) }
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }
}

extension CaptureAndPrivacyTests {
    @MainActor
    @Test func lateBatchCompletesFirstClipAndIsAlsoInTheNextClipsHistory() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clips = EventClipRecorder(directory: folder)
        defer { clips.stop() }
        let storage = StorageManager(directory: folder)
        var buffer = PreEventBuffer()
        func samples(_ range: Range<Int>) -> [PreEventBuffer.Voltage] {
            range.map { (70_000 + UInt64($0 * 1000 / 130), Int32($0), $0 == 5849) }
        }
        // After the first press at 100 s, only samples through 114.8 s have
        // arrived when the second press is made at 115.1 s.
        buffer.receive(samples(0..<3900)[...], at: 100_000)
        #expect(clips.mark(at: 100_000, history: buffer))
        let received = samples(3900..<5825)
        buffer.receive(received[...], at: 114_800)
        #expect(!clips.receive(received))
        buffer.receive(.init(timestamp: 115_050, bpm: 75, rrIntervals: [800]))
        #expect(clips.heartRateStorage(at: 115_050) == nil)
        #expect(clips.mark(at: 115_100, history: buffer))
        #expect(clips.nextTimeout == 120_000)
        #expect(storage.getGroupedSessions().isEmpty)
        #expect(clips.receive(samples(5825..<5870)))
        #expect(clips.nextTimeout == 135_100)
        #expect(storage.getGroupedSessions().count == 1)
        #expect(clips.receive(samples(5870..<7820)))
        #expect(clips.end == nil)

        let catalog = ReportCatalog(groups: storage.getGroupedSessions())
        #expect(catalog.marks == [100_000, 115_100])
        #expect(catalog.entries.count == 2)
        for (mark, indices) in [(UInt64(100_000), 0..<5850), (UInt64(115_100), 1963..<7813)] {
            let entry = try #require(catalog.entries.first { $0.marks == [mark] })
            let raw = ECGAnalyzer.parseECG(entry.group.ecgURL)
            #expect(raw.map(\.microVolts) == indices.map { Int32($0) })
            #expect(raw.filter(\.isCorrupt).map(\.microVolts) == [5849])
            #expect(ECGAnalyzer.parseHR(entry.group.hrURL).count == (mark == 100_000 ? 0 : 1))
            let section = try #require(ReportSection.events(selection: ReportSelection(marks: [mark]), catalog: catalog).first)
            let signal = ReportSignalReader(catalog: catalog).read(section, includeVitals: true)
            #expect(signal.ecg.map(\.timestamp) == raw.map(\.timestamp))
        }
    }

    @MainActor
    @Test func eventTimeoutAndDisconnectCloseOnlyTheIntendedClips() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clips = EventClipRecorder(directory: folder)
        let storage = StorageManager(directory: folder)
        let buffer = PreEventBuffer()
        #expect(clips.mark(at: 100_000, history: buffer))
        #expect(clips.mark(at: 114_000, history: buffer))
        #expect(clips.end == 129_000)
        #expect(!clips.expire(at: 120_000))
        #expect(clips.mark(at: 129_000, history: buffer))
        #expect(!clips.expire(at: 133_999))
        #expect(clips.expire(at: 134_000))
        #expect(clips.end == 144_000)
        #expect(ReportCatalog(groups: storage.getGroupedSessions()).marks == [100_000, 114_000])
        clips.stop()
        #expect(clips.nextTimeout == nil)
        #expect(ReportCatalog(groups: storage.getGroupedSessions()).marks == [100_000, 114_000, 129_000])
    }

    @MainActor
    @Test func rapidRestartCannotStealDelayedSamplesFromTimedRecording() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        var recorder = ContinuousRecorder(storage: storage)
        defer { recorder.stop() }
        let start = Date(timeIntervalSince1970: 100)
        let started = recorder.start(at: start, duration: 60)
        #expect(started)
        #expect(!recorder.receive([(159_984, 1, false)]))
        let next = start.addingTimeInterval(60.1)
        #expect(recorder.window?.phase(at: next) == .draining)
        let prematureRestart = recorder.start(at: next, duration: nil)
        #expect(!prematureRestart)
        #expect(storage.getGroupedSessions().isEmpty)
        #expect(recorder.receive([(159_992, 2, false), (160_000, 3, false)]))
        recorder.stop()
        let restarted = recorder.start(at: next, duration: nil)
        #expect(restarted)
        #expect(!recorder.receive([(160_050, 4, false), (160_110, 5, false)]))
        recorder.stop()
        let recordings = storage.getGroupedSessions()
        #expect(recordings.count == 2)
        #expect(ECGAnalyzer.parseECG(recordings.last?.ecgURL).map(\.microVolts) == [1, 2])
        #expect(ECGAnalyzer.parseECG(recordings.first?.ecgURL).map(\.microVolts) == [5])
    }

    @Test func eventOnlyCaptureWritesExactlyTheAvailablePrefixAndFifteenSecondTail() throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = StorageManager(directory: folder)
        let mark: UInt64 = 100_000
        let window = EventCaptureWindow(markedAt: mark)
        var buffer = PreEventBuffer()
        func second(_ start: Int) -> [PreEventBuffer.Voltage] {
            (0..<130).map { (UInt64(start * 1_000 + $0 * 1_000 / 130), Int32($0 - 20), $0 == 17) }
        }
        for tick in 50..<100 {
            let time = UInt64(tick * 1_000)
            buffer.receive(second(tick)[...], at: time + 999)
            buffer.receive(.init(timestamp: time, bpm: 60, rrIntervals: [1000], rmssd: 0))
        }
        #expect(storage.getAllSavedFiles().isEmpty)
        #expect(storage.startNewSession(mode: .event, at: Date(timeIntervalSince1970: 100)))
        buffer.write(window, to: storage)
        #expect(storage.markEvent(timestamp: mark))
        for tick in 100...115 {
            storage.appendECGBatch(second(tick).filter { window.contains($0.timestamp) })
        }
        storage.stopSession()
        let group = try #require(storage.getGroupedSessions().first)
        let ecg = ECGAnalyzer.parseECG(group.ecgURL)
        #expect(ecg.count == 5850)
        #expect(ecg.first?.timestamp == 70_000)
        #expect(ecg.last?.timestamp == 114_992)
        #expect(ecg.filter(\.isCorrupt).count == 45)
        #expect(ecg.filter(\.isEvent).map(\.timestamp) == [mark])
        #expect(ECGAnalyzer.parseHR(group.hrURL).count == 30)
        #expect(ECGAnalyzer.parseHRV(group.hrvURL).first?.timestamp == 70_000)
    }
}
