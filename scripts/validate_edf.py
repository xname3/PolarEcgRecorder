"""Independent readback of the synthetic EDF fixture from ExportTests.

Install pyedflib in a temporary venv, export xcresult attachments, then run:
    python scripts/validate_edf.py /path/to/polar-validation.edf
This fixture contains no real patient data. This is not a general EDF validator.
"""
import sys
from datetime import datetime

import numpy as np
import pyedflib


def validate(path: str) -> None:
    with pyedflib.EdfReader(path) as reader:
        assert reader.signals_in_file == 2
        assert reader.getSignalLabels() == ["ECG", "Sample status"]
        assert list(reader.getSampleFrequencies()) == [130, 130]
        assert list(reader.getNSamples()) == [390, 390]
        assert reader.getPhysicalDimension(0) == "uV"
        # EDFlib stores subseconds in 100 ns ticks. pyEDFlib 0.1.42's
        # datetime helper divides by 100 instead of 10; check the raw reader
        # field independently so that helper bug cannot mask a file error.
        assert reader.getStartdatetime().replace(microsecond=0) == datetime(2027, 1, 15, 8, 0, 0)
        assert reader.starttime_subsecond == 1_230_000
        if reader.getStartdatetime().microsecond != 123000:
            print("Reader note: getStartdatetime() mis-scales subseconds; EDFlib's raw starttime_subsecond is correct (0.123 s).")
        ecg = reader.readSignal(0)
        status = reader.readSignal(1)
        expected_status = np.zeros(390)
        indices = np.array([i for i in range(300) if not 90 <= i < 170])
        expected_status[indices] = 1
        expected_status[200] = 2
        np.testing.assert_array_equal(status, expected_status)
        valid = indices[indices != 200]
        expected_voltage = valid * 2000 - 250_000
        step = (reader.getPhysicalMaximum(0) - reader.getPhysicalMinimum(0)) / 65535
        error = np.max(np.abs(ecg[valid] - expected_voltage))
        assert error <= step / 2 + 1e-6, (error, step)
        onsets, durations, labels = reader.readAnnotations()
        marks = sorted(t for t, label in zip(onsets, labels) if label == "User button press")
        np.testing.assert_allclose(marks, [1, 1, 2.333], atol=1e-7, rtol=0)
        bad = [(t, d, label) for t, d, label in zip(onsets, durations, labels) if label.startswith("BAD ECG")]
        assert len(bad) == 3, bad
        np.testing.assert_allclose([bad[0][0], bad[0][1]], [90 / 130, 80 / 130], atol=1e-7)
        np.testing.assert_allclose([bad[1][0], bad[1][1]], [200 / 130, 1 / 130], atol=1e-7)
        np.testing.assert_allclose([bad[2][0], bad[2][1]], [300 / 130, 90 / 130], atol=1e-7)
        print(f"PASS: EDF+ read by pyEDFlib {pyedflib.__version__}; 130 Hz, fractional start, 3 exact marks, gap/flag/padding masks.")
        print(f"Amplitude maximum error {error:.6f} uV <= half quantization step {step / 2:.6f} uV.")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python scripts/validate_edf.py <synthetic polar-validation.edf fixture>")
    validate(sys.argv[1])
