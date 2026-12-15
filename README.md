# ECG Event Recorder

An offline iPhone app for viewing a single-channel Polar H10 ECG, marking what you feel and sharing selected recordings. The app does not diagnose a rhythm, detect emergencies or send ECG to an AI service. The optional offline review identifies unusual distances between detected ECG peaks for manual inspection. The older rhythm classifier and real-time signal processor remain outside the app target.

See the [first release specification](docs/PRODUCT_SPEC.md), [glossary](GLOSSARY.md) and [design decisions](docs/adr/).

## Connecting a Polar H10

1. Moisten the electrodes, put on the strap and enable Bluetooth. Start the connection in the app. Give iOS permission and match the printed sensor ID. Accept a pairing request only for the intended sensor.
2. Wait for **ECG ready**. Pulse, contact and battery have their own indicators. The app remembers the ID only after receiving advancing ECG samples. You can choose a different H10 or forget the saved selection.
3. Keep the strap within range. A lost link or five seconds without fresh ECG starts recovery for the same H10. The app can send one optional local notification at 30 seconds. Enable it in Settings and grant notification permission.
4. Recovery starts immediately subject to Bluetooth availability and teardown. By default the app retries at 30-second intervals for up to 15 minutes. Settings allow intervals as short as 15 seconds and windows up to 8 hours. A new Bluetooth connection without fresh ECG leaves the deadline running. A deadline reached during suspension is checked on wake.
5. Use **Disconnect sensor** to end monitoring and pending recovery. Closing the app by force ends acquisition. No ECG backfill from the strap is available.

The [connection review](docs/CONNECTION_REVIEW.md) covers pairing, retry timing, app termination, SDK constraints and physical checks.

## Capturing and reviewing ECG

- Monitoring keeps the last 30 seconds of raw signal in memory even if the live preview is hidden. Without continuous recording, only manual event windows are saved.
- **Mark event** immediately records a press time, saves up to 30 seconds of available history and captures the following 15 seconds. Each press gets a time and optional symptom note. Another press before the end extends the clip. A press at or after the end starts a separate clip, even while the previous clip waits for its last packet. Overlapping strips are combined in reports. Gaps remain visible. Missing time cannot be recovered.
- **Start recording** runs until stopped, for 5, 15, 30 or 60 minutes, or for a custom whole number of minutes. The deadline includes signal interruptions. Continuous files rotate hourly by sample time. Stopping a recording leaves monitoring and any event in progress active. Disconnecting closes available data. Closed clips are independent of continuous files.
- After a timed recording ends, **Finishing recording…** can appear for up to five seconds while the app waits for the last ECG packet. Only samples measured before the deadline are included. You can still mark an event while the next recording is unavailable.
- The Lock Screen Live Activity and Dynamic Island provide pulse and event controls where supported. iOS controls [activity duration](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities), [interaction and unlocking](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities) and [background execution](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html). The in-app action works independently.
- Select 1, 2, 5, 10 or 15 seconds, a fixed or automatic scale, and raw, stabilized or smoothed display. Pause only the preview, tap for detail or hold to inspect a value. Use the amplitude menu to lock Auto or overlay the original signal. Preview settings never change stored samples or reports. See the [graph review](docs/ECG_GRAPH_REVIEW.md).
- Rotate the live preview to landscape for a full-screen monitor. Drag right to review up to 30 seconds of recent ECG, drag left toward the live edge or double-tap to resume immediately. Pinch to change the viewing window. **Event** always marks the current moment, even while reviewing earlier samples. Rotate back for recording controls. Settings → Display includes an optional landscape-only wake setting.
- Open a saved clip to see the 10 seconds before the press and five seconds after it. Use **Event view** for the full 45-second window or to jump to the estimated symptom time. A note can include a separate estimate of how many seconds before the press the symptom occurred, position, activity, intensity and other symptoms.
- Drag the overview to navigate. Its color strip estimates signal quality. Choose **Measure** and tap two points to compare the original sample times and voltages. **Intervals to review** is an experimental setting that starts off and never triggers alarms or saves an event.
- Rotate an open recording to review the selected passage full screen. Pan and pinch to navigate. Rotate back for the position slider, marked events, notes and reports.
- Live pulse extrema are temporary. Descriptive RMSSD uses a recent 30-second RR window with quality checks. An unavailable estimate appears as **N/A** with a reason. A measured zero stays zero. The [measurement notes](docs/UI_REVIEW.md) describe the checks and limits. No clinical validation is implied.

## Storage, privacy and backup

Recordings, symptom notes and profile fields live under Application Support/ECG. File names use UTC. Sensor files contain Unix milliseconds. The app uses [file protection after the first unlock](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication) to keep writing while locked and requests [backup exclusion](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup). History shows complete recording sizes and individual parts. Settings show local usage and available capacity. The app warns when space falls below 256 MiB.

Automatic cleanup is off by default. Choose 7, 14, 30 or 90 days to remove completed continuous recordings based on the newest file in each recording. The app checks at launch and periodically during use. It preserves active recordings, manual clips and notes.

Manual deletion removes a note when the last recording containing its mark is deleted. A clip or continuous recording still in progress counts as a copy. The profile stores a date of birth as a calendar day.

Optional device authentication protects saved data, the profile, backup controls and export paths. The lock does not follow files shared outside the app. Personal backups contain closed recordings, associated notes and the optional profile. The .ecgbackup file is **unencrypted**. Store it privately. Leaving the storage screen or sending the app to the background during backup preparation cancels that work and removes the temporary copy. Closing the share sheet also removes the temporary copy.

Restore only your own backups. The app checks a SHA-256 digest for damage, stages files privately, skips identical files and rejects conflicting contents before importing. A checksum cannot prove origin.

## Reviewing and exporting

Use **Create report** in history to select a period or individual marks. From a recording, the default selection covers its hourly parts. Choose any optional profile fields and notes explicitly. Share via the iOS share sheet, including Mail when configured.

The HR and RR files include the strap's contact status. When contact is lost, the app keeps the original readings for export, clears the live estimates and excludes those readings from summaries. Backups and recording analysis use the current file formats only. There is no migration of earlier development data.

The landscape A4 PDF shows the time and position of each press. Original sensor voltage is the default. Choose stabilized ECG or both versions on separate pages. For eligible continuous recordings it includes one minute of ECG for each slowest and fastest mean sensor rate. The averaging window is 15–60 seconds, initially 30. A standalone event has no extrema summary. Print at actual size and check the calibration mark.

The PDF includes an event overview and uses calibrated strips with clipping warnings. Optional details include a 50 mm/s close-up, an RR chart and the current A/B measurement. The experimental analysis export includes estimated times and candidates for review. Exporting selected notes to JSON requires a separate choice.

Additional files create a ZIP of the selected strips with timing and event data. CSV preserves original voltages, HR and RR. EDF+ includes sample status and gap annotations. ISHNE requires uninterrupted eligible ECG. Use **Export originals** to share complete, byte-identical source CSVs from any combination of recordings. One file shares directly and multiple files create a ZIP. Individual files are also under **Source files**. Confirm format support and handling of gaps in the receiving software. See [file formats and independent checks](docs/ECG_EXPORT.md).

## Build and verification

Open PolarEcgRecorder.xcodeproj and select the PolarEcgRecorder scheme. The app and its Live Activity extension both require iOS 26.5. All four project targets use Swift 6 language mode. The local build uses Xcode 27.2 and Apple Swift 6.4.2.

Swift Package Manager resolves [Polar BLE SDK 9.1.0](https://github.com/polarofficial/polar-ble-sdk/releases/tag/9.1.0) and its dependencies SwiftProtobuf 1.43.0 and Zip 2.1.2. Keep the shared `Package.resolved` under version control. The app and widget share English and Slovak catalogs and respect the in-app language preference. See [App Review preparation](docs/APP_STORE_REVIEW.md) for the hardware demonstration and support links.

```sh
python3 scripts/validate_localizations.py
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test \
  -project PolarEcgRecorder.xcodeproj -scheme PolarEcgRecorder \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.0' \
  -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO
```

Tests cover connection and timing logic, heart rate resubscription, ECG display, event and recording boundaries, retention, private backup integrity, selected reports and independent file readback fixtures. Synthetic screenshot tests exercise the connected layout. UI tests exercise the app without a sensor, including recovery settings, language changes and accessibility text sizes.

## Physical verification before release

1. Follow the [H10 checks](docs/CONNECTION_REVIEW.md) with two nearby straps, denied permissions, secure pairing, another receiver and repeated outages. Verify single-stream recovery after an ECG stall while pulse still updates.
2. Mark from the Lock Screen and inside the app, both with and without continuous recording. Include a press five seconds before a timed stop and one across an hourly boundary. Compare raw samples, timestamps, marks and the PDF.
3. Cover short and extended interruptions, Bluetooth off and on, notifications disabled, cancellation, app termination and background return. Record missing and duplicate samples and any lost marks.
4. Run day and overnight sessions with a locked iPhone. Measure actual recovery latency, battery use, drift and storage. Confirm file access after rotation and device authentication after returning from the background.
5. Verify the paper scale on a real printer, format compatibility in the intended reader, and a backup restore on a separate test installation. Simulator tests cannot establish these results.
