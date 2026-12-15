import Foundation
import PolarBleSdk
import Synchronization

/// Rechecked at the point of use, including after a blocked SDK settings query.
nonisolated final class H10CommandPermit: Sendable {
    private enum State: Sendable { case pending(ContinuousClock.Instant), live, cancelled }
    private let state: Mutex<State>

    init(until instant: ContinuousClock.Instant) { state = Mutex(.pending(instant)) }

    func cancel() { state.withLock { $0 = .cancelled } }

    @discardableResult
    func advance(until instant: ContinuousClock.Instant?) -> Bool {
        state.withLock {
            guard case .pending(let deadline) = $0, .now < deadline else { return false }
            $0 = instant.map(State.pending) ?? .live
            return true
        }
    }

    func isValid(at instant: ContinuousClock.Instant = .now) -> Bool {
        state.withLock {
            switch $0 {
            case .pending(let end): instant < end
            case .live: true
            case .cancelled: false
            }
        }
    }
}

/// Keep synchronous entry points on the same queue as the SDK's listener.
/// The async PMD settings request suspends the worker, leaving the UI free.
nonisolated private final class H10MainQueueExecutor: TaskExecutor {
    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        DispatchQueue.main.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

/// Polar 9.1's Swift 5 API is non-Sendable and its asynchronous settings query
/// runs on the generic executor. One task owns the SDK for its entire lifetime.
/// Only commands, value snapshots and sample streams cross that boundary.
nonisolated final class H10SDKClient: Sendable {
    private enum Command: Sendable {
        case perform(@Sendable (any PolarBleApi) -> Void)
        case settings(String, H10CommandPermit, CheckedContinuation<Settings, any Error>)
    }

    struct Settings: Sendable {
        let selection: [Int: UInt32]
        let supportsECG: Bool

        init(_ value: PolarSensorSetting) {
            supportsECG = value.settings[.sampleRate]?.contains(130) == true
            var selected = [Int: UInt32]()
            for (key, values) in value.settings { selected[key.rawValue] = values.max() }
            selected[PolarSensorSetting.SettingType.sampleRate.rawValue] = 130
            selection = selected
        }

        func sensorSetting() throws -> PolarSensorSetting {
            var values = [PolarSensorSetting.SettingType: UInt32]()
            for (raw, value) in selection {
                if let key = PolarSensorSetting.SettingType(rawValue: raw) { values[key] = value }
            }
            return try PolarSensorSetting(values)
        }
    }

    private let requests: AsyncStream<Command>.Continuation

    init(observer: H10SDKObserver) {
        let (commands, requests) = AsyncStream<Command>.makeStream()
        self.requests = requests
        Task.detached(executorPreference: H10MainQueueExecutor(), priority: .userInitiated) {
            var options = PolarBleSdkOptions()
            options.automaticallySubscribeToHrNotifications = false
            var api = PolarBleApiDefaultImpl.polarImplementation(
                .main, features: [.feature_hr, .feature_battery_info, .feature_polar_online_streaming],
                options: options
            )
            api.automaticReconnection = false
            api.observer = observer
            api.deviceInfoObserver = observer
            api.powerStateObserver = observer
            api.deviceFeaturesObserver = observer

            for await command in commands {
                switch command {
                case .perform(let work):
                    work(api)
                case .settings(let id, let permit, let completion):
                    do {
                        guard permit.isValid(), api.isBlePowered else { throw CancellationError() }
                        let value = try await api.requestStreamSettings(id, feature: .ecg)
                        guard permit.isValid() else { throw CancellationError() }
                        completion.resume(returning: Settings(value))
                    } catch { completion.resume(throwing: error) }
                }
            }
        }
    }

    deinit { requests.finish() }

    func connect(_ id: String, permit: H10CommandPermit, onFailure: @escaping @MainActor @Sendable (String) -> Void) {
        requests.yield(.perform { api in
            guard permit.isValid(), api.isBlePowered else { return }
            do { try api.connectToDevice(id) }
            catch {
                let detail = error.localizedDescription
                DispatchQueue.main.async { onFailure(detail) }
            }
        })
    }

    func disconnect(_ id: String, requested: @escaping @MainActor @Sendable () -> Void = {}) {
        requests.yield(.perform { api in
            try? api.disconnectFromDevice(id)
            DispatchQueue.main.async { requested() }
        })
    }

    func settings(_ id: String, permit: H10CommandPermit) async throws -> Settings {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { requests.yield(.settings(id, permit, $0)) }
    }

    func read<Value: Sendable>(permit: H10CommandPermit? = nil, _ work: @escaping @Sendable (any PolarBleApi) throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { completion in
            requests.yield(.perform { api in
                completion.resume(with: Result {
                    if let permit, !permit.isValid() || !api.isBlePowered { throw CancellationError() }
                    return try work(api)
                })
            })
        }
    }
}
