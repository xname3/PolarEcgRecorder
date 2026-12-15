# Derive saved heart rate excerpts only from continuous recordings

This decision replaces [ADR 0003](0003-retain-heart-rate-excerpts.md).

When the wearer leaves recording off, they expect only deliberate event captures to survive. Retaining two automatic ECG excerpts would save signal outside those windows. Show live minimum and maximum values transiently and discard them with the monitoring session. Keep the original sensor readings for a standalone event, without attaching minimum or maximum values to the event or including those summaries in its report.

For continuous recordings, including timed ones, compute the lowest and highest mean heart rates using a 15–60 second averaging window, default 30 seconds. Each eligible excerpt spans 60 seconds of the saved ECG. Keep the results tied to their source recording. When that recording is deleted, remove its derived results while preserving the separately saved manual events.

An events-only report cannot establish the slowest or fastest period of an unrecorded day. Even a merged event longer than one minute remains an event and does not qualify as a continuous recording.
