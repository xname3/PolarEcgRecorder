# ECG reports and signal exchange

Use **Create report** in Recordings for a period or individual presses. Opening the composer from a recording initially selects all its hourly parts. A standalone clip selects only its events. Everything is prepared locally. Sharing uses the iOS share sheet.

Use **Export originals** in Recordings to select whole files across recordings and hourly parts. The choices are ECG_RAW, HR_BPM, HRV_RR and EVENT_Marks. The name includes Event or Continuous, the UTC recording start (Z) and part number where applicable. These are exact file copies, including flags and all marks. One file shares directly. A multi-file selection creates a ZIP of only the selected CSVs.

## Selection and privacy

- Choose today, the last 24 hours, 7 days, 30 days or an inclusive range of local calendar dates. Event selection uses the instant of each press. The surrounding ECG may cross the selected date boundary. Continuous excerpts use only the selected period.
- A press has one Unix millisecond timestamp in both ledgers. Merge overlapping windows, keep distinct presses and count each press once. Two presses 20 seconds apart produce a single 65-second strip. A press can also appear on a heart rate excerpt at the same time.
- Only complete ledger rows identify presses. The event flags on individual samples remain in the original files. After an interrupted write the period picker and report reader use the same complete ECG rows, ignoring an unfinished final row.
- The report defaults to a PDF with no profile fields or symptom notes. Each chosen field and note is visible before sharing. Profile details appear only in the PDF. A separate opt-in adds selected notes, including free text, to Event-Context JSON. No other analysis file carries notes or profile fields. Dates, times and free text can still identify a person.
- Selecting additional formats creates a ZIP of the PDF and files for its numbered sections. An event selection never attaches its entire source recording. To share a whole original file, use the separate source-file action in history. A ZIP has no password. Copies outside the app are outside its lock.

## Reading the waveform

Print the landscape A4 PDF at **100% actual size**. At 25 mm/s and 10 mm/mV a complete 10-second row measures 250 mm. Small grid squares measure 1 mm. The calibration pulse at left measures 5 mm wide and 10 mm high. A standard 45-second event ends with a five-second row. The line and number in orange identify the press. The summary gives the exact local date, time and UTC offset. Each row has its own start time.

RAW is the default. The alternative stabilized trace uses a bidirectional high-pass filter with a compensated 0.67 Hz cutoff, independent of screen settings. Select both to print matching pages for comparison. Four seconds of available context on either side are used for processing only. Edges are reflected inside each uninterrupted run. Runs shorter than 130 samples stay unfiltered. Each strip uses a fixed ±1.3 mV range. A warning and orange edge dots flag clipping. A separate full-range overview of the affected trace shows the excursion at its own scale. Missing and flagged samples interrupt the line and reset the filter. An interval longer than 12 ms interrupts the nominal 130 Hz sequence. The status flags do not identify all motion artifacts. The app supplies no rhythm interpretation.

Each event has a focus view from ten seconds before to five seconds after the press. The quality strip marks low quality in red, reduced quality in orange and unknown quality in gray. These grades are heuristic. If included in the selected note, the estimated symptom time appears separately in blue. It never replaces the actual press. Optional five-second details use **50 mm/s** and **10 mm/mV**. Their 200 ms calibration pulse is 10 mm wide. The optional RR chart uses interval order on the horizontal axis because packet times are not beat times.

When creating a report from a recording, choose **My measurement** to include the active A/B measurement up to 60 seconds long. The report verifies both points against the stored RAW samples and prints their times, voltages and differences. A measurement outside the existing continuous excerpts adds a strip with up to two seconds of context on each side inside the selected recording.

For each selected continuous recording the app looks for the lowest and highest arithmetic mean of sensor heart rate readings over 15–60 seconds, default 30. The window moves at millisecond precision, including a reading at the start and excluding one at the end. The earliest equal mean wins. Each result gets a 60-second ECG excerpt containing the averaging interval. Identical excerpts print once with both labels.

Loss of contact, a zero rate, a gap over two seconds between heart rate readings or a break in ECG coverage splits a run. At most one second of phase difference is allowed at either end of the heart rate data. A recording without an eligible minute gets an explanation. Standalone events never contribute to these summaries.

An exact minute may start and end between ECG samples. The nearest sample inside the interval must be within 8 ms of each edge. This allowance never extends an excerpt beyond the selected period or across a known gap or flagged sample. The report keeps the recorded timestamps and voltages without adding samples.

## Files in the archive

Names start with the numbered section, the reason (Event, Measurement, HR-Min, HR-Max or HR-Min-Max) and the UTC start of the strip, shown as `…` below. The PDF name gives the trace mode and first start time. CSV timestamps are Unix milliseconds. Time ranges include the first instant and exclude the end.

| File | Contents |
|---|---|
| `ECG_Report_RAW_….pdf` | Selected events, optional notes and profile fields, eligible continuous excerpts |
| `…_Event-Marks.csv` | Selected button times and offsets in milliseconds from the requested section start |
| `…_ECG-RAW.csv` | Original signed integer microvolts, exact sample times and flag per sample |
| `…_HR-BPM.csv` | Sensor heart rate readings in bpm and contact status |
| `…_HRV-RR.csv` | Contact status, RMSSD and successive RR intervals in milliseconds. Blank RMSSD means unavailable. Zero is a measured value. |
| `…_Sample-Times.csv` | Original sample timestamps when the ZIP omits the raw CSV option |
| `…_EDF-Plus.edf` | Optional EDF+ waveform with status and timed annotations |
| `…_ISHNE-130Hz.ecg` | Optional ISHNE waveform for verified complete sections |
| `…_Event-Context.json` | Separately enabled selected notes, press times and optional estimated symptom times |
| `…_Metadata.json` | Experimental analysis version, units, nominal rate, time reference and section bounds |
| `…_Signal-Quality.csv` | Estimated signal quality with a reason per window. Long empty runs are combined. |
| `…_ECG-Peaks.csv` | Detected deflections with RAW voltage, local quality and usable interval from the preceding peak |
| `…_Interval-Candidates.csv` | Experimental intervals for review, local median and any matched RR value |
| `…_RR-Alignment.csv` | RR durations, packet receipt, zero-based order in packet, estimated end time, optional ECG match and signed difference |

ECG timing follows the sensor clock anchored to the phone when the first packet arrives. HR and RR timestamps reflect receipt by the app. Multiple HR or RR updates can share the same millisecond. Keep the order of those rows when importing. If both a recording and an event clip contain the same updates, the report uses the recording's copy.

Both original and report HR and RR files include `sensor_contact`. The strap may report contact (`detected`), loss of contact (`lost`) or provide no status (`unknown`). When contact is lost or the reported rate is zero, the app preserves the original bpm and RR intervals, leaves RMSSD blank and excludes the reading from heart rate statistics. A missing contact indication alone does not disqualify a reading.

### Optional analysis

Enabling the experimental analysis files computes them for each exported strip, independently of the history setting. The app works offline. Inspect candidates against the original ECG. A missed peak, changing waveform or motion can generate misleading intervals.

RR alignment retains every selected packet's receipt time. The estimated end of an interval subtracts all later RR durations in the same packet from receipt. This does not correct for transport delay. The estimate can be absent, for example after reported contact loss. A match needs one unique ordered candidate in the four seconds up to the estimate, with a central difference of at most 100 ms and at least three neighboring intervals agreeing within 32 ms each. Ambiguous matches remain blank. A match is still an estimate. The signed difference is the ECG separation minus the RR duration in milliseconds.

### EDF+

The [EDF+](https://www.edfplus.info/specs/edfplus.html) writer uses EDF+C, 130 samples per data record and two synchronized signals. The duration defaults to one second. With at least 130 regular 7–8 ms intervals, an accumulated timing difference over 1.01 ms and drift within 1% of nominal, the duration uses the measured cadence rounded to six decimal places. Gaps do not contribute to the estimate. The ECG is unfiltered. Voltages within signed 16-bit range retain their exact microvolt values. Wider ranges use explicit physical calibration and a quantization error of at most half a step. Each file describes this step in its annotations.

**Exclude status 0 and 2 from viewing and analysis.** Only status 1 represents available, unflagged data. Status 0 covers missing samples and padding, including unavailable history or follow-up. Status 2 marks flagged samples. Both use zero placeholders and timed BAD ECG annotations. A reader that ignores status may show a misleading flat line.

Samples use the nearest slot on the fitted grid, with at most half a sample period of timing error. The writer rejects extra holes within a continuous run and refuses to bridge gaps. There is no interpolation. The exporter rejects collisions, dates outside 1985–2084 and spans of 24 hours or more. Fractional seconds and presses are represented in annotations. The accompanying CSV preserves original timing. The header uses unknown patient fields.

### ISHNE Holter

The [ISHNE format](https://www.amps-llc.com/uploads/2017-12-11/the_ishne_format.pdf) stores continuous samples and a whole-second start time. The writer emits one generic bipolar channel at 130 Hz with 1 µV per signed 16-bit value. It writes a CRC-CCITT for the header and checks range, flags and timing. The pacemaker field uses −9 for unavailable information. Verify how the target software interprets this unspecified value. The format encodes an integer frequency. The app preserves every signed voltage in order at nominal 130 Hz. The header comment gives the fitted duration of 130 samples. Viewer timing may drift relative to the actual sensor. Use the accompanying CSV for exact times and presses. Each section must have complete coverage, regular 7–8 ms intervals and an unambiguous fitted sample order.

When an optional binary format cannot represent a section, the app requests confirmation before sharing the remaining files. The archive lists the omissions in Omitted-files.txt. Cancellation and file system errors abort the operation.

If a recording has ECG but no selected marks or eligible one-minute excerpts, the PDF still contains a summary. When attachments are requested, the app offers a ZIP containing that PDF and Omitted-files.txt. Use **Export originals** to share complete source files separately.

## Reproducing the synthetic checks

Run the app tests, including `ExportTests`, on a simulator. Export attachments to a new directory and use `manifest.json` to match their generated names. The validators below are specific to synthetic fixtures. Use a disposable environment for the external readers.

```sh
xcrun xcresulttool export attachments --path "$RESULT" --output-path "$ATTACHMENTS"
python3 -m venv "$VENV"
"$VENV/bin/python" -m pip install pyedflib==0.1.42 numpy
"$VENV/bin/python" scripts/validate_edf.py "$EDF_FIXTURE"
"$VENV/bin/python" scripts/validate_report.py "$ZIP_FIXTURE"
python3 scripts/validate_review.py "$REVIEW_FIXTURE"
```

- `polar-validation.edf` exercises missing, flagged and padded samples, a fractional start, repeated presses and wide-range quantization. The validator uses EDFlib's raw start-time field in 100 ns units because the pyEDFlib 0.1.42 datetime helper can mis-scale subseconds.
- `polar-selected.zip` starts with a 65-second source and two presses. Only one 45-second event is selected. Verify the archive contents, 5,850 original voltages and times, one press, original HR and RR values during contact loss, missing versus zero RMSSD, EDF+ calibration and ISHNE header, waveform and CRC.
- `review-fixture.zip` contains one synthetic event, a motion excursion, a 1,600 ms separation and a delayed RR packet. Check every RAW sample, the separate press and estimate, the scoped note and the three RR time fields. Inspect the corresponding `review-fixture.pdf` for annotations, separate overviews, A/B readings and scales.
- `polar-curated-report.pdf` exercises manual events, averaging intervals and both extrema. Inspect timestamps, the orange markers and final partial rows. Verify calibration on physical paper before relying on its print dimensions.

Independent checks used pyEDFlib 0.1.42 for EDF+ and ishneholterlib 2020.5.29 for the synthetic ISHNE waveform. The latter needed a compatible NumPy byte-string type and explicit header bytes for its checksum routine. These checks cover sample encoding and timing in the fixtures. Physical H10 acquisition, print scaling on a specific printer, clinical accuracy and compatibility with a recipient's software require separate verification.
