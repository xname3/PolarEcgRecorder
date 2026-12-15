"""Independent readback for ExportTests' synthetic polar-selected.zip only."""

import binascii
import csv
import io
import struct
import sys
import tempfile
import zipfile
from pathlib import Path

import numpy as np
import pyedflib


def validate(path: Path) -> None:
    start = 1_800_000_000_000
    with zipfile.ZipFile(path) as archive:
        assert archive.testzip() is None
        date = "2027-01-15_08-00-00.000Z"
        report = f"ECG_Report_RAW_{date}.pdf"
        prefix = f"ECG-001_Event_{date}"
        expected = {report, *(prefix + suffix for suffix in (
            "_ECG-RAW.csv", "_HR-BPM.csv", "_HRV-RR.csv", "_Event-Marks.csv",
            "_EDF-Plus.edf", "_ISHNE-130Hz.ecg"))}
        assert sorted(archive.namelist()) == sorted(expected)
        assert archive.read(report).startswith(b"%PDF-")

        def records(name: str):
            data = archive.read(f"{prefix}_{name}.csv").decode("utf8")
            return list(csv.DictReader(io.StringIO(data)))

        # The source contains 65 seconds and two presses. Only the first window
        # and its mark may leave the device in this test.
        ecg = records("ECG-RAW")
        assert len(ecg) == 5_850
        for index, row in enumerate(ecg):
            assert int(row["timestamp_unix_ms"]) == start + index * 1000 // 130
            assert int(row["microvolts"]) == index
            assert row["flagged"] == "0"
        assert records("Event-Marks") == [{"timestamp_unix_ms": str(start + 30_000),
                                       "offset_from_section_ms": "30000"}]
        hr = records("HR-BPM")
        assert len(hr) == 45
        assert all(int(r["timestamp_unix_ms"]) == start + i * 1000 and r["bpm"] == "65"
                   for i, r in enumerate(hr))
        rr = records("HRV-RR")
        assert len(rr) == 2 and rr[0]["rmssd_ms"] == "" and float(rr[1]["rmssd_ms"]) == 0
        assert [r["rr_intervals_ms"] for r in rr] == ["800;810", "810;810"]
        assert [r["sensor_contact"] for r in rr] == ["lost", "detected"]
        assert [r["sensor_contact"] for r in hr] == ["detected", "lost"] + ["detected"] * 43

        with tempfile.TemporaryDirectory() as directory:
            edf = Path(directory) / "fixture.edf"
            edf.write_bytes(archive.read(prefix + "_EDF-Plus.edf"))
            with pyedflib.EdfReader(str(edf)) as reader:
                assert list(reader.getSampleFrequencies()) == [130, 130]
                np.testing.assert_array_equal(reader.readSignal(0), np.arange(len(ecg)))
                np.testing.assert_array_equal(reader.readSignal(1), np.ones(len(ecg)))
                onsets, _, labels = reader.readAnnotations()
                assert list(onsets[labels == "User button press"]) == [30.0]

            raw = archive.read(prefix + "_ISHNE-130Hz.ecg")
            assert raw[:8] == b"ISHNE1.0"
            assert struct.unpack_from("<H", raw, 8)[0] == binascii.crc_hqx(raw[10:522], 0xffff)
            assert struct.unpack_from("<4i", raw, 10) == (0, len(ecg), 522, 522)
            assert struct.unpack_from("<hh", raw, 156) == (1, 1)
            assert struct.unpack_from("<h", raw, 206)[0] == 1000
            assert struct.unpack_from("<h", raw, 272)[0] == 130
            np.testing.assert_array_equal(np.frombuffer(raw, dtype="<i2", offset=522), np.arange(len(ecg)))

    print("PASS  ZIP contents, CSV timing, event selection, HR and RR, EDF+ and ISHNE calibration and samples.")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python scripts/validate_report.py <synthetic polar-selected.zip fixture>")
    validate(Path(sys.argv[1]))
