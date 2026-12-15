# Retain one minute around each heart rate extreme during monitoring

**Superseded by [ADR 0005](0005-limit-extrema-to-recordings.md).** The following proposal is kept for historical context only.

A 45-second event strip cannot supply a full minute of ECG, and the slowest or fastest period may occur when the wearer feels nothing. Keeping the entire day just to find these two periods would defeat the choice to monitor without continuous recording.

Allow the wearer to switch automatic retention of these excerpts off in Settings. When enabled, retain the slowest and fastest eligible minute of raw ECG for each monitoring session even when continuous recording is off. This extends [independent event capture](0001-independent-event-capture.md) without changing its 30-second lead-in or 15-second follow-up.

Rank periods by mean sensor heart rate over a configurable 15–60 seconds (default 30). A short spike can dominate selection by a single reading. Keep the surrounding ECG excerpt at 60 seconds regardless of the averaging window. Preserve the averaging duration, interval and mean with each saved result so it remains interpretable after a settings change.

Once other samples have expired, the retained excerpts alone cannot establish which periods would have ranked highest or lowest under a different averaging duration.
