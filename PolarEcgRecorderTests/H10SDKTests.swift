import Foundation
import PolarBleSdk
import Testing
@testable import PolarEcgRecorder

struct H10SDKTests {
    #if targetEnvironment(simulator)
    @Test func sdkCommandsStayOnTheListenerQueueAndRejectExpiredWork() async throws {
        let client = H10SDKClient(observer: H10SDKObserver { _ in })
        let onMainThread = try await client.read { _ in Thread.isMainThread }
        #expect(onMainThread)

        let expired = H10CommandPermit(until: .now - .seconds(1))
        do {
            try await client.read(permit: expired) { _ -> Void in
                Issue.record("The expired request reached the SDK")
            }
            Issue.record("Expected an expired request to be cancelled")
        } catch { #expect(error is CancellationError) }

        // A rejected command must not terminate the worker.
        let stillAvailable = try await client.read { _ in Thread.isMainThread }
        #expect(stillAvailable)
    }
    #endif

    @Test func pairingActionsRemainDistinctFromTransientFailures() {
        let retry = H10DisconnectAction(.init(reason: .pairingNegotiationFailed, recoveryAction: .retryPairing))
        let forget = H10DisconnectAction(.init(reason: .pairingInformationRemoved, recoveryAction: .removePairingAndPairAgain))
        let encryption = H10DisconnectAction(.init(reason: .encryptionTimedOut, recoveryAction: .retryConnection))
        let setup = H10DisconnectAction(.init(reason: .uuidNotAllowed, recoveryAction: .retryOperation))
        let ordinary = H10DisconnectAction(.init(reason: .connectionLost, recoveryAction: .none))
        let command = H10DisconnectAction(.init(reason: .deviceCommand, recoveryAction: .none, deviceCommand: .turnOff))
        #expect(retry == .retryPairing)
        #expect(forget == .removePairing)
        #expect(encryption == .retrySetup)
        #expect(setup == .retrySetup)
        #expect(ordinary == .lost)
        #expect(command == .deviceCommand)
    }

    @Test func cancelledOrExpiredCommandsCannotStartAfterQueuedWork() {
        let now = ContinuousClock.now
        let permit = H10CommandPermit(until: now + .seconds(15))
        #expect(permit.isValid(at: now))
        #expect(!permit.isValid(at: now + .seconds(15)))
        permit.cancel()
        permit.advance(until: nil)
        #expect(!permit.isValid(at: now))
        let expired = H10CommandPermit(until: now - .seconds(1))
        #expect(!expired.advance(until: now + .seconds(15)))
        #expect(!expired.advance(until: nil))
        #expect(!expired.isValid(at: now))
        let replacement = H10CommandPermit(until: now + .seconds(15))
        replacement.advance(until: nil)
        #expect(replacement.isValid(at: now + .seconds(300)))
        replacement.cancel()
        #expect(!replacement.isValid(at: now + .seconds(300)))
    }

    @Test func sdkSettingSnapshotKeepsResolutionAndChecksRate() throws {
        let offered = try PolarSensorSetting([.sampleRate: 130, .resolution: 14])
        let snapshot = H10SDKClient.Settings(offered)
        #expect(snapshot.supportsECG)
        let reconstructed = try snapshot.sensorSetting()
        #expect(reconstructed.settings == offered.settings)
        let wrongRate = try PolarSensorSetting([.sampleRate: 52])
        #expect(!H10SDKClient.Settings(wrongRate).supportsECG)
    }
}
