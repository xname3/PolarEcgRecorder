# Keep event capture independent of continuous recording

Someone wearing the strap all day or overnight may only want to save ECG around symptoms. Requiring a recording to be started in advance would lose the lead-up to unexpected symptoms. Automatically saving every hour would retain data the wearer never chose to keep.

During monitoring, keep the most recent 30 seconds of raw ECG in a rolling buffer. A manual mark saves the available history and targets another 15 seconds of ECG, independently of whether a continuous recording is running. Asking about symptoms must never delay the mark.

This choice still requires live ECG reception during monitoring. With continuous recording off, only ECG inside manual event windows is retained. The remaining samples expire and cannot be exported later for external analysis. See [the scope of heart rate excerpts](0005-limit-extrema-to-recordings.md).

The scheduled end of a timed recording stops only that recording. A mark five seconds before the deadline still captures the next ten seconds beyond it if ECG reception continues. Monitoring stays active. If the wearer marks an event shortly after connecting or the signal cuts out, preserve the available samples and show missing coverage explicitly. Never fill gaps with invented samples.

Manual events and their ECG strips and notes must remain readable after deletion of the continuous recording. A bookmark into the longer recording alone would lose the very evidence the wearer meant to keep. Retain manual events until the wearer deletes them. Automatic deletion of continuous recordings is off by default, with optional retention periods of 7, 14, 30 or 90 days. Show recording sizes, total space used and a low-storage warning so the wearer can make an informed choice.
