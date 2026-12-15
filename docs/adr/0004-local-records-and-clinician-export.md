# Keep records local and share only what the wearer selects

The wearer must be able to monitor, record, review and prepare a report offline. The first release has no account, upload service or automatic transfer to an AI provider. External analysis starts with a deliberate export. Without a server copy, the app cannot recover a lost recording from a remote account.

Request exclusion of recordings, notes and profile data from system backups, including existing data. Explain the risk of losing data with a device and allow a deliberate personal backup. Keep personal backup and report sharing separate so that sending a report never includes the entire archive. Apple describes [backup exclusion](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup) as guidance to the system, so avoid guarantees about past or future backups.

Offer an optional app lock for history, the profile and all export paths. Live capture and marking an event must keep working without an extra app prompt. The system can still require device authentication. The lock controls access in the app. Files already shared are outside its scope.

Keep the optional patient profile on the device. Offer a report without profile details and let the wearer select individual fields for each export. A report without a name can still reveal identity through notes, dates or other details.

Default to a PDF. When the wearer requests additional data, package the report and selected EDF+ or original CSV files in a ZIP. Keep the report, ECG, heart rate, RR samples and event times traceable to the same selection. Sharing a single event must not silently disclose a whole day of ECG.

An optional ISHNE Holter export is conditional on preserving signal calibration and accounting for timing and gaps. The [ISHNE waveform specification](https://www.amps-llc.com/uploads/2017-12-11/the_ishne_format.pdf) describes continuous samples and start times to the second. Preserve original timestamps and marks separately. Never join disjoint periods as if they were continuous. A file that opens in a reader still requires verification in the recipient's software.
