import XCTest
import SwiftUI
import Combine
@testable import PolarEcgRecorder

/// Synthetic UI states only. No Bluetooth connection or recording is started.
@MainActor
final class PresentationScreenshots: XCTestCase {
    func testSquareGridAtFiveMillivolts() throws {
        let domain = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { preferences.removePersistentDomain(forName: domain) }
        preferences.set(true, forKey: "ecgPaperGrid")
        let points: [ECGPlotSample] = (0..<650).map { index in
            let phase = index % 130
            let value = phase == 50 ? 3200.0 : (phase == 51 ? -1400 : sin(Double(phase) / 8) * 210)
            return ECGPlotSample(timestamp: UInt64(index * 1000 / 130), raw: value, baselineRemoved: value)
        }
        let view = ECGInspectionView(cursor: .constant(nil), samples: points, start: 0,
                                     window: .short, amplitude: 5000, raw: true, compare: false,
                                     events: [3000], live: false, landscapeMode: .raw,
                                     detail: { _ in }, fit: {})
            .defaultAppStorage(preferences)
            .frame(width: 690, height: 320)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage))
        attachment.name = "Square-grid-5mV"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testConnectedRecordingAndUnavailableMetricsLayout() async throws {
        let manager = PolarManager.shared
        let previousConnection = manager.isConnected
        let previousReady = manager.isECGReady
        let previousBluetooth = manager.bluetoothAvailable
        let previousStreaming = manager.isStreaming
        let previousEvent = manager.isEventRecording
        let previousStart = manager.recordingStartedAt
        let previousEnd = manager.eventCaptureEndsAt
        let previousBattery = manager.batteryLevel
        let previousDevice = manager.deviceId
        let previousError = manager.recordingError
        let previousSensors = manager.nearbySensors
        let previousScanning = manager.isScanning
        let previousDiscovery = manager.discoveryMessage
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
            manager.isConnected = previousConnection; manager.isECGReady = previousReady
            manager.bluetoothAvailable = previousBluetooth
            manager.resetLiveExtrema()
            manager.isStreaming = previousStreaming; manager.isEventRecording = previousEvent
            manager.recordingStartedAt = previousStart; manager.eventCaptureEndsAt = previousEnd
            manager.batteryLevel = previousBattery; manager.deviceId = previousDevice
            manager.recordingError = previousError
            manager.nearbySensors = previousSensors; manager.isScanning = previousScanning
            manager.discoveryMessage = previousDiscovery
            manager.expireMetrics(at: Date().addingTimeInterval(100))
        }
        manager.isConnected = true; manager.isECGReady = true
        manager.bluetoothAvailable = true
        manager.resetLiveExtrema()
#if DEBUG && targetEnvironment(simulator)
        manager.simulateECGReceptionForTesting()
#endif
        manager.isStreaming = true; manager.isEventRecording = true
        manager.recordingStartedAt = Date().addingTimeInterval(-325)
        manager.eventCaptureEndsAt = Date().addingTimeInterval(10)
        manager.batteryLevel = 72; manager.deviceId = "SYNTHETIC PREVIEW"
        manager.recordingError = nil
        let intervals = Array(repeating: [830, 835, 828, 833, 830], count: 8).flatMap { $0 }
        manager.updateHeartMetrics(hr: 72, rrs: intervals, contact: true)
        window.rootViewController = UIHostingController(rootView: DashboardView().environment(\.scenePhase, .active))
        window.overrideUserInterfaceStyle = .light
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(300))
        let latest = UInt64(Date().timeIntervalSince1970 * 1000)
        let wave: [ECGPlotSample] = (0..<650).map { index in
            let phase = index % 108
            let value = phase >= 25 && phase <= 30 ? Double(phase == 27 ? 800 : -200) : sin(Double(phase) / 10) * 60
            return ECGPlotSample(timestamp: latest - 5000 + UInt64(index * 1000 / 130), raw: value + 120, baselineRemoved: value)
        }
        manager.ecgDataPublisher.send(wave)
        try await Task.sleep(for: .milliseconds(200))
        attach(window, name: "Dashboard - synthetic recording and event")
        manager.isStreaming = false; manager.isEventRecording = false; manager.eventCaptureEndsAt = nil
        manager.updateHeartMetrics(hr: 0, rrs: [], contact: false)
        manager.batteryLevelReceived("SYNTHETIC PREVIEW", batteryLevel: 0)
        window.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(manager.batteryLevel, 0)
        XCTAssertFalse(manager.rmssdAvailable)
        attach(window, name: "Dashboard - synthetic missing HR and zero battery")
        manager.nearbySensors = [
            H10Sensor(id: "AABBCCDD", name: "Polar H10 AABBCCDD", rssi: -45, connectable: true),
            H10Sensor(id: "11223344", name: "Polar H10 11223344", rssi: -65, connectable: false)
        ]
        manager.isScanning = true; manager.discoveryMessage = nil
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(rootView: SensorPickerView(manager: manager))
        try await Task.sleep(for: .milliseconds(300))
        attach(window, name: "Sensor picker - synthetic available and busy H10")
    }

    func testRecordedGraphWithGapAndExactEventMarker() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previousWindow?.makeKey() }
        let origin: UInt64 = 1_789_400_000_000
        let samples: [ECGSample] = (0..<2600).compactMap { index in
            let milliseconds = index * 1000 / 130
            guard !(2000..<3000).contains(milliseconds) else { return nil }
            let phase = index % 130
            let voltage: Int32 = phase == 30 ? 900 : (phase == 31 ? -200 : 20)
            return ECGSample(timestamp: origin + UInt64(milliseconds), microVolts: voltage,
                             isEvent: false, isCorrupt: (5000..<5200).contains(milliseconds))
        }
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            RecordedECGView(samples: samples, filtered: RecordedECGFilter.values(samples), events: [origin + 4567]) {}
                .navigationTitle("Synthetic ECG review").navigationBarTitleDisplayMode(.inline)
        })
        window.overrideUserInterfaceStyle = .light
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(500))
        attach(window, name: "Recorded ECG - one second gap and 4.567 second marker")
    }

    func testEventReviewAroundPressWithSignalTimeline() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let start: UInt64 = 1_800_000_000_000
        let mark = start + 30_000
        let samples: [ECGSample] = (0..<5850).map { i in
            var value = Int32(60 * sin(Double(i) / 8))
            if i % 104 == 30 { value = 980 }
            if i % 104 == 33 { value = -500 }
            if i == 1500 { value = -19000 }
            return ECGSample(timestamp: start + UInt64(i * 1000 / 130), microVolts: value, isEvent: false)
        }
        let review = ECGReview(ecg: samples, hr: [], rr: [], range: start..<(start + 45_000), experimental: true)
        let screen = RecordedECGView(samples: samples, filtered: RecordedECGFilter.values(samples),
                                     events: [mark], isEventClip: true,
                                     notes: [mark: SymptomNote(symptom: .pause, secondsBeforePress: 5)],
                                     review: review, experimental: true, editNote: { _ in },
                                     createReport: { _ in }) { EmptyView() }
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            screen.navigationTitle("EKG").navigationBarTitleDisplayMode(.inline)
        }.environment(\.appLocalization, AppLocalization(language: "sk")))
        window.overrideUserInterfaceStyle = .light
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(500))
        attach(window, name: "Review-timeline")
    }

    func testCompactLandscapeHasExpandedTraceAndEventControl() async throws {
        let manager = PolarManager.shared
        let previousConnection = manager.isConnected
        let previousReady = manager.isECGReady
        let previousBluetooth = manager.bluetoothAvailable
        let previousError = manager.recordingError
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
            manager.isConnected = previousConnection
            manager.isECGReady = previousReady
            manager.bluetoothAvailable = previousBluetooth
            manager.resetLiveExtrema()
            manager.recordingError = previousError
            manager.expireMetrics(at: Date().addingTimeInterval(100))
        }
        manager.isConnected = true
        manager.isECGReady = true
        manager.bluetoothAvailable = true
        manager.resetLiveExtrema()
#if DEBUG && targetEnvironment(simulator)
        manager.simulateECGReceptionForTesting()
        XCTAssertTrue(manager.hasFreshECG)
#endif
        manager.recordingError = nil
        manager.updateHeartMetrics(hr: 60, rrs: Array(repeating: 1000, count: 30), contact: true)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        let visible = CurrentValueSubject<Bool, Never>(false)
        let host = UIHostingController(rootView: DashboardView()
            .environment(\.scenePhase, .active)
            .onPreferenceChange(LandscapeLiveKey.self) { visible.send($0) }
            .environment(\.appLocalization, AppLocalization(language: "sk")))
        root.addChild(host)
        // Model the available landscape area without rotating the shared simulator.
        host.view.frame = CGRect(x: 0, y: 120, width: 690, height: 320)
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        try await Task.sleep(for: .milliseconds(300))
        let origin = Date().addingTimeInterval(-15).epochMilliseconds
        let points = (0..<1950).map { index in
            let phase = index % 130
            let value = phase == 55 ? 1250.0 : (phase == 56 ? -500 : sin(Double(phase) / 8) * 90)
            return ECGPlotSample(timestamp: origin + UInt64(index * 1000 / 130), raw: value, baselineRemoved: value)
        }
        manager.ecgDataPublisher.send(points)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertGreaterThan(host.view.bounds.width, host.view.bounds.height)
        XCTAssertTrue(visible.value)
        attach(host.view, name: "Synthetic expanded ECG with event action in a landscape frame")
        host.view.frame = CGRect(x: 0, y: 80, width: 320, height: 690)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(visible.value)
        host.view.frame = CGRect(x: 0, y: 120, width: 690, height: 320)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(visible.value)
        manager.isECGReady = false
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(visible.value)
        attach(host.view, name: "Waiting for ECG in landscape")
    }

    func testSlovakSourceFilesAndReportChoices() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            try? FileManager.default.removeItem(at: folder)
        }
        let storage = StorageManager(directory: folder)
        let start = UInt64(1_800_000_000_000)
        XCTAssertTrue(storage.startNewSession(at: Date(timeIntervalSince1970: Double(start) / 1000)))
        storage.appendECGBatch([(start, 100, false), (start + 8, 200, false)])
        XCTAssertTrue(storage.markEvent(timestamp: start + 8))
        storage.stopSession()
        let parts = storage.getGroupedSessions()
        let first = try XCTUnwrap(parts.first)
        let language = AppLocalization(language: "sk")
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView:
            SourceFilePicker(recordings: SavedRecording.group(parts)).environment(\.appLocalization, language))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(500))
        attach(window, name: "Original CSV selection")
        window.rootViewController = UIHostingController(rootView:
            ReportComposerView(initialGroup: first, catalog: ReportCatalog(groups: parts))
                .environment(\.appLocalization, language))
        try await Task.sleep(for: .milliseconds(500))
        attach(window, name: "Report trace selection")
    }

    private func attach(_ view: UIView, name: String) {
        view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
