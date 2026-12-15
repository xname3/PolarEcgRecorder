import Foundation
import Testing
@testable import PolarEcgRecorder

@MainActor
struct H10InterruptionTests {
    @Test func terminationUsesLastCompleteRowFromTheCurrentFileOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("ECG_test.csv")
        let marker = H10MonitoringMarker(directory: directory)
        marker.update(recording: file)
        let measurements = "timestamp,microvolts,event\n1000000,1,0\n2000000,2,0\n3000000,"
        try Data(measurements.utf8).write(to: file)
        let restored = H10MonitoringMarker(directory: directory)
        let error = try #require(restored.previousInterruption())
        let savedTime = Date(timeIntervalSince1970: 2_000).formatted(date: .abbreviated, time: .standard)
        #expect(error.text(using: AppLocalization(language: "en")).contains(savedTime))
        #expect(restored.previousInterruption() == nil)
    }

    @Test func previewNeverReportsAnotherSessionsLastSampleAndCleanStopLeavesNoMarker() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = H10MonitoringMarker(directory: directory)
        marker.update(recording: nil)
        let unrelated = directory.appendingPathComponent("ECG_earlier.csv")
        try Data("timestamp,microvolts,event\n1234000,2,0\n".utf8).write(to: unrelated)
        let error = try #require(H10MonitoringMarker(directory: directory).previousInterruption())
        #expect(!error.text(using: AppLocalization(language: "en")).contains("Last saved ECG"))
        let clean = H10MonitoringMarker(directory: directory)
        clean.update(recording: unrelated)
        clean.clear()
        #expect(H10MonitoringMarker(directory: directory).previousInterruption() == nil)
    }
}
