# ECG Event Recorder

These terms describe personal ECG recording with a Polar H10. The primary focus is a readable waveform. The wearer can record observations and decide what to share.

The **remembered strap** is the H10 the wearer last selected and successfully received ECG from. The wearer can recognize it by the ID printed on the sensor.

**ECG ready** means the app is receiving fresh ECG samples from the selected strap. Bluetooth connectivity or a current heart rate alone cannot confirm ECG reception.

**Monitoring** means receiving live ECG from the chest strap, including during day or overnight use. While the signal is available, the wearer can mark an event even when no **continuous recording** is running.

A **continuous recording** saves the ECG received throughout a period the wearer chooses. The wearer can stop it manually, choose a preset duration (5, 15, 30 or 60 minutes) or set a custom duration.

A **timed recording** is a **continuous recording** with a planned end time. Its duration includes any time lost to interruptions.

A **symptom** is something the wearer feels, such as the sensation of a skipped heartbeat. It may start before the wearer marks it.

A **manual event** marks a moment the wearer wants to review. Each press of the event button has its own date and time, even when two presses refer to the same **symptom**.

A **symptom note** is an optional description of what the wearer felt at a **manual event**. The wearer can add it later without delaying capture.

An **event strip** shows the ECG surrounding a **manual event**. The target interval runs from 30 seconds before the mark to 15 seconds after it, with the mark visible on the waveform.

An **interruption** begins when live ECG reception stops during **monitoring**. Recovery requires fresh ECG from the same strap.

The **retry interval** is the minimum time between the starts of successive attempts to reconnect the strap.

The **recovery window** is the maximum time the app will try to restore ECG after one **interruption**. It starts when reception stops and covers all attempts for that interruption.

A **recording gap** is a period for which ECG samples are missing. It provides no information about whether a heartbeat occurred.

The **viewing window** is the span of ECG visible on the screen at once (5, 10 or 15 seconds). Changing the view leaves the recorded signal and the duration of an **event strip** unchanged.

The **averaging window** is the interval over which the sensor's heart rate is averaged to find the slowest and fastest periods. It defaults to 30 seconds and can range from 15 to 60 seconds.

A **heart rate excerpt** is one minute of ECG from a **continuous recording** containing the **averaging window** with the lowest or highest mean heart rate. A single extreme reading and a sustained extreme can occur at different times.

**Live minimum and maximum** are temporary heart rate statistics during **monitoring**. Without a **continuous recording**, they do not produce saved **heart rate excerpts**.

A **report** brings together the **manual events** selected individually or by date across recordings and standalone captures. The slowest and fastest **heart rate excerpts** require sufficient data from a selected **continuous recording**.

The **print scale** relates distance on the page to time and voltage. At actual size on landscape A4, one second spans 25 mm horizontally and 1 mV spans 10 mm vertically, with a calibration mark for checking the printout.

**Unavailable HRV** means the available beat intervals are insufficient or unreliable for the variability estimate. It is shown as N/A and is distinct from a measured value of zero.

**Raw ECG** is the original sequence of timestamped voltage samples received from the chest strap, before the app applies any display filters.

A **patient profile** is an optional local record of the wearer's name, date of birth, sex, medications, known health conditions and notes. The wearer chooses which fields to include each time they share a **report**.

A **clinician export** is the **report** together with any signal files the wearer explicitly selects for the recipient. The report alone is the default.

A **personal backup** is a user-created copy for restoring saved data in the app. It serves a different purpose from a **clinician export**, which contains only the selection for a recipient.

**Recording size** is the combined size of the saved ECG, heart rate, RR data and event marks for one recording, including all its hourly parts. Separate event clips have their own sizes.
