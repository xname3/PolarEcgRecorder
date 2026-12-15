# ECG Event Recorder · First release

**Release criteria.** This document describes the intended product and checks that still require physical devices. The [README](../README.md) and existing technical reviews describe the current implementation. See the [glossary](../GLOSSARY.md) for terms and the decisions linked below for trade-offs.

## Purpose and limits

Let a wearer see a readable single-channel ECG from a Polar H10, mark a moment they want to revisit, and share selected data offline. Personal fitness and wellbeing are the intended direction for a possible public release. The waveform has priority over training metrics. Remove training zones from the dashboard and Live Activity.

Keep observations separate from signal measurements. The first release makes no diagnosis, gives no assurance of a normal rhythm and sends no rhythm alarms. Defer automated detection of premature beats or pauses pending independent validation against expert-labelled ECG, including motion, poor contact and dropouts. Measure false positives and missed events separately. AI analysis remains external and user initiated.

Before any public release, assess the actual intended use together with the features, onboarding, profile, symptom prompts, reports and store claims. The current design includes optional clinical context and sharing with a clinician. Review those workflows explicitly. No certification, regulatory classification or App Store clearance is assumed. Relevant references include [EU MDR, recital 19 and Article 2](https://eur-lex.europa.eu/eli/reg/2017/745/oj/eng), [MDCG 2019-11 rev. 1](https://health.ec.europa.eu/system/files/2025-06/mdcg_2019_11_en.pdf) and [App Review Guidelines 1.4.1 and 5.1.3](https://developer.apple.com/app-store/review/guidelines/).

## First priority · Reliable H10 monitoring

The wearer must be able to tell whether the chosen strap is delivering live ECG, including while the phone is locked. Treat reliable pairing, sustained reception and recovery as release criteria. The [connection review](CONNECTION_REVIEW.md) describes the current implementation and its limits. The requirements below describe the target.

### Selecting and pairing a strap

- Guide the wearer through fitting the strap, enabling Bluetooth, granting access and matching the H10's printed ID in the app. Explain any system pairing request and allow cancellation. Test with [Polar Secure mode](https://support.polar.com/e_manuals/h10-heart-rate-sensor/polar-h10-user-manual-english/sensor-settings.htm) enabled.
- Remember the selected H10 only after receiving its ECG. Offer an explicit way to change or forget the selection in the app. Explain separately when an iOS pairing needs attention. Never silently substitute a stronger or more readily available sensor.
- Distinguish a missing strap, a busy strap, disabled Bluetooth, denied access, pairing failure and an ECG stream that failed to start whenever the cause is known. Show a specific next step and a retry action. If the cause is uncertain, describe what the app observed.

### Detecting and recovering from interruptions

- Show searching, connecting, waiting for ECG, ECG ready, recovering and action required. Only fresh ECG samples with advancing timestamps from the selected H10 establish readiness. Track heart rate, RR freshness and electrode contact separately. The app and Live Activity must never imply that ECG is available just because the pulse is updating.
- Detect both a lost Bluetooth link and a stalled ECG stream on a connected link. Attempt automatic recovery of the same strap for transient failures in both cases. Coordinate retries with the Polar SDK so only one connection attempt and one ECG stream can be active. Reject late packets and errors from obsolete attempts.
- Treat repeated link changes without fresh ECG as one interruption. Keep the 30-second notification timer running throughout. Cancel pending notifications on recovery or intentional disconnect. When user action is needed, preserve the available data and show the next step.
- Keep an active continuous recording together across a recoverable interruption. Preserve accepted marks and available samples, show the true gap in the graph, report and raw data, and restart the rolling buffer and filters. A mark just after recovery may have less than 30 seconds of history. Never join samples across the gap to infer a beat, pause or HRV value.
- **Stop recording** and a timed deadline end the recording even during recovery. Monitoring may resume. **Disconnect** cancels recovery as well. If the app is terminated, make the interruption clear on the next launch and show the last saved sample time where available.

### Automatic reconnection

After an interruption during monitoring, start recovery immediately and retry **every 30 seconds for up to 15 minutes** by default. Apply this policy with or without a continuous recording. First-time pairing has its own timeouts.

| Setting | Default | Limit |
|---|---|---|
| Retry interval | 30 seconds | At least 15 seconds between attempts |
| Recovery window | 15 minutes | At most 8 hours per interruption |

Measure elapsed time from the start of the interruption, including time spent in the background. A Bluetooth connection without fresh ECG leaves the original deadline in place. The optional interruption notification remains independent of the retry interval.

Let a pending connection to the selected H10 complete as soon as the strap returns. Start a new attempt only when the previous one has ended and the retry interval has elapsed since its start. [Core Bluetooth background processing](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html) can delay discovery and app execution. Treat the interval as a scheduling target. On wake, check the deadline before accepting a callback or retrying. Skip missed attempts.

When the recovery window expires, cancel pending recovery, close any active recording with its available data and show the last ECG time and a manual reconnect action. Ignore late callbacks. A new interruption after successful ECG recovery gets its own window.

### Connection checks before release

| Test | Required observation |
|---|---|
| First pairing, repeat connection, two nearby H10s, another receiver using the selected strap | Confirm the printed ID throughout. A cancelled pairing or busy strap cannot cause a switch to the other H10. |
| Deny access, turn Bluetooth off and on, then restore access | The app explains the blocker and can reconnect to the chosen strap without an app restart. |
| Keep HR updating while ECG stalls, repeats old packets or ends | ECG becomes unavailable. A duplicate packet or HR update cannot end the interruption. Verify recovery with fresh ECG or a visible request for action. |
| Move out of range and return repeatedly with the phone locked, including an outage over 30 seconds | Exactly one stream resumes. Verify the interruption duration, at most one notification per outage, and the same recording timeline in the files and report. Repeat with notifications disabled. |
| Use a test clock with immediate failures, then repeat with a pending connection | By default, attempts start at 0, 30 and 60 seconds and continue at that interval until 14 min 30 s. At 15 minutes recovery expires. A pending attempt is never duplicated. A pulse alone at 14 min 59 s cannot extend the window. |
| Set a 15-second interval and an 8-hour window, then simulate a delayed wake | Reject shorter intervals and longer windows. Verify no burst of retries after wake, no recovery after expiry and no loss of saved marks. Measure actual retry timing and battery use on a locked iPhone. |
| Lose contact or radio coverage during an event, then mark again eight seconds after reception resumes | Distinguish poor contact from missing samples. For a reception gap, keep the first mark and partial strip. The second mark has eight seconds of new history. |
| Cancel during startup, stop or reach the recording deadline during recovery, then receive late callbacks | No cancelled connection, expired recording or duplicate stream starts. Intentional disconnect leaves no pending reconnect. |

Use controlled tests for packet loss, stale callbacks and timing. Repeat pairing, reconnection and extended day and overnight runs on a physical iPhone and H10, both with and without continuous recording. Record iOS, app and sensor firmware versions, attempts and successes, time to first fresh ECG at startup and after return, unexpected drops, missing and duplicate samples, lost marks and battery use. Inspect saved ECG against the observed interruptions. A successful Bluetooth connection alone cannot establish reliability.

## Capture and review

| Wearer action | Expected result |
|---|---|
| Connect a worn H10 | Wait for actual ECG samples. Show connection, signal availability, contact when reported, strap battery and recording status. Keep the last 30 seconds available in memory, even with live preview hidden. |
| Monitor without recording | Show live ECG, heart rate and temporary minimum and maximum. Only a manual mark saves ECG. No automatic strips or persistent extrema history. |
| Start recording | Save received ECG until stopped or for 5, 15, 30, 60 minutes or a custom duration. Show elapsed or remaining time. Count interruptions toward the deadline. After stopping, continue monitoring while connected. |
| Mark an event | Save the available 30 seconds before and 15 seconds after the mark. Preserve each press with its date, time and offset. A recording deadline cannot cut short an event. Omit minimum and maximum heart rate summaries from standalone events in history and exports. Keep their original measurements. |
| Add a symptom note | Save the mark immediately. Offer an optional symptom choice and free text after capture or later from history. Allow disabling the prompt in Settings. |
| Lose ECG reception | Show the interruption and attempt recovery. Offer an optional local notification after 30 seconds without fresh ECG. Respect notification permission and iOS sound and haptic settings. |

Use the Lock Screen Live Activity and Dynamic Island for the latest available heart rate and **Event**. Suppress stale values and show when the action is unavailable. Distinguish the moment the app accepts a mark from symptom onset. Do not promise continuous visibility, immediate delivery or action without unlocking. Plan for [ActivityKit duration limits](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities) and [system authentication](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities). Keep the in-app action accessible independently.

Give ECG roughly half the main screen and a full-screen landscape view with **Event** still accessible. Offer 5, 10 and 15 second views, a labelled fine grid, a stable voltage scale, and zoom and pan for saved ECG. Preserve peaks and show gaps at their real duration. Allow raw and clearly labelled baseline-filtered views. Keep original samples untouched.

Show fresh sensor heart rate, RR and descriptive RMSSD when usable. Display **N/A** for insufficient or unreliable HRV. Preserve valid zero values. Keep raw RR intervals available and distinguish unavailable values in new exports. The current minimum interval count alone does not establish reliability. Verify quality rules before presenting a value as reliable.

## Reports and file exchange

- Select today, the last 24 hours, 7 days, 30 days, a custom period or specific events. Include both standalone and recorded marks. Merge overlapping windows, keep distinct marks and notes, and count a press found in both data sources once. Show incomplete coverage.
- For selected continuous recordings, find the lowest and highest mean sensor heart rate using **15–60 seconds**, default **30 seconds**. Include one **60-second ECG excerpt** for each eligible extreme. Label the averaging interval and the source period. Use contiguous ECG and valid HR coverage, never bridge a gap. Explain unavailable excerpts. See [ADR 0005](adr/0005-limit-extrema-to-recordings.md).
- Use landscape A4, 25 mm/s and 10 mm/mV at actual print size. Include a calibration mark, grid, timestamps for each row, prominent event markers and the signal processing used. Preserve all 45 seconds, including the final five seconds on a partial row. Never silently clip or rescale the waveform.
- Default to a PDF. Offer a ZIP with only selected additional files. Keep EDF+ status and gap annotations, original ECG in microvolts, HR, RR and event CSVs. Include exact times with the signal data. Offer ISHNE only for verified contiguous sections with separate timing information. Check recipient compatibility before claiming it. Keep DICOM out of this release.
- Let the wearer share through iOS, including email when available. No account, upload service or automatic AI transfer. Generating a report must work offline.

## Privacy and storage

Keep the profile optional and local. Allow name, birth date, sex, medications, known conditions and notes. Show which fields and notes will leave the device before sharing. Offer export without profile details. Dates and free text can still identify a person.

Show sizes for individual clips, whole recordings across file parts, total usage and available space. Warn before space runs out. Automatic deletion of continuous recordings defaults to off, with 7, 14, 30 and 90 day options. Protect active recordings. Preserve manual clips, marks and notes until explicitly deleted. See [ADR 0001](adr/0001-independent-event-capture.md) and [ADR 0002](adr/0002-preserve-marks-across-recordings.md).

Offer [device authentication](https://developer.apple.com/documentation/localauthentication/lapolicy/deviceownerauthentication) for history, profile and every export path, including sharing individual files. Keep acquisition and marking independent of this optional lock. Apply [iOS file protection](https://developer.apple.com/documentation/uikit/encrypting-your-app-s-files) compatible with locked-screen capture, hourly rotation and delayed writes. Request backup exclusion for existing and newly saved personal data. See [ADR 0004](adr/0004-local-records-and-clinician-export.md).

Personal backups are separate from clinician exports. Defer custom password encryption for backups. Keep iOS file protection and the optional app lock. Explain that neither follows a copy shared outside the app.

## ECG display preference

Save a shared default in Settings for live and recorded graphs. Keep a quick switch by the graph for comparison. Offer the original signal, baseline stabilization (the current default) and optional light smoothing. Leave smoothing off by default and label it whenever active. A smoothed preview can reduce short peaks, so keep the original signal one tap away.

Apply the preference only to the screen. It must leave the capture buffer, stored samples, calculations, PDF processing and exported data unchanged. A missing interval must always break the trace.

## Acceptance checks

| Scenario | Evidence required before release |
|---|---|
| Button pressed 8 seconds after ECG starts | Only 8 seconds of history and the available follow-up are displayed. Missing time stays blank. |
| 15-minute recording, button pressed at 14:55 elapsed | Recording ends at 15:00. Event ends at 15:10 if reception continues. |
| Marks 20 seconds apart, recording off | One 65-second report strip with two marks. No minimum or maximum values or extreme excerpts, even though the strip exceeds a minute. The original sensor readings remain available. |
| Switch graph modes on a signal with a narrow peak and a gap | The mode is visible, the original peak is recoverable immediately and the gap remains blank. Check that the saved preference survives relaunch and that measurements and exported waveforms are independent of it. |
| A brief HR spike, a sustained high rate and a signal gap | Selection follows the configured mean. No candidate spans the gap. A report produced from events alone has no recording-wide extremes. |
| Timed cleanup and later export | Manual strips and notes survive removal of continuous data. No deleted extrema, unrelated samples or unselected profile fields appear in a new export. |
| Printed PDF and machine-readable files | Check physical scale at 100%, last partial strip, marks, calibration, counts and missing-data handling in independent readers. |
| Physical iPhone and H10 | Test locked-screen marking, real disconnect and recovery, denied notifications, a late packet across hourly rotation, app lock and day or overnight sessions beyond eight hours. Measure missing samples, time alignment, storage and battery use. |
| Private access and recovery | Cancel authentication and verify no protected content appears. Validate backup exclusion settings and restore on a separate test installation. Reject damaged archives without overwriting existing data. |

Simulator results and synthetic file tests alone do not establish device reliability, clinical accuracy or compatibility with a specific recipient's software.
