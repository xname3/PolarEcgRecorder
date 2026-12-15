"""Independent readback for the synthetic ECGReviewTests review-fixture.zip."""

import csv
import io
import json
import math
import sys
import zipfile
from pathlib import Path


def validate(path: Path) -> None:
    start = 1_800_000_000_000
    with zipfile.ZipFile(path) as archive:
        assert archive.testzip() is None
        prefix = "ECG-001_Event_2027-01-15_08-00-00.000Z_"

        def rows(name: str):
            data = archive.read(prefix + name + ".csv").decode("utf8")
            return list(csv.DictReader(io.StringIO(data)))

        metadata = json.loads(archive.read(prefix + "Metadata.json"))
        assert metadata["start"] == start and metadata["end"] == start + 45_000
        assert metadata["nominalHz"] == 130 and metadata["experimental"]
        assert rows("Event-Marks") == [
            {"timestamp_unix_ms": str(start + 30_000), "offset_from_section_ms": "30000"}
        ]
        context, = json.loads(archive.read(prefix + "Event-Context.json"))
        assert context["pressUnixMs"] == start + 30_000
        assert context["estimatedSymptomUnixMs"] == start + 25_000
        assert context["note"]["text"] == "ChosenNote"
        assert not any(b"ExcludedNote" in archive.read(f) for f in archive.namelist())

        # Regenerate the input, including a large motion excursion and a skipped pulse.
        ecg = rows("ECG-RAW")
        assert len(ecg) == metadata["samples"] == 5850
        for i, sample in enumerate(ecg):
            cycle, phase = divmod(i, 104)
            voltage = int(math.sin(i / 5) * 55)
            if cycle != 31 and phase == 25:
                voltage = 600
            if cycle != 31 and phase == 28:
                voltage = -780 if cycle % 2 else -530
            if i == 1800:
                voltage = -19_000
            assert int(sample["timestamp_unix_ms"]) == start + i * 1000 // 130
            assert int(sample["microvolts"]) == voltage and sample["flagged"] == "0"

        quality = rows("Signal-Quality")
        assert len(quality) == 45
        assert quality[13]["quality"] == "low" and quality[13]["reason"] == "amplitude"
        candidate, = rows("Interval-Candidates")
        assert candidate["duration_ms"] == candidate["matched_rr_ms"] == "1600"
        assert candidate["local_median_ms"] == "800" and candidate["type"] == "long"
        peak, = (r for r in rows("ECG-Peaks") if r["interval_ms"] == "1600")
        assert peak["timestamp_unix_ms"] == candidate["end_unix_ms"]
        packet, = (r for r in rows("HRV-RR") if r["rr_intervals_ms"] == "1600;800")
        aligned, = (r for r in rows("RR-Alignment") if r["rr_ms"] == "1600")
        assert aligned["packet_unix_ms"] == packet["timestamp_unix_ms"] == str(start + 27_000)
        assert int(aligned["estimated_end_unix_ms"]) == start + 26_200
        assert aligned["matched_ecg_unix_ms"] == peak["timestamp_unix_ms"] == str(start + 25_792)
        assert aligned["difference_ms"] == "0"


if __name__ == "__main__":
    validate(Path(sys.argv[1]))
