# H10 connection and recovery

Reviewed against the locally resolved Polar BLE SDK 9.1.0 on 2026-12-14. The [product specification](PRODUCT_SPEC.md) defines the acceptance criteria. Device measurements are still required.

## Pairing and starting ECG

1. **Connect Polar H10** uses the last sensor that delivered ECG. With no saved selection the app opens a 20-second search. **Choose a different H10** starts a fresh search. The list retains results after the search ends. Search again to refresh availability.
2. Match the ID printed on the sensor, including during any system pairing request. The app rejects other models, invalid IDs and advertisements containing a different ID in the name. A busy sensor remains visible and unavailable for selection. Verify [Secure mode and Bluetooth sharing](https://support.polar.com/e_manuals/h10-heart-rate-sensor/polar-h10-user-manual-english/sensor-settings.htm) with the actual strap. The dual-device setting describes sharing heart rate and gives no assurance of two simultaneous ECG streams.
3. The first connection has a 30-second timeout, followed by up to 30 seconds for services and 15 seconds for ECG settings and first samples. Each connection generation allows one active HR stream and one active ECG stream. The app requires 130 Hz ECG.
4. Only advancing ECG samples from the selected H10 set **ECG ready** and save its ID. A failed pairing negotiation asks the wearer to retry pairing. Only the explicit pairing removal action recommends forgetting the affected iOS pairing. Forgetting the selection in app settings leaves the iOS pairing and an active monitoring session intact.

SDK 9.1.0 reports feature readiness before updating its internal feature map. The app accepts that callback and also queries the map to catch earlier callbacks. The SDK can report online streaming ready when either HR or PMD is ready. Querying ECG settings verifies PMD notifications. The app retries only the typed `notificationNotEnabled` settings error, up to 40 attempts spaced 250 ms apart inside the ECG startup timeout. A change in the Swift error enum can change a bridged numeric error code. Tests verify the typed case and the localized advice.

[SDK options](https://github.com/polarofficial/polar-ble-sdk/blob/715e4f7a62cc82d302a7a6f4261d5f0e67d89926/sources/iOS/ios-communications/Sources/PolarBleSdk/sdk/api/PolarBleSdkOptions.swift) disable automatic heart rate notification subscription. The explicit HR stream owns its notifications while monitoring. Other Bluetooth notifications can still wake the app.

If the HR subscription fails or ends while the same sensor connection remains active, the app clears HR and RR values and retries that subscription after delays of 2, 5 and 15 seconds. Only a nonempty HR update resets this retry budget. Disconnecting cancels any pending retry. ECG acquisition, manual event capture and the independent Bluetooth recovery deadline continue unchanged.

## Swift 6 and SDK disconnect handling

One task owns the SDK instance. It uses a main-queue executor for synchronous SDK calls. The observer transfers only IDs, scalar values and app-defined events back to the main actor. This also handles battery callbacks from SDK tasks. The SDK can replay connection and feature readiness for an open connection. The app checks the selected sensor, connection generation and feature state before starting streams.

SDK 9.1 calls both the [typed and deprecated disconnect methods](https://github.com/polarofficial/polar-ble-sdk/blob/715e4f7a62cc82d302a7a6f4261d5f0e67d89926/sources/iOS/ios-communications/Sources/PolarBleSdk/sdk/api/PolarBleApiObservers.swift). The app handles only the typed callback. The legacy method uses its default empty implementation.

| SDK action | App response |
|---|---|
| `retryOperation` or `retryConnection` | Re-establish the same connection and repeat service discovery and read-only setup. Allow one retry during initial setup. After monitoring starts keep the original recovery budget. An event button press is never replayed. |
| `retryPairing` | Stop automatic attempts and ask the wearer to try pairing again. |
| `removePairingAndPairAgain` | Stop automatic attempts and provide guidance about removing the affected pairing. |
| `none` | Handle normal loss under the app's recovery policy. An intentional disconnect or explicit `deviceCommand` ends automatic attempts. |

## One recovery window per interruption

| Condition | Behavior |
|---|---|
| Lost link, ended stream or stalled ECG after monitoring starts | Recover the selected ID. Reject previous stream callbacks, clear the pre-event buffer and RR estimates, and keep the continuous recording open. Finish the current event with the available samples. |
| No advancing ECG for five seconds | Marking becomes unavailable at the five-second boundary. The watchdog initiates recovery when iOS runs it. HR, battery updates and duplicate frames cannot extend ECG freshness. |
| Bluetooth off | Suspend attempts while the original recovery clock runs. Re-evaluate the clock and retry eligibility on power restoration. A revoked permission requires user action. |
| Brief Bluetooth reconnection with no ECG | Continue the original deadline. HR or transport availability alone cannot end the outage. |
| Fresh ECG from the selected H10 | Cancel the reminder and remaining attempts. Resume the active recording with an explicit timestamp gap. Refill the event buffer from newly received data. |
| Stop or recording deadline | End continuous capture. Recovery can continue for monitoring. |
| Disconnect or cancel recovery | Cancel pending work and the interruption reminder. Close active files. |
| Recovery expires | Reject late work, close files and show the last ECG time if available. The wearer can initiate a new connection. |

The default retry interval is **30 seconds** over **15 minutes**. Settings allow a shortest interval of **15 seconds** and a longest window of **8 hours**. Each outage uses a snapshot of these settings. The clock starts at the last accepted ECG packet. The app starts recovery immediately on detecting an interruption, subject to transport cleanup. The next interval runs from the actual attempt start. A pending attempt has its own opening timeout. Delayed wakeups skip missed attempts. The optional 30-second local alert requires notification consent. It is scheduled once per interruption and cancelled on recovery or intentional disconnect.

The app owns retries. The [SDK listener](https://github.com/polarofficial/polar-ble-sdk/blob/715e4f7a62cc82d302a7a6f4261d5f0e67d89926/sources/iOS/ios-communications/Sources/iOSCommunications/ble/endpoints/corebluetooth/central/CBDeviceListenerImpl.swift) can reopen a parked connection on advertisements. Disabling `automaticReconnection` avoids a second independent retry loop. The [SDK observer bridge](https://github.com/polarofficial/polar-ble-sdk/blob/715e4f7a62cc82d302a7a6f4261d5f0e67d89926/sources/iOS/ios-communications/Sources/PolarBleSdk/sdk/impl/PolarBleApiImpl.swift) can omit a callback for an unsuccessful opening. The attempt watchdog therefore cancels pending ID searches as well as open links.

The listener uses a 15-second native opening timeout. For a recovery attempt the app reserves three seconds of the configured retry interval for closure if opening stalls. Once a transport is established, service and ECG startup have their own time limits. All waits are capped by the original recovery deadline.

The SDK starts PMD cleanup asynchronously. The app allows one second for it before requesting BLE closure. Another connection waits for the close callback or a three-second fallback starting only after the SDK receives the disconnect request. The SDK's [PMD settings query](https://github.com/polarofficial/polar-ble-sdk/blob/715e4f7a62cc82d302a7a6f4261d5f0e67d89926/sources/iOS/ios-communications/Sources/iOSCommunications/ble/api/model/gatt/client/pmd/BlePmdClient.swift#L320-L326) can wait up to 30 seconds for a response without a Swift task cancellation hook. App cancellation immediately invalidates queued commands. Physical closure may wait for that outstanding query to return. Expired and cancelled commands are checked again before SDK invocation. This can delay the next attempt. SDK callbacks carry an ID without an attempt token. Task generations, ID checks and serialized closure reduce the risk of very late same-ID callbacks. Measure that edge case on hardware.

## Background and termination

[Core Bluetooth background processing](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html) can delay scanning and app execution. Timers are scheduling targets. The app checks elapsed time against a continuous clock when processing recovery events and returning to the foreground. An elapsed deadline takes precedence over a delayed connection callback.

Termination ends acquisition. A protected marker records an active monitoring session and, when available, the current recording file name. On the next launch the app can report the last complete ECG row in that file. A preview-only session has no saved ECG. The marker cannot restore the live pre-event buffer, unfinished writes or missing waveform samples.

The app leaves [Core Bluetooth state preservation and restoration](https://developer.apple.com/documentation/corebluetooth/cbcentralmanageroptionrestoreidentifierkey) disabled. SDK 9.1.0 declares `centralManager(_:willRestoreState:)` even when its restore identifier is nil. This can produce a diagnostic. Adding an identifier alone would leave the recording writers, active generation and event buffer unrestored.

## Verification

Automated tests cover typed disconnect actions, command expiry, settings transfer, the sensor ID filter, cancelled work, duplicate starts, stale packets, stalled ECG, the retry budget and delayed wakeups. The synthetic timing test checks fresh ECG at 4,999 ms and unavailable ECG at 5,000 ms. It measures the decision boundary independently of iOS scheduling delays.

Before claiming reliability, test the following with a physical iPhone and H10, both during preview and continuous recording.

1. Test first pairing with Secure mode, a remembered strap, two nearby H10s, another receiver occupying a connection and a non-H10 Polar sensor. Check [Polar pairing guidance](https://support.polar.com/e_manuals/h10-heart-rate-sensor/polar-h10-user-manual-english/pairing.htm). Cancel each stage and immediately retry the same ID.
2. Leave range with the screen locked. Return both before and after the deadline and repeat with Bluetooth toggled off and on. Verify one stream, the notification count and the gap in raw files and reports.
3. Interrupt ECG while HR continues. Compare elapsed time to last ECG, disabled marking, first recovery attempt and first fresh ECG. Repeat with missed or delayed callbacks and expired recording deadlines.
4. Interrupt a marked event. Confirm partial capture and mark again shortly after recovery. Compare the new history duration with the actual post-recovery interval.
5. Check the sensor stops streaming after manual disconnect. Compare day and overnight runs, including the eight-hour recovery limit. Record iOS, firmware, app version, successes, latency, lost or duplicate samples, missed marks and battery use.
