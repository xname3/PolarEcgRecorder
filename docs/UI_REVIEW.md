# UI and measurement interpretation

## Monitoring and recording

The dashboard separates reception, continuous recording and event capture. A fresh ECG enables the event button even when continuous recording is off. A mark saves the available 30 seconds before the press and targets another 15 seconds. The button stays visible below scrolling content and in the expanded ECG view. A subsequent press records another time and extends the capture window.

The recording menu offers continuous capture until stopped, 5, 15, 30 and 60 minute presets, and a custom whole number of minutes from 1 through 525,600. The dashboard shows elapsed or remaining time. Stopping a continuous recording leaves an active event clip running.

The [graph controls](ECG_GRAPH_REVIEW.md) use live preferences as initial values for continuous recordings. Event clips start with a 15-second view around the first press. The wearer can select 1, 2, 5, 10 or 15 seconds, a fixed or automatic voltage range and raw, stabilized or lightly smoothed display. Rotation is supported in the expanded layout. Stored samples remain independent of preview settings.

The Lock Screen Live Activity and Dynamic Island show the latest available heart rate and provide a mark action where the layout supports it. A stale activity suppresses the number and disables the action. The manager checks ECG freshness again when handling the press. iOS controls delivery, authentication, visibility and the activity lifetime. The in-app action works independently.

## Measurements

- Heart rate and RR intervals come from the strap. The dashboard shows a dash when the strap reports contact loss, sends a zero rate or stops updating. A strap without contact reporting can still supply readings. Contact loss clears the RR window. Original readings remain available in CSV with the contact status. RR intervals expire independently. An unknown battery level and a measured 0% have separate displays.
- Arrows show temporary minimum and maximum live pulse readings. These differ from the lowest and highest sustained averages in a report. A standalone event clip has no saved extrema summary. No training-zone settings or zone classification are needed.
- The dashboard reports RMSSD in milliseconds as a descriptive estimate. It accumulates whole RR intervals backward until they span at least 30 seconds, up to 100 intervals. A value outside 300–2000 ms or a change greater than 20% of the preceding interval withholds the entire estimate. The app preserves the original intervals without interpolation. Equal usable intervals produce zero. Missing or excluded estimates display as **N/A** with the reason. Low ECG quality clears the rolling RR window. A fresh window must accumulate before RMSSD is available again.
- The RR checks are conservative display heuristics. The [hrv-analysis preprocessing reference](https://aura-healthcare.github.io/hrv-analysis/hrvanalysis.html) documents comparable configurable checks. [Research on artifacts and RMSSD](https://pmc.ncbi.nlm.nih.gov/articles/PMC9157524/) explains why a single artifact can materially change a short-term estimate. These sources do not validate this application's cutoffs or establish accuracy during movement. The screen offers no recovery score, rhythm classification or reassurance about normal heart function.

## History, preferences and accessibility

History separates manual clips and continuous recordings. A mark row provides a jump to the corresponding waveform and a separate note editor. An optional local profile and selected symptom notes can accompany a report. An optional device authentication gate protects history, profile and export workflows without blocking acquisition.

Settings include system, Slovak and English language choices plus automatic, light and dark appearance. The app and widget use the same translations. Large text stacks the dashboard summary and reduces secondary copy near the event action. Numeric readings and the contact indicator complement color and icons.

## Verification limits

Unit tests exercise the RR eligibility rules, zero values, expired HR and RR, contact loss and display geometry. UI tests cover navigation, appearance, language and the pinned event action at large text sizes. Screenshot fixtures use synthetic samples, including an expanded landscape frame and a recorded trace with gaps. They exercise layout without a Bluetooth connection. Physical screen rotation, VoiceOver interaction, long-term background use and Live Activity delivery still require testing on an iPhone with a Polar H10.
