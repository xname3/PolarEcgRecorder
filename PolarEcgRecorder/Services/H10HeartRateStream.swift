import PolarBleSdk

/// A heart-rate notification failure can occur while ECG is still healthy.
/// Only resubscribe to HR, never restart ECG or open another BLE connection.
@MainActor
enum H10HeartRateStream {
    typealias Stream = AsyncThrowingStream<PolarHrData, Error>
    private static let delays: [Duration] = [.seconds(2), .seconds(5), .seconds(15)]

    static func observe(
        isCurrent: @MainActor () -> Bool,
        subscribe: @MainActor () async throws -> Stream,
        receive: @MainActor (PolarHrData) -> Void,
        interrupted: @MainActor () -> Void,
        wait: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        var retries = 0
        while !Task.isCancelled && isCurrent() {
            do {
                let stream = try await subscribe()
                for try await data in stream {
                    guard !Task.isCancelled, isCurrent() else { return }
                    guard !data.isEmpty else { continue }
                    retries = 0
                    receive(data)
                }
            } catch {
                // Both a failed subscription and a finished stream lose HR.
            }
            guard !Task.isCancelled, isCurrent() else { return }
            if retries == 0 { interrupted() }
            guard retries < delays.count else { return }
            do { try await wait(delays[retries]) } catch { return }
            retries += 1
        }
    }
}
