import Foundation
import Combine
import CoreBluetooth
import PolarBleSdk
import UserNotifications
import ActivityKit
import UIKit
import CoreML
import SwiftUI

@MainActor
public class PolarManager: ObservableObject {
    public static let shared = PolarManager()

    private var api = PolarBleApiDefaultImpl.polarImplementation(
        DispatchQueue(label: "com.ecgpolar.ble", qos: .userInitiated),  // BLE-3: upgraded from .background
        features: [
            PolarBleSdkFeature.feature_hr,
            PolarBleSdkFeature.feature_battery_info,
            PolarBleSdkFeature.feature_polar_offline_recording,
            PolarBleSdkFeature.feature_polar_online_streaming
        ]
    )

    @Published public var deviceId: String = ""
    @Published public var isConnected: Bool = false
    @Published public var isStreaming: Bool = false
    @Published public var isEventRecording: Bool = false
    @Published public var currentHR: UInt8 = 0
    @Published public var batteryLevel: UInt = 0
    @Published public var currentRMSSD: Double = 0.0
    @Published public var lastRRInterval: Int = 0
    @Published public var isConnecting: Bool = false
    @Published public var connectionFailed: Bool = false

    private var cancellables = Set<AnyCancellable>()
    public let signalProcessor = RealTimeSignalProcessor()


    // Rolling 1-minute buffers (UI only — not stored to disk)
    private var ecgRolling: [(date: Date, ts: UInt64, val: Int32)] = []
    private var hrRolling:  [(date: Date, ts: UInt64, bpm: UInt8)] = []
    private var rrRolling:  [Int] = []  // ALG-6: capped at 60 intervals (~1 min at 60 bpm)

    private var eventRecordTask: Task<Void, Never>? = nil
    public let ecgDataPublisher = PassthroughSubject<[Int32], Never>()
    private var hrTask:  Task<Void, Never>?
    private var ecgTask: Task<Void, Never>?

    private var activeActivity: Activity<EcgActivityAttributes>? = nil
    private var lastBufferTrim: Date = Date()
    
    // MARK: - Reconnection state (CRIT-4)
    private var reconnectTask: Task<Void, Never>?
    private var wasStreamingBeforeDisconnect: Bool = false
    private var wasEventRecordingBeforeDisconnect: Bool = false
    
    // MARK: - Background/foreground UI throttle (BLE-1)
    public var isUIActive: Bool = true
    
    // MARK: - Live Activity throttle (PERF-3)
    private var lastLiveActivityUpdate: Date = .distantPast
    
    
    // MARK: - Corrupt packet handling (EDGE-2)
    /// 0 = Store+Flag (default), 1 = Drop, 2 = Interpolate
    private var corruptedPacketMode: Int = 0

    private init() {
        api.observer = self
        setupDarwinObserver()
        

    }

    // MARK: - AppStorage sync
    private func syncSettingsToProcessor() {
        let notchMode = UserDefaults.standard.integer(forKey: "powerlineFilterMode")
        corruptedPacketMode = UserDefaults.standard.integer(forKey: "corruptedPacketHandling")
        
        Task {
            await signalProcessor.configureNotchFilter(mode: notchMode)
        }
    }


    // MARK: - HRV (Artifact filtering)
    public static func filterNNIntervals(_ rrs: [Int]) -> [Int] {
        guard !rrs.isEmpty else { return [] }
        var nn: [Int] = []
        var lastValid: Int? = nil
        
        for rr in rrs {
            // Physiological limit: ~30 bpm to ~200 bpm
            guard rr > 300 && rr < 2000 else { continue }
            
            if let last = lastValid {
                let diff = abs(Double(rr - last))
                let percentChange = diff / Double(last)
                if percentChange <= 0.20 { // 20% rule for ectopic/artifact beats
                    nn.append(rr)
                    lastValid = rr
                }
                // Else: reject and keep the previous valid interval for the next comparison
            } else {
                nn.append(rr)
                lastValid = rr
            }
        }
        return nn
    }

    public static func calculateRMSSD(_ rr: [Int], filter: Bool = true) -> Double {
        let cleanRR = filter ? filterNNIntervals(rr) : rr
        guard cleanRR.count > 1 else { return 0 }
        let sumSq = zip(cleanRR, cleanRR.dropFirst()).reduce(0.0) { acc, pair in
            let d = Double(pair.1 - pair.0); return acc + d * d
        }
        return sqrt(sumSq / Double(cleanRR.count - 1))
    }
    
    // MARK: - Background / Foreground (BLE-1)
    public func pauseUIUpdates() {
        isUIActive = false
    }
    
    public func resumeUIUpdates() {
        isUIActive = true
    }

    // MARK: - Connection
    public func autoConnect() {
        guard !isConnecting else { return }
        isConnecting = true
        connectionFailed = false
        
        Task { @MainActor in
            // Try retrieving system-paired connected device first (if already paired in iOS Settings)
            let retriever = PairedDeviceRetriever()
            if let systemPairedId = await retriever.retrievePolarDeviceID() {
                do {
                    try api.connectToDevice(systemPairedId)
                    // Give it 5 seconds to connect
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if self.isConnected {
                        UserDefaults.standard.set(systemPairedId, forKey: "LastPolarDeviceID")
                        return
                    }
                } catch {
                    print("❌ connectToDevice (System Paired): \(error)")
                }
            }
            
            // BLE-2: Try saved device ID next
            if let savedId = UserDefaults.standard.string(forKey: "LastPolarDeviceID") {
                do {
                    try api.connectToDevice(savedId)
                    // Give saved device 5 seconds to connect before trying auto-connect
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if self.isConnected { return }
                } catch {
                    print("❌ connectToDevice: \(error)")
                }
            }
            
            // Fall through to auto-connect only if saved ID didn't work
            if !self.isConnected {
                do { try await api.startAutoConnectToDevice(-100, service: nil, polarDeviceType: "H10") }
                catch { print("❌ autoConnect: \(error)") }
                
                // 60-second timeout for auto-connect
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if !self.isConnected {
                    self.isConnecting = false
                    self.connectionFailed = true
                }
            }
        }
    }

    public func disconnect() {
        guard !deviceId.isEmpty else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        wasStreamingBeforeDisconnect = false
        wasEventRecordingBeforeDisconnect = false
        do {
            try api.disconnectFromDevice(deviceId)
            stopStreaming(); stopEventRecordingWindow(); stopAllStreams()
        } catch { print("disconnect error: \(error)") }
    }

    // MARK: - Streams
    private func startAllStreams() {
        stopAllStreams()
        syncSettingsToProcessor()

        // ── HR + RR ──────────────────────────────────────────────────────────
        // CRIT-2: Moved off @MainActor — only UI updates hop to main
        hrTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                let connected = await MainActor.run { self.isConnected }
                guard connected else { return }
                let devId = await MainActor.run { self.deviceId }

                let stream = await MainActor.run { self.api.startHrStreaming(devId) }
                for try await hrData in stream {
                    let streaming = await MainActor.run { self.isStreaming }
                    let eventRec = await MainActor.run { self.isEventRecording }
                    let uiActive = await MainActor.run { self.isUIActive }

                    for sample in hrData {
                        let hr = sample.hr
                        let rrs = sample.rrsMs

                        await MainActor.run {
                            self.currentHR = hr
                            self.updateLiveActivityThrottled()

                            if !rrs.isEmpty {
                                self.lastRRInterval = rrs.last ?? 0
                                self.rrRolling.append(contentsOf: rrs)
                                // ALG-6: reduced from 300 to 60 for responsive real-time display
                                if self.rrRolling.count > 60 {
                                    self.rrRolling = Array(self.rrRolling.suffix(60))
                                }
                                if self.rrRolling.count >= 5 {
                                    self.currentRMSSD = PolarManager.calculateRMSSD(self.rrRolling)
                                }
                            }
                        }

                        let now = Date()
                        let ts  = UInt64(now.timeIntervalSince1970 * 1000)

                        if uiActive {
                            await MainActor.run {
                                self.hrRolling.append((now, ts, hr))
                            }
                        }

                        if streaming || eventRec {
                            await StorageManager.shared.appendHR(timestamp: ts, bpm: hr)
                            if !rrs.isEmpty {
                                let rmssd = await MainActor.run { self.currentRMSSD }
                                await StorageManager.shared.appendRR(
                                    timestamp: ts,
                                    rrIntervals: rrs,
                                    rmssd: rmssd
                                )
                            }
                        }
                    }
                    
                    // Periodic trim of HR rolling buffer
                    if uiActive {
                        let now = Date()
                        await MainActor.run {
                            if now.timeIntervalSince(self.lastBufferTrim) > 2.0 {
                                self.hrRolling.removeAll { now.timeIntervalSince($0.date) > 60 }
                            }
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { print("❌ HR stream: \(error)") }
            }
        }

        // ── ECG ──────────────────────────────────────────────────────────────
        // CRIT-2: Moved off @MainActor
        ecgTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            
            var filterBaseline: Double = 0.0
            var filterSmoothed: Double = 0.0
            var ecgTimestampAnchorWall: Date? = nil
            var ecgTimestampAnchorNs: UInt64? = nil
            var lastValidVoltage: Int32 = 0
            
            func filterEcgSample(_ raw: Int32) -> Int32 {
                let v = Double(raw)
                filterBaseline = 0.98 * filterBaseline + 0.02 * v
                filterSmoothed = 0.35 * (v - filterBaseline) + 0.65 * filterSmoothed
                return Int32(filterSmoothed)
            }
            
            do {
                try await Task.sleep(nanoseconds: 2_500_000_000)
                let connected = await MainActor.run { self.isConnected }
                guard connected else { return }
                let devId = await MainActor.run { self.deviceId }

                var settings: PolarSensorSetting? = nil
                var stream: AsyncThrowingStream<PolarEcgData, Error>? = nil
                
                // Retry stream initialization up to 3 times
                for attempt in 1...3 {
                    do {
                        settings = try await self.api.requestStreamSettings(devId, feature: .ecg)
                        if let s = settings {
                            stream = await self.api.startEcgStreaming(devId, settings: s.maxSettings())
                            break // Success!
                        }
                    } catch {
                        print("⚠️ ECG stream init attempt \(attempt) failed: \(error)")
                        try await Task.sleep(nanoseconds: 2_000_000_000) // Wait 2s before retry
                    }
                }
                
                guard let ecgStream = stream else {
                    print("❌ ECG stream failed to start after 3 attempts.")
                    return
                }

                for try await ecgData in ecgStream {
                    let now = Date()
                    let totalSamples = ecgData.count
                    guard totalSamples > 0 else { continue }
                    
                    if ecgTimestampAnchorWall == nil {
                        ecgTimestampAnchorWall = now
                        ecgTimestampAnchorNs = ecgData.first?.timeStamp
                    }
                    let anchorWall = ecgTimestampAnchorWall!
                    let anchorNs = ecgTimestampAnchorNs!

                    var batchForStorage: [(UInt64, Int32, Bool)] = []
                    var batchForUI: [Int32] = []
                    var batchForProcessor: [(timestamp: UInt64, value: Int32)] = []
                    batchForStorage.reserveCapacity(totalSamples)
                    batchForUI.reserveCapacity(totalSamples)
                    batchForProcessor.reserveCapacity(totalSamples)

                    var newRolling: [(date: Date, ts: UInt64, val: Int32)] = []
                    newRolling.reserveCapacity(totalSamples)
                    
                    let streaming = await MainActor.run { self.isStreaming }
                    let eventRec = await MainActor.run { self.isEventRecording }
                    let uiActive = await MainActor.run { self.isUIActive }
                    let corruptMode = await MainActor.run { self.corruptedPacketMode }

                    for sample in ecgData {
                        let elapsedNs = sample.timeStamp >= anchorNs ? sample.timeStamp - anchorNs : 0
                        let sampleDate = anchorWall.addingTimeInterval(Double(elapsedNs) / 1_000_000_000.0)
                        let sampleTsMs = UInt64(sampleDate.timeIntervalSince1970 * 1000)
                        
                        // A raw sample is only truly corrupted if the sensor returns values entirely outside physical human/sensor range
                        // The baseline offset can naturally reach +/- 300,000 µV, so 500,000 µV is a safe upper bound
                        let isCorrupt = abs(sample.voltage) > 500_000
                        
                        if isCorrupt {
                            switch corruptMode {
                            case 1:
                                continue
                            case 2:
                                let interpolated = filterEcgSample(lastValidVoltage)
                                if uiActive {
                                    newRolling.append((now, sampleTsMs, interpolated))
                                    batchForUI.append(interpolated)
                                }
                                if streaming || eventRec {
                                    batchForStorage.append((sampleTsMs, sample.voltage, true))
                                }
                            default:
                                if uiActive {
                                    batchForUI.append(0)
                                }
                                if streaming || eventRec {
                                    batchForStorage.append((sampleTsMs, sample.voltage, true))
                                }
                            }
                        } else {
                            lastValidVoltage = sample.voltage
                            let filtered = filterEcgSample(sample.voltage)
                            
                            if uiActive {
                                newRolling.append((now, sampleTsMs, filtered))
                                batchForUI.append(filtered)
                            }
                            
                            if streaming || eventRec {
                                batchForStorage.append((sampleTsMs, sample.voltage, false))
                            }
                            
                            batchForProcessor.append((timestamp: sample.timeStamp, value: sample.voltage))
                        }
                    }
                    
                    if !batchForProcessor.isEmpty {
                        await self.signalProcessor.processBatch(samples: batchForProcessor)
                    }

                    if uiActive && !batchForUI.isEmpty {
                        await MainActor.run { [newRolling, batchForUI] in
                            self.ecgRolling.append(contentsOf: newRolling)
                            if now.timeIntervalSince(self.lastBufferTrim) > 2.0 {
                                let cutoffDate = now.addingTimeInterval(-60)
                                if let cutoffIdx = self.ecgRolling.firstIndex(where: { $0.date > cutoffDate }) {
                                    if cutoffIdx > 0 {
                                        self.ecgRolling.removeFirst(cutoffIdx)
                                    }
                                } else {
                                    self.ecgRolling.removeAll()
                                }
                                self.lastBufferTrim = now
                            }
                            self.ecgDataPublisher.send(batchForUI)
                        }
                    }

                    if !batchForStorage.isEmpty {
                        await StorageManager.shared.appendECGBatch(batchForStorage.map { ($0.0, $0.1, $0.2) })
                    }
                }
            } catch {
                if !Task.isCancelled { print("❌ ECG stream: \(error)") }
            }
        }
    }

    private func stopAllStreams() {
        hrTask?.cancel();  ecgTask?.cancel()
        hrTask = nil;      ecgTask = nil
        ecgRolling.removeAll(); hrRolling.removeAll(); rrRolling.removeAll()
        currentRMSSD = 0;  lastRRInterval = 0
        Task { await signalProcessor.reset() }
    }

    // MARK: - Darwin Notification Observer
    private func setupDarwinObserver() {
        let notificationName = "com.ecgpolar.mark_event" as CFString
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        CFNotificationCenterAddObserver(
            center,
            observer,
            { (center, observer, name, object, userInfo) in
                guard let observer = observer else { return }
                let mySelf = Unmanaged<PolarManager>.fromOpaque(observer).takeUnretainedValue()
                mySelf.handleDarwinEvent()
            },
            notificationName,
            nil,
            .deliverImmediately
        )
    }

    private func handleDarwinEvent() {
        DispatchQueue.main.async {
            if self.isConnected {
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                StorageManager.shared.markEvent()
                if !self.isStreaming {
                    self.startEventRecordingWindow()
                }
            }
        }
    }

    private var currentHRZone: Int {
        let maxHRSetting = UserDefaults.standard.integer(forKey: "userMaxHR")
        let userMaxHR = maxHRSetting > 50 ? Double(maxHRSetting) : 190.0
        let p = Double(currentHR) / userMaxHR
        if p >= 0.90 { return 5 }
        if p >= 0.80 { return 4 }
        if p >= 0.70 { return 3 }
        if p >= 0.60 { return 2 }
        if p >= 0.50 { return 1 }
        return 0
    }

    // MARK: - Live Activity helpers
    private func startLiveActivity() {
        guard activeActivity == nil else { return }
        let attributes = EcgActivityAttributes(sessionName: "Polar ECG")
        let state = EcgActivityAttributes.ContentState(
            isEventRecording: isEventRecording,
            currentHR: Int(currentHR),
            currentHRZone: currentHRZone
        )
        do {
            activeActivity = try Activity<EcgActivityAttributes>.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            print("🟢 Started Live Activity: \(activeActivity?.id ?? "")")
        } catch {
            print("❌ Failed to start Live Activity: \(error)")
        }
    }
    
    // PERF-3: Throttled update
    private func updateLiveActivityThrottled() {
        let interval = UserDefaults.standard.integer(forKey: "widgetUpdateInterval")
        let actualInterval = interval > 0 ? Double(interval) : 15.0
        guard Date().timeIntervalSince(lastLiveActivityUpdate) > actualInterval else { return }
        lastLiveActivityUpdate = Date()
        updateLiveActivity()
    }
    
    private func updateLiveActivity() {
        guard let activity = activeActivity else { return }
        let state = EcgActivityAttributes.ContentState(
            isEventRecording: isEventRecording,
            currentHR: Int(currentHR),
            currentHRZone: currentHRZone
        )
        Task {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }
    
    private func stopLiveActivity() {
        guard let activity = activeActivity else { return }
        let state = EcgActivityAttributes.ContentState(
            isEventRecording: false,
            currentHR: 0,
            currentHRZone: 0
        )
        Task {
            await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate)
            await MainActor.run {
                self.activeActivity = nil
            }
        }
    }

    // MARK: - Session control
    public func startStreaming() {
        guard isConnected, !deviceId.isEmpty, !isStreaming, !isEventRecording else { return }
        isStreaming = true
        updateLiveActivity()
    }

    public func stopStreaming() {
        guard isStreaming else { return }
        isStreaming = false
        updateLiveActivity()
    }

    @MainActor
    public func startEventRecordingWindow() {
        guard isConnected, !deviceId.isEmpty, !isStreaming, !isEventRecording else { return }
        isEventRecording = true
        updateLiveActivity()
        StorageManager.shared.startNewSession()

        // Flush rolling buffers (past 30 s)
        let ecgCopy = ecgRolling
        let hrCopy = hrRolling
        let rrCopy = rrRolling
        let currentRmssdCopy = currentRMSSD
        for item in ecgCopy { StorageManager.shared.appendECG(timestamp: item.ts, microVolts: item.val) }
        for item in hrCopy  { StorageManager.shared.appendHR(timestamp: item.ts, bpm: item.bpm) }
        if !rrCopy.isEmpty  {
            let ts = UInt64(Date().timeIntervalSince1970 * 1000)
            StorageManager.shared.appendRR(timestamp: ts, rrIntervals: rrCopy, rmssd: currentRmssdCopy)
        }

        eventRecordTask?.cancel()
        eventRecordTask = Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000) // +15 seconds
            await MainActor.run { self.stopEventRecordingWindow() }
        }
    }

    @MainActor
    public func stopEventRecordingWindow() {
        guard isEventRecording else { return }
        isEventRecording = false
        eventRecordTask?.cancel(); eventRecordTask = nil
        StorageManager.shared.stopSession()
        updateLiveActivity()
    }
    
    // MARK: - Reconnection (CRIT-4)
    private func attemptReconnection(deviceId: String, attempt: Int) {
        let maxAttempts = 10
        guard attempt <= maxAttempts else {
            DispatchQueue.main.async {
                self.wasStreamingBeforeDisconnect = false
                self.wasEventRecordingBeforeDisconnect = false
                self.isStreaming = false
                self.isEventRecording = false
                self.stopLiveActivity()
                print("⚠️ Reconnection failed after \(maxAttempts) attempts")
            }
            return
        }
        
        reconnectTask?.cancel()
        reconnectTask = Task {
            let delay = min(UInt64(pow(2.0, Double(attempt))) * 1_000_000_000, 30_000_000_000)
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            
            let connected = await MainActor.run { self.isConnected }
            guard !connected else { return }
            
            print("🔄 Reconnection attempt \(attempt)/\(maxAttempts) for device \(deviceId)")
            do {
                try self.api.connectToDevice(deviceId)
                // Wait for connection callback — if it doesn't come, retry
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                let nowConnected = await MainActor.run { self.isConnected }
                if !nowConnected && !Task.isCancelled {
                    self.attemptReconnection(deviceId: deviceId, attempt: attempt + 1)
                }
            } catch {
                if !Task.isCancelled {
                    self.attemptReconnection(deviceId: deviceId, attempt: attempt + 1)
                }
            }
        }
    }
}

// MARK: - Polar SDK delegates
extension PolarManager: PolarBleApiObserver {
    public func deviceConnecting(_ i: PolarDeviceInfo) {}
    public func deviceConnected(_ i: PolarDeviceInfo) {
        DispatchQueue.main.async {
            self.deviceId    = i.deviceId
            UserDefaults.standard.set(i.deviceId, forKey: "LastPolarDeviceID")
            self.isConnected = true
            self.isConnecting = false
            self.connectionFailed = false
            self.reconnectTask?.cancel()
            self.reconnectTask = nil
            self.startAllStreams()
            self.startLiveActivity()
            
            // CRIT-4: Resume recording state if reconnecting
            if self.wasStreamingBeforeDisconnect {
                self.isStreaming = true
                self.wasStreamingBeforeDisconnect = false
            }
            if self.wasEventRecordingBeforeDisconnect {
                self.isEventRecording = true
                self.wasEventRecordingBeforeDisconnect = false
            }
        }
    }
    public func deviceDisconnected(_ i: PolarDeviceInfo, pairingError: Bool) {
        DispatchQueue.main.async {
            let wasStreaming = self.isStreaming
            let wasEventRecording = self.isEventRecording
            
            self.isConnected = false
            self.isConnecting = false
            self.stopAllStreams()
            self.currentHR = 0; self.batteryLevel = 0
            
            // CRIT-4: Auto-reconnect if was actively streaming and not a pairing error
            if !pairingError && (wasStreaming || wasEventRecording) {
                self.wasStreamingBeforeDisconnect = wasStreaming
                self.wasEventRecordingBeforeDisconnect = wasEventRecording
                // Don't clear streaming flags — preserve intent to resume
                // Don't stop live activity — keep it as a visual indicator
                self.attemptReconnection(deviceId: i.deviceId, attempt: 1)
            } else {
                self.isStreaming = false
                self.isEventRecording = false
                self.stopLiveActivity()
            }
        }
    }
    public func batteryLevelReceived(_ id: String, batteryLevel: UInt) {
        DispatchQueue.main.async { self.batteryLevel = batteryLevel }
    }
    public func disInformationReceived(_ id: String, uuid: UUID, value: String) {}
    public func blePowerOn()  {}
    public func blePowerOff() {}
    public func polarityMessageReceived(_ id: String, isPolarityReversed: Bool) {}
}


// MARK: - Paired Device Retriever
class PairedDeviceRetriever: NSObject, CBCentralManagerDelegate {
    private var centralManager: CBCentralManager!
    private var continuation: CheckedContinuation<String?, Never>?
    
    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }
    
    func retrievePolarDeviceID() async -> String? {
        if centralManager.state == .poweredOn {
            return getPolarID()
        }
        
        return await withCheckedContinuation { cont in
            self.continuation = cont
            // wait for delegate callback, with 2-second timeout
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if let cont = self.continuation {
                    self.continuation = nil
                    cont.resume(returning: nil)
                }
            }
        }
    }
    
    private func getPolarID() -> String? {
        // Look for devices broadcasting Heart Rate service (180D)
        let peripherals = centralManager.retrieveConnectedPeripherals(withServices: [CBUUID(string: "180D")])
        for p in peripherals {
            if let name = p.name, name.hasPrefix("Polar H10") {
                let parts = name.split(separator: " ")
                if let last = parts.last {
                    return String(last)
                }
            }
        }
        return nil
    }
    
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            if let cont = continuation {
                continuation = nil
                cont.resume(returning: getPolarID())
            }
        } else if central.state != .unknown && central.state != .resetting {
            if let cont = continuation {
                continuation = nil
                cont.resume(returning: nil)
            }
        }
    }
}
