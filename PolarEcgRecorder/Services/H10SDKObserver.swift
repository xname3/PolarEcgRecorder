import CoreBluetooth
import Foundation
import PolarBleSdk

/// Keep SDK-specific values on the callback's executor. In 9.1 the battery
/// observer is called from an SDK task even with a main-queue BLE listener.
nonisolated final class H10SDKObserver: PolarBleApiObserver, PolarBleApiDeviceInfoObserver,
    PolarBleApiPowerStateObserver, PolarBleApiDeviceFeaturesObserver, Sendable {
    enum Event: Sendable {
        case connecting(String)
        case connected(String)
        case closed(String, H10DisconnectAction)
        case ready(String, H10ConnectionLifecycle.Feature)
        case ecgUnavailable(String)
        case battery(String, UInt)
        case power(Bool)
    }

    private let receive: @MainActor @Sendable (Event) -> Void

    init(receive: @escaping @MainActor @Sendable (Event) -> Void) {
        self.receive = receive
    }

    private func send(_ event: Event) {
        DispatchQueue.main.async { [receive] in receive(event) }
    }

    func deviceConnecting(_ device: PolarDeviceInfo) { send(.connecting(device.deviceId)) }
    func deviceConnected(_ device: PolarDeviceInfo) { send(.connected(device.deviceId)) }

    // The SDK also invokes the deprecated Bool callback. Its default implementation
    // is a no-op, so only the typed callback may start recovery.
    func deviceDisconnected(_ device: PolarDeviceInfo, info: PolarBleDisconnectInfo) {
        send(.closed(device.deviceId, H10DisconnectAction(info)))
    }

    func bleSdkFeatureReady(_ identifier: String, feature: PolarBleSdkFeature) {
        if feature == .feature_hr { send(.ready(identifier, .heartRate)) }
        if feature == .feature_polar_online_streaming { send(.ready(identifier, .ecg)) }
    }

    func bleSdkFeaturesReadiness(_ identifier: String, ready: [PolarBleSdkFeature], unavailable: [PolarBleSdkFeature]) {
        for feature in ready { bleSdkFeatureReady(identifier, feature: feature) }
        if unavailable.contains(.feature_polar_online_streaming) { send(.ecgUnavailable(identifier)) }
    }

    func batteryLevelReceived(_ identifier: String, batteryLevel: UInt) { send(.battery(identifier, batteryLevel)) }
    func blePowerOn() { send(.power(true)) }
    func blePowerOff() { send(.power(false)) }
    func disInformationReceived(_ identifier: String, uuid: CBUUID, value: String) {}
    func disInformationReceivedWithKeysAsStrings(_ identifier: String, key: String, value: String) {}
    func batteryChargingStatusReceived(_ identifier: String, chargingStatus: BleBasClient.ChargeState) {}
    func polarityMessageReceived(_ identifier: String, isPolarityReversed: Bool) {}
}

nonisolated enum H10DisconnectAction: Equatable, Sendable {
    case lost, retrySetup, retryPairing, removePairing, deviceCommand

    init(_ info: PolarBleDisconnectInfo) {
        switch info.recoveryAction {
        case .retryPairing: self = .retryPairing
        case .removePairingAndPairAgain: self = .removePairing
        // A new connection re-runs read-only setup. Never replay a mark or a
        // recording command in response to a transport error.
        case .retryOperation, .retryConnection: self = .retrySetup
        case .none: self = info.reason == .deviceCommand ? .deviceCommand : .lost
        @unknown default: self = .lost
        }
    }
}
