import Foundation
import Combine
import CoreBluetooth
import PolarBleSdk
import UIKit
import SwiftUI

@MainActor
public class PolarManager: ObservableObject {
    public static let shared = PolarManager()

    private lazy var sdkObserver = H10SDKObserver { [weak self] in self?.receive($0) }
    private lazy var api = H10SDKClient(observer: sdkObserver)
    private var initialRetryUsed = false
    private var scanPermit: H10CommandPermit?
    private var connectionPermit: H10CommandPermit?
    private static let closeFallback: TimeInterval = 3

    @Published public var deviceId: String = ""
    @Published public var isConnected: Bool = false
    @Published public var bluetoothAvailable: Bool?
    @Published public var isStreaming: Bool = false
    @Published public var isEventRecording: Bool = false
    @Published public var currentHR: UInt8 = 0
    @Published public var batteryLevel: UInt? = nil
    @Published private(set) var variability: RRVariability.Assessment = .insufficient
    @Published private(set) var signalQuality: SignalQuality = .unknown
    private var qualityWindow = LiveSignalQuality()
    public var currentRMSSD: Double { variability.value ?? 0 }
    @Published public var lastRRInterval: Int = 0
    public var rmssdAvailable: Bool { variability.value != nil }
    @Published public var rrWindowCount = 0
    @Published public var sensorContact: Bool?
    @Published private(set) var lastMark: UInt64?
    private var lastHRReceivedAt: Date?
    private var lastRRReceivedAt: Date?
    @Published public var isConnecting: Bool = false
    @Published public var isDisconnecting = false
    private var closeTask: Task<Void, Never>?
    private var closingID: String?
    @Published public var connectionFailed: Bool = false
    @Published public var recordingStartedAt: Date?
    @Published private(set) var recordingEndsAt: Date?
    @Published private(set) var liveMinimumHR: UInt8?
    @Published private(set) var liveMaximumHR: UInt8?
    @Published private var continuous = ContinuousRecorder(storage: .shared)
    var isFinishingRecording: Bool { !isStreaming && continuous.window != nil }
    private var recordingTimer: Task<Void, Never>?
    @Published var recordingError: LocalizedMessage?
    @Published public var isECGReady = false
    @Published public var eventCaptureEndsAt: Date?
    private let eventClips = EventClipRecorder()
    private var connectionTimeoutTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var scanTimeoutTask: Task<Void, Never>?
    private var scanGeneration = UUID()
    private var link = H10ConnectionLifecycle()
    @Published public var isSelectingSensor = false
    @Published public var isScanning = false
    @Published var nearbySensors: [H10Sensor] = []
    @Published var discoveryMessage: LocalizedMessage?
    @Published var connectionStatus: LocalizedMessage = ""

    private var history = PreEventBuffer()
    private var rrRolling:  [Int] = []

    private var eventRecordTask: Task<Void, Never>? = nil
    let ecgDataPublisher = PassthroughSubject<[ECGPlotSample], Never>()
    private var streamWatchdog: Task<Void, Never>?
    private var metricWatchdog: Task<Void, Never>?
    private var watchdog = H10SignalWatchdog()
    private var lastSensorTick: UInt64?
    private var lastMappedECGTime: UInt64?
    private var rememberSelection = false
    private var hrTask:  Task<Void, Never>?
    private var ecgTask: Task<Void, Never>?

    private let liveActivity = ECGLiveActivity()

    private let monitoringMarker = H10MonitoringMarker()
    private let interruptionAlert = H10InterruptionAlert()
    private var recovery: H10Recovery?
    private var recoveryWake: Task<Void, Never>?
    @Published private(set) var recoveryEndsAt: Date?
    private(set) var lastECGReceivedAt: Date?
    var isRecovering: Bool { recovery != nil }
    var hasFreshECG: Bool {
        isConnected && isECGReady && watchdog.isFresh(at: .now)
    }

    // MARK: - Background/foreground UI throttle (BLE-1)
    public var isUIActive: Bool = true

    #if DEBUG && targetEnvironment(simulator)
    /// Exercises the connected layout in synthetic screenshot tests only.
    func simulateECGReceptionForTesting() {
        watchdog.receive(at: .now)
    }
    #endif

    private init() {
        _ = api // Start the power observer before the wearer chooses a strap.
        recordingError = monitoringMarker.previousInterruption()
        StorageManager.shared.onFailure = { [weak self] message in
            self?.recordingError = message
            self?.stopStreaming()
        }
        eventClips.onFailure = { [weak self] message in
            self?.recordingError = LocalizedMessage("Event clip: ") + message
            self?.refreshEventCapture()
        }

    }

    func resetLiveExtrema() {
        liveMinimumHR = nil
        liveMaximumHR = nil
    }

    private func clearRRMetrics(_ reason: RRVariability.Assessment = .interrupted) {
        rrRolling.removeAll()
        variability = reason
        lastRRInterval = 0; rrWindowCount = 0; lastRRReceivedAt = nil
    }

    private func clearHRMetrics() {
        currentHR = 0; lastHRReceivedAt = nil; sensorContact = nil
        clearRRMetrics()
    }

    @discardableResult
    func updateHeartMetrics(hr: UInt8, rrs: [Int], contact: Bool?, at now: Date = Date()) -> HeartRatePacket {
        expireMetrics(at: now)
        let wasAvailable = currentHR > 0
        sensorContact = contact
        lastHRReceivedAt = now
        currentHR = contact == false ? 0 : hr
        if currentHR > 0 {
            if currentHR < (liveMinimumHR ?? .max) || liveMinimumHR == nil { liveMinimumHR = currentHR }
            if currentHR > (liveMaximumHR ?? 0) { liveMaximumHR = currentHR }
        }
        if currentHR == 0 { clearRRMetrics(contact == false ? .lostContact : .interrupted) }
        else if !rrs.isEmpty {
            lastRRReceivedAt = now
            for rr in rrs {
                if rr > 0 { rrRolling.append(rr) }
                else { rrRolling.removeAll() }
            }
            rrRolling = Array(rrRolling.suffix(RRVariability.capacity))
            lastRRInterval = rrRolling.last ?? 0
            rrWindowCount = rrRolling.count
            if signalQuality == .low {
                rrRolling.removeAll()
                rrWindowCount = 0
                variability = .poorSignal
            } else {
                variability = RRVariability.assess(rrRolling)
            }
        }
        if wasAvailable != (currentHR > 0) { updateLiveActivity() }
        else { updateLiveActivity(throttled: true) }
        return HeartRatePacket(timestamp: now.epochMilliseconds, bpm: hr, rrIntervals: rrs,
                               rmssd: rmssdAvailable ? currentRMSSD : nil, contact: SensorContact(contact))
    }

    func expireMetrics(at now: Date = Date()) {
        if let last = lastHRReceivedAt, now.timeIntervalSince(last) > 5 {
            clearHRMetrics()
            updateLiveActivity()
        } else if let last = lastRRReceivedAt, now.timeIntervalSince(last) > 5 {
            clearRRMetrics()
        }
    }

    // MARK: - Background / Foreground (BLE-1)
    public func pauseUIUpdates() {
        isUIActive = false
    }

    public func resumeUIUpdates() {
        isUIActive = true
        expireMetrics()
        if CBManager.authorization == .denied || CBManager.authorization == .restricted {
            if isConnected || isConnecting || isSelectingSensor { disconnect() }
            bluetoothAvailable = false
            connectionStatus = LocalizedMessage("Bluetooth access is not allowed. Enable it for this app in iPhone Settings.")
            return
        }
        Task { [weak self] in
            guard let self, let powered = try? await self.api.read({ $0.isBlePowered }) else { return }
            if powered && self.bluetoothAvailable != true { self.blePowerOn() }
        }
        guard checkRecoveryDeadline() else { return }
        if isECGReady && !hasFreshECG {
            recoverConnection(closeTransport: true)
        } else if isRecovering {
            driveRecovery()
        }
    }

    // MARK: - Connection
    func forgetRememberedStrap() {
        rememberSelection = false
        UserDefaults.standard.removeObject(forKey: H10RecoveryPolicy.strapKey)
    }

    public func autoConnect() {
        guard !isConnecting, !isDisconnecting, !isConnected, !isStreaming, bluetoothReadyForConnection() else { return }
        if let saved = UserDefaults.standard.string(forKey: H10RecoveryPolicy.strapKey), H10Sensor.validID(saved) {
            connect(to: saved)
        } else { searchForSensors() }
    }

    private func bluetoothReadyForConnection() -> Bool {
        if CBManager.authorization == .denied || CBManager.authorization == .restricted {
            recordingError = LocalizedMessage("Bluetooth access is not allowed. Enable it for this app in iPhone Settings.")
            return false
        }
        guard bluetoothAvailable == true else {
            recordingError = LocalizedMessage("Bluetooth is not ready. Enable Bluetooth, allow access and try again.")
            return false
        }
        return true
    }

    public func searchForSensors() {
        guard !isConnected, !isConnecting, !isDisconnecting, !isStreaming, !isEventRecording, bluetoothReadyForConnection() else { return }
        disconnect()
        recordingError = nil; connectionFailed = false
        nearbySensors = []; discoveryMessage = nil
        isSelectingSensor = true; isScanning = true
        connectionStatus = LocalizedMessage("Searching for H10 sensors")
        let generation = scanGeneration
        let permit = H10CommandPermit(until: .now + .seconds(20))
        scanPermit = permit
        scanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let devices = try await self.api.read(permit: permit) { $0.searchForDevice(withNameContaining: "H10") }
                for try await info in devices {
                    guard !Task.isCancelled, self.scanGeneration == generation else { return }
                    guard H10Sensor.isH10(name: info.name, id: info.deviceId) else { continue }
                    let sensor = H10Sensor(id: info.deviceId, name: info.name, rssi: info.rssi, connectable: info.connectable)
                    self.nearbySensors.removeAll { $0.id == sensor.id }
                    self.nearbySensors.append(sensor)
                    self.nearbySensors.sort {
                        if $0.connectable != $1.connectable { return $0.connectable }
                        return $0.rssi > $1.rssi
                    }
                }
                guard !Task.isCancelled, self.scanGeneration == generation else { return }
                self.finishSearch(message: LocalizedMessage("Search ended. Select a sensor or search again."))
            } catch {
                guard !Task.isCancelled, self.scanGeneration == generation else { return }
                self.finishSearch(message: LocalizedMessage("Search failed: \(error.localizedDescription)"))
            }
        }
        scanTimeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self, self.scanGeneration == generation else { return }
            self.finishSearch(message: self.nearbySensors.isEmpty
                              ? LocalizedMessage("No H10 found. Check strap contact and whether another device is using its Bluetooth connection.")
                              : LocalizedMessage("Search complete. Select your sensor by the ID printed on it."))
        }
    }

    private func finishSearch(message: LocalizedMessage) {
        scanPermit?.cancel()
        scanPermit = nil
        scanGeneration = UUID()
        scanTask?.cancel(); scanTask = nil
        scanTimeoutTask?.cancel(); scanTimeoutTask = nil
        isScanning = false; discoveryMessage = message
    }

    public func cancelSensorSelection() {
        guard isSelectingSensor else { return }
        finishSearch(message: "")
        isSelectingSensor = false
        connectionStatus = ""
    }

    public func selectSensor(_ id: String) {
        guard isSelectingSensor, !isConnecting, !isConnected, !isDisconnecting,
              nearbySensors.contains(where: { $0.id == id && $0.connectable }),
              bluetoothReadyForConnection() else { return }
        connect(to: id)
    }

    private func connect(to id: String) {
        disconnect() // Cancels the SDK's pending ID search as well as app tasks.
        lastECGReceivedAt = nil
        rememberSelection = true
        initialRetryUsed = false
        link.begin(id)
        deviceId = id
        isConnecting = true; connectionFailed = false; recordingError = nil
        connectionStatus = LocalizedMessage("Connecting to H10 \(id)")
        armConnectionTimeout(seconds: 30, message: LocalizedMessage("H10 did not connect. Check the sensor ID, strap contact and other Bluetooth connections. You can choose another sensor."))
        requestConnection(id)
    }

    private func armConnectionTimeout(seconds: Double, message: LocalizedMessage) {
        let phaseDeadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        let deadline = min(phaseDeadline, recovery?.deadline ?? phaseDeadline)
        if let connectionPermit {
            guard connectionPermit.advance(until: deadline) else { return }
        } else {
            connectionPermit = H10CommandPermit(until: deadline)
        }
        connectionTimeoutTask?.cancel()
        let generation = link.generation
        connectionTimeoutTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled, self.link.generation == generation, self.link.targetID != nil else { return }
            if self.isRecovering { self.recoverConnection(closeTransport: true) }
            else { self.failConnection(message) }
        }
    }

    private func failConnection(_ message: LocalizedMessage) {
        let hadRecording = isStreaming || isEventRecording
        disconnect()
        connectionFailed = true
        connectionStatus = LocalizedMessage("Connection needs attention")
        recordingError = message + (hadRecording ? LocalizedMessage(" The available recording has been closed.") : "")
    }

    public func disconnect() {
        guard !isDisconnecting else { return }
        connectionPermit?.cancel()
        connectionPermit = nil
        let allowStreamCleanup = isConnected && ecgTask != nil
        let pendingID = link.cancel()
        finishRecovery()
        monitoringMarker.clear()
        resetLiveExtrema()
        lastMark = nil
        lastSensorTick = nil
        lastMappedECGTime = nil
        connectionTimeoutTask?.cancel(); connectionTimeoutTask = nil
        finishSearch(message: "")
        isSelectingSensor = false; isConnecting = false
        stopStreaming(); stopEventRecordingWindow(); stopAllStreams()
        isConnected = false; connectionStatus = ""
        deviceId = ""
        liveActivity.end()
        if pendingID != nil || closingID != nil {
            isDisconnecting = true
            connectionStatus = LocalizedMessage("Disconnecting from H10")
            if let id = pendingID { closeTransport(id, afterStream: allowStreamCleanup) }
        } else if bluetoothAvailable == false {
            connectionStatus = LocalizedMessage("Bluetooth is unavailable. Enable Bluetooth and allow access in Settings, then reconnect.")
        }
    }

    /// Polar callbacks carry a sensor ID but no request token. Keep a barrier
    /// between attempts, including manual cancellation followed by the same ID.
    private func closeTransport(_ id: String, afterStream: Bool) {
        closingID = id
        closeTask = Task { [weak self] in
            if afterStream {
                // SDK 9.1 schedules the PMD stop asynchronously on cancellation.
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            // The SDK's PMD query can outlive our timeout. The close fallback
            // starts only once the serial owner has actually requested closure.
            await withCheckedContinuation { completion in
                self.api.disconnect(id) { completion.resume() }
            }
            // A cancelled ID search or failed opening can lack a close callback.
            // The SDK's own GATT teardown timeout is one second.
            do { try await Task.sleep(for: .seconds(Self.closeFallback)) } catch { return }
            guard !Task.isCancelled, self.closingID == id else { return }
            self.completeTransportClose()
        }
    }

    private func completeTransportClose() {
        closeTask?.cancel()
        closeTask = nil
        closingID = nil
        isDisconnecting = false
        if isRecovering { driveRecovery() }
        else if !connectionFailed && bluetoothAvailable != false { connectionStatus = "" }
    }

    // MARK: - H10 recovery
    func cancelInterruptionAlert() {
        interruptionAlert.cancel()
    }

    private func finishRecovery() {
        recoveryWake?.cancel()
        recoveryWake = nil
        interruptionAlert.cancel()
        recovery = nil
        recoveryEndsAt = nil
    }

    /// Validate before accepting a callback. The deadline task may still be
    /// suspended when iOS delivers the first Bluetooth event after a long sleep.
    @discardableResult
    private func checkRecoveryDeadline() -> Bool {
        let now = ContinuousClock.now
        if let recovery {
            guard now >= recovery.deadline else { return true }
        } else {
            // A suspended app may receive queued samples before either the
            // watchdog or scene activation runs. Never revive an expired session.
            guard isECGReady, !watchdog.isFresh(at: now), let last = watchdog.lastPacket,
                  now >= last + H10RecoveryPolicy().window else { return true }
        }
        var message = LocalizedMessage("Monitoring stopped. Check the strap and reconnect your H10.")
        if let lastECGReceivedAt {
            let time = lastECGReceivedAt.formatted(date: .abbreviated, time: .standard)
            message = message + LocalizedMessage(" Last ECG received at \(time).")
        }
        failConnection(message)
        return false
    }

    private func recoverConnection(closeTransport needsClose: Bool) {
        guard let id = link.targetID else { return }
        connectionPermit?.cancel()
        connectionPermit = nil
        let needsStreamCleanup = isConnected && ecgTask != nil
        if recovery == nil {
            let started = watchdog.lastPacket ?? .now
            let session = H10Recovery(sensorID: id, started: started, policy: H10RecoveryPolicy())
            recovery = session
            let remaining = ContinuousClock.now.duration(to: session.deadline)
            recoveryEndsAt = Date().addingTimeInterval(TimeInterval(remaining.components.seconds))
            guard checkRecoveryDeadline() else { return }
            interruptionAlert.schedule(for: session)
        }
        _ = link.cancel()
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        isConnected = false
        isConnecting = true
        stopEventRecordingWindow()
        stopAllStreams()
        connectionStatus = bluetoothAvailable == true
            ? LocalizedMessage("Reconnecting to H10")
            : LocalizedMessage("Waiting for Bluetooth. Enable it to resume monitoring.")
        updateLiveActivity()

        if needsClose { closeTransport(id, afterStream: needsStreamCleanup) }
        driveRecovery()
    }

    private func scheduleRecoveryWake(at wake: ContinuousClock.Instant, sessionID: UUID) {
        recoveryWake?.cancel()
        recoveryWake = Task { [weak self] in
            do { try await Task.sleep(until: wake, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled, self.recovery?.id == sessionID else { return }
            self.driveRecovery()
        }
    }

    private func driveRecovery() {
        guard var session = recovery else { return }
        let now = ContinuousClock.now
        let canConnect = link.targetID == nil && closingID == nil && bluetoothAvailable == true
        let action = session.advance(at: now, canConnect: canConnect)
        recovery = session
        switch action {
        case .expire:
            checkRecoveryDeadline()
        case .wait(let wake):
            scheduleRecoveryWake(at: wake, sessionID: session.id)
        case .connect:
            // Arm the absolute deadline even while an SDK request is pending.
            scheduleRecoveryWake(at: session.deadline, sessionID: session.id)
            link.begin(session.sensorID)
            connectionStatus = LocalizedMessage("Reconnecting to H10")
            // In SDK 9.1 some failed openings have no observer callback. Bound
            // each attempt independently and cancel it before issuing another.
            let seconds = Double(now.duration(to: session.nextAttempt).components.seconds)
            armConnectionTimeout(seconds: seconds - Self.closeFallback, message: connectionStatus)
            requestConnection(session.sensorID)
        }
    }

    private func requestConnection(_ id: String) {
        guard let connectionPermit else { return }
        let generation = link.generation
        api.connect(id, permit: connectionPermit) { [weak self] detail in
            guard let self, self.link.generation == generation, self.link.targetID == id,
                  !self.link.transportConnected, self.checkRecoveryDeadline() else { return }
            if self.isRecovering { self.recoverConnection(closeTransport: false) }
            else { self.failConnection(LocalizedMessage("Could not connect: \(detail)")) }
        }
    }

    // MARK: - Streams
    private func prepareConnectedTransport() {
        stopAllStreams()

        metricWatchdog = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) }
                catch { return }
                guard self.checkRecoveryDeadline() else { return }
                self.expireMetrics()
                if self.isECGReady {
                    self.updateMonitoringMarker()
                    self.updateLiveActivity(throttled: true)
                }
            }
        }

    }

    private func startHRStream() {
        guard let permit = connectionPermit else { return }
        let generation = link.generation
        let id = deviceId
        hrTask = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await H10HeartRateStream.observe(
                isCurrent: {
                    self.link.accepts(id: id, generation: generation)
                        && self.checkRecoveryDeadline() && permit.isValid()
                },
                subscribe: {
                    try await self.api.read(permit: permit) { $0.startHrStreaming(id) }
                },
                receive: self.receiveHeartRate,
                interrupted: {
                    self.clearHRMetrics()
                    self.updateLiveActivity()
                }
            )
        }
    }

    private func receiveHeartRate(_ hrData: PolarHrData) {
        for sample in hrData {
            let contact = sample.contactStatusSupported ? sample.contactStatus : nil
            let packet = updateHeartMetrics(hr: sample.hr, rrs: sample.rrsMs, contact: contact)
            history.receive(packet)
            if continuous.window?.contains(packet.timestamp) == true {
                continuous.storage.appendHeartRate(packet)
            }
            eventClips.heartRateStorage(at: packet.timestamp)?.appendHeartRate(packet)
        }
    }

    private func startECGStream() {
        guard let permit = connectionPermit else { return }
        let generation = link.generation
        let devId = deviceId
        connectionStatus = LocalizedMessage("Starting ECG")
        armConnectionTimeout(seconds: 15, message: LocalizedMessage("The sensor connected but no ECG arrived. Close other ECG apps, check strap contact, then reconnect."))
        // ── ECG ──────────────────────────────────────────────────────────────
        // File writes run on StorageManager's serial queue.
        ecgTask = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }

            var displayFilter = ECGDisplayFilter()
            var timestampMapper = ECGTimestampMapper()
            do {
                let offered = try await ECGStreamStartup.settings(
                    isCurrent: { permit.isValid() && self.link.accepts(id: devId, generation: generation) && self.checkRecoveryDeadline() },
                    request: { try await self.api.settings(devId, permit: permit) }
                )
                guard !Task.isCancelled, self.link.accepts(id: devId, generation: generation),
                      self.checkRecoveryDeadline() else { return }
                guard offered.supportsECG else {
                    self.failConnection(LocalizedMessage("This sensor does not offer the required 130 Hz ECG stream."))
                    return
                }
                let ecgStream = try await self.api.read(permit: permit) {
                    $0.startEcgStreaming(devId, settings: try offered.sensorSetting())
                }

                for try await ecgData in ecgStream {
                    guard !Task.isCancelled, permit.isValid(), self.link.accepts(id: devId, generation: generation),
                          self.checkRecoveryDeadline() else { return }
                    let now = Date()
                    let totalSamples = ecgData.count
                    let ticks = ecgData.map(\.timeStamp)
                    guard let timestamps = timestampMapper.admit(ticks, receivedAt: now, previousStreamEnd: self.lastSensorTick),
                          let first = timestamps.first, let last = timestamps.last else { continue }
                    if let previous = self.lastMappedECGTime, first <= previous { continue }
                    if !self.isECGReady, !permit.advance(until: nil) { return }
                    let internalGap = timestamps.indices.dropFirst().last {
                        !ECGPlotGeometry.contiguous(timestamps[$0 - 1], timestamps[$0])
                    }
                    let followsGap = self.lastMappedECGTime.map { !ECGPlotGeometry.contiguous($0, first) } ?? false
                    if followsGap || internalGap != nil {
                        self.history = PreEventBuffer()
                        self.clearRRMetrics()
                        self.qualityWindow = LiveSignalQuality()
                        self.signalQuality = .unknown
                    }
                    self.lastSensorTick = ticks.last
                    self.lastMappedECGTime = last
                    self.watchdog.receive(at: .now)
                    self.lastECGReceivedAt = Date(timeIntervalSince1970: Double(last) / 1000)
                    if !self.isECGReady {
                        self.finishRecovery()
                        self.isECGReady = true
                        self.watchECGStream(id: devId, generation: generation)
                        self.connectionStatus = LocalizedMessage("ECG ready")
                        self.connectionTimeoutTask?.cancel(); self.connectionTimeoutTask = nil
                        if self.rememberSelection {
                            UserDefaults.standard.set(devId, forKey: H10RecoveryPolicy.strapKey)
                            self.rememberSelection = false
                        }
                        self.updateMonitoringMarker()
                        self.updateLiveActivity()
                    }

                    var voltages: [PreEventBuffer.Voltage] = []
                    var batchForUI: [ECGPlotSample] = []
                    voltages.reserveCapacity(totalSamples)
                    batchForUI.reserveCapacity(totalSamples)

                    let uiActive = self.isUIActive

                    for (sample, sampleTsMs) in zip(ecgData, timestamps) {
                        // Out-of-range flag only; this is not a motion-artifact classifier.
                        let isCorrupt = abs(Int64(sample.voltage)) > 500_000

                        voltages.append((sampleTsMs, sample.voltage, isCorrupt))
                        let sample = ECGSample(timestamp: sampleTsMs, microVolts: sample.voltage, isEvent: false, isCorrupt: isCorrupt)
                        if let grade = self.qualityWindow.receive(sample), grade != self.signalQuality {
                            self.signalQuality = grade
                            if grade == .low && self.sensorContact != false { self.clearRRMetrics(.poorSignal) }
                        }
                        let filtered = displayFilter.process(sample)
                        if uiActive { batchForUI.append(ECGPlotSample(timestamp: sampleTsMs, raw: isCorrupt ? nil : Double(sample.microVolts), baselineRemoved: filtered)) }
                    }

                    self.history.receive(voltages.dropFirst(internalGap ?? 0), at: now.epochMilliseconds)
                    if uiActive && !batchForUI.isEmpty {
                        self.ecgDataPublisher.send(batchForUI)
                    }

                    StorageMonitoring.shared.check()
                    if self.continuous.receive(voltages) { self.stopStreaming() }
                    if self.eventClips.receive(voltages) { self.refreshEventCapture() }
                }
                if !Task.isCancelled, self.link.accepts(id: devId, generation: generation) { self.handleStreamFailure(LocalizedMessage("The ECG stream ended. Reconnect the sensor to continue.")) }
            } catch {
                if !Task.isCancelled, self.link.accepts(id: devId, generation: generation) {
                    self.handleStreamFailure(ECGStreamStartup.failureMessage(error, receivedSamples: self.isECGReady))
                }
            }
        }
    }

    private func watchECGStream(id: String, generation: UUID) {
        streamWatchdog?.cancel()
        streamWatchdog = Task {
            while !Task.isCancelled, let deadline = self.watchdog.deadline {
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
                guard self.link.accepts(id: id, generation: generation) else { return }
                if self.isECGReady && !self.hasFreshECG {
                    self.recoverConnection(closeTransport: true)
                    return
                }
            }
        }
    }

    private func updateMonitoringMarker() {
        let recording = continuous.window != nil ? continuous.storage.latestECGFile : eventClips.latestECGFile
        monitoringMarker.update(recording: recording)
    }

    private func handleStreamFailure(_ message: LocalizedMessage) {
        if isECGReady || isRecovering { recoverConnection(closeTransport: true) }
        else { failConnection(message) }
    }

    private func stopAllStreams() {
        isECGReady = false
        qualityWindow = LiveSignalQuality()
        signalQuality = .unknown
        watchdog = H10SignalWatchdog()
        streamWatchdog?.cancel(); streamWatchdog = nil
        metricWatchdog?.cancel(); metricWatchdog = nil
        hrTask?.cancel();  ecgTask?.cancel()
        hrTask = nil;      ecgTask = nil
        history = PreEventBuffer()
        clearHRMetrics()
        batteryLevel = nil
    }

    // MARK: - Manual events (app, notifications, and Live Activity)
    @discardableResult
    public func markEvent() -> Bool {
        guard hasFreshECG, !deviceId.isEmpty else { return false }
        let clock = Date().epochMilliseconds
        let timestamp: UInt64
        if let lastMark, lastMark >= clock, lastMark - clock < 10 {
            timestamp = lastMark + 1
        } else {
            timestamp = clock
        }
        guard eventClips.mark(at: timestamp, history: history) else {
            refreshEventCapture()
            return false
        }
        if !isEventRecording { recordingError = nil }
        lastMark = timestamp
        EventPrompts.shared.accept(timestamp)
        if continuous.window?.contains(timestamp) == true { continuous.storage.markEvent(timestamp: timestamp) }
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        refreshEventCapture()
        updateMonitoringMarker()
        return true
    }

    private func refreshEventCapture() {
        eventRecordTask?.cancel()
        eventRecordTask = nil
        let wasRecording = isEventRecording
        isEventRecording = eventClips.end != nil
        eventCaptureEndsAt = eventClips.end.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        if wasRecording && !isEventRecording { EventPrompts.shared.captureEnded() }
        updateLiveActivity()
        guard let timeout = eventClips.nextTimeout else { return }
        eventRecordTask = Task {
            let now = Date().epochMilliseconds
            do { try await Task.sleep(for: .milliseconds(timeout - min(timeout, now))) }
            catch { return }
            guard !Task.isCancelled else { return }
            self.eventClips.expire(at: timeout)
            self.refreshEventCapture()
        }
    }

    private var liveActivityStatus: String {
        if !isConnected { return isRecovering || isStreaming ? AppLocalization.current.text("Reconnecting · ECG gap") : AppLocalization.current.text("Disconnected") }
        if !hasFreshECG { return AppLocalization.current.text("Waiting for ECG") }
        if isStreaming && isEventRecording { return AppLocalization.current.text("Recording + event clip") }
        if isEventRecording { return AppLocalization.current.text("Saving event clip") }
        return isStreaming ? AppLocalization.current.text("Recording ECG") : AppLocalization.current.text("Ready for events · 30 s buffer")
    }

    func refreshPresentationPreferences() {
        objectWillChange.send()
        updateLiveActivity()
    }

    private func updateLiveActivity(allowStart: Bool = false, throttled: Bool = false) {
        liveActivity.present(.init(
            isEventRecording: isEventRecording,
            currentHR: Int(currentHR),
            recordingStatus: liveActivityStatus,
            canMarkEvent: hasFreshECG,
            languageCode: AppLocalization.current.languageCode
        ), allowStart: allowStart, throttled: throttled)
    }

    // MARK: - Session control
    public func startStreaming(duration: TimeInterval? = nil) {
        guard hasFreshECG, !isStreaming else { return }
        if let duration, !duration.isFinite || !(1...31_536_000).contains(duration) { return }
        let start = Date()
        guard continuous.start(at: start, duration: duration) else { return }
        recordingError = nil
        recordingStartedAt = start
        recordingEndsAt = duration.map { start.addingTimeInterval($0) }
        isStreaming = true
        updateMonitoringMarker()
        updateLiveActivity()
        if let deadline = recordingEndsAt {
            recordingTimer = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                    guard let self, !Task.isCancelled else { return }
                    self.finishRecordingUI()
                    // Drain in-flight ECG packets by sample time, independently of event capture.
                    let drainUntil = deadline.addingTimeInterval(RecordingPolicy.eventDrainSeconds)
                    try await Task.sleep(for: .seconds(max(0, drainUntil.timeIntervalSinceNow)))
                    if !Task.isCancelled { self.stopStreaming() }
                } catch { return }
            }
        }
    }

    private func finishRecordingUI() {
        isStreaming = false
        recordingStartedAt = nil
        recordingEndsAt = nil
        updateLiveActivity()
    }

    public func stopStreaming() {
        guard continuous.window != nil || isStreaming else { return }
        recordingTimer?.cancel()
        recordingTimer = nil
        continuous.stop()
        finishRecordingUI()
    }

    func resumeRecordingPresentation() {
        switch continuous.window?.phase(at: Date()) {
        case .closed: stopStreaming()
        case .draining: if isStreaming { finishRecordingUI() }
        case .recording, nil: break
        }
        if eventClips.expire(at: Date().epochMilliseconds) { refreshEventCapture() }
        expireMetrics()
        updateLiveActivity(allowStart: isConnected)
    }

    @MainActor
    public func stopEventRecordingWindow() {
        guard isEventRecording else { return }
        eventClips.stop()
        refreshEventCapture()
    }

}

// MARK: - Polar SDK events
extension PolarManager {
    private func receive(_ event: H10SDKObserver.Event) {
        switch event {
        case .connecting(let id):
            guard link.targetID == id, !link.transportConnected, checkRecoveryDeadline() else { return }
            connectionStatus = isRecovering ? LocalizedMessage("Reconnecting to H10") : LocalizedMessage("Connecting to H10 \(id)")
        case .connected(let id):
            transportConnected(id)
        case .closed(let id, let action):
            transportClosed(id, action: action)
        case .ready(let id, let feature):
            startFeature(feature, on: id)
        case .ecgUnavailable(let id):
            guard link.targetID == id, isConnected, !isECGReady, checkRecoveryDeadline() else { return }
            if isRecovering { recoverConnection(closeTransport: true) }
            else {
                failConnection(LocalizedMessage("The connected device reports that ECG streaming is unavailable. Select a Polar H10 and check its firmware."))
            }
        case .battery(let id, let level):
            batteryLevelReceived(id, batteryLevel: level)
        case .power(let enabled):
            if enabled { blePowerOn() } else { blePowerOff() }
        }
    }

    private func transportConnected(_ id: String) {
        guard checkRecoveryDeadline(), link.targetID == id, connectionPermit?.isValid() == true else {
            api.disconnect(id)
            return
        }
        guard link.connected(id) else { return }
        isConnected = true
        isConnecting = false
        connectionFailed = false
        deviceId = id
        prepareConnectedTransport()
        connectionStatus = LocalizedMessage("Preparing sensor services")
        armConnectionTimeout(seconds: 30, message: LocalizedMessage("Bluetooth connected, but the ECG service did not become ready. Check H10 firmware and close other sensor apps, then reconnect."))
        updateLiveActivity(allowStart: true)
        // 9.1 replays readiness for an already open session. Each feature can
        // start only once even if the replay races the direct readiness check.
        let generation = link.generation
        Task { [weak self] in
            guard let self, let ready = try? await self.api.read({
                ($0.isFeatureReady(id, feature: .feature_hr),
                 $0.isFeatureReady(id, feature: .feature_polar_online_streaming))
            }), self.link.accepts(id: id, generation: generation) else { return }
            if ready.0 { self.startFeature(.heartRate, on: id) }
            if ready.1 { self.startFeature(.ecg, on: id) }
        }
    }

    private func startFeature(_ feature: H10ConnectionLifecycle.Feature, on id: String) {
        guard isConnected, checkRecoveryDeadline(), connectionPermit?.isValid() == true,
              link.request(feature, id: id) else { return }
        switch feature {
        case .heartRate: startHRStream()
        case .ecg: startECGStream()
        }
    }

    private func transportClosed(_ id: String, action: H10DisconnectAction) {
        guard checkRecoveryDeadline() else { return }
        let isClosing = closingID == id
        guard isClosing || link.targetID == id else { return }
        if isClosing && !isRecovering {
            completeTransportClose()
            return
        }
        switch action {
        case .removePairing:
            failConnection(LocalizedMessage("The H10 reported a pairing problem. If it is listed in iPhone Bluetooth settings, forget that H10 entry, then reconnect from this app."))
        case .retryPairing:
            failConnection(LocalizedMessage("Pairing did not finish. Put your H10 in pairing mode and connect again."))
        case .deviceCommand:
            failConnection(LocalizedMessage("The H10 stopped after a device command. Reconnect when the sensor is ready."))
        case .lost, .retrySetup:
            if isClosing {
                completeTransportClose()
                return
            }
            // An unclassified trailing close from a previous same-ID attempt
            // cannot interrupt the current opening. Its watchdog remains armed.
            guard link.transportConnected || action == .retrySetup else { return }
            guard link.disconnected(id) else { return }
            if isECGReady || isRecovering {
                recoverConnection(closeTransport: false)
            } else if action == .retrySetup && !initialRetryUsed {
                // Initial security negotiation gets one new attempt. There was
                // no live ECG yet, so no recovery window or interruption alert.
                initialRetryUsed = true
                connectionPermit?.cancel()
                connectionPermit = nil
                stopAllStreams()
                isConnected = false
                isConnecting = true
                link.begin(id)
                connectionStatus = LocalizedMessage("Reconnecting to H10")
                armConnectionTimeout(seconds: 30, message: LocalizedMessage("H10 did not connect. Check strap contact, the sensor ID and other Bluetooth connections, then try again."))
                requestConnection(id)
                updateLiveActivity()
            } else {
                failConnection(LocalizedMessage("H10 did not connect. Check strap contact, the sensor ID and other Bluetooth connections, then try again."))
            }
        }
        if isClosing { completeTransportClose() }
    }

    public func batteryLevelReceived(_ id: String, batteryLevel: UInt) {
        guard isConnected, id == deviceId, batteryLevel <= 100 else { return }
        self.batteryLevel = batteryLevel
    }
    public func blePowerOn() {
        bluetoothAvailable = true
        guard isRecovering, checkRecoveryDeadline() else { return }
        connectionStatus = LocalizedMessage("Reconnecting to H10")
        driveRecovery()
    }

    public func blePowerOff() {
        bluetoothAvailable = false
        if isECGReady || isRecovering {
            if link.targetID != nil { recoverConnection(closeTransport: true) }
            connectionStatus = LocalizedMessage("Waiting for Bluetooth. Enable it to resume monitoring.")
            return
        }
        if isConnected || isConnecting || isSelectingSensor { disconnect() }
        connectionStatus = LocalizedMessage("Bluetooth is unavailable. Enable Bluetooth and allow access in Settings, then reconnect.")
    }
}
