# Test entry points
Run from the root after [setup](WSL_SETUP.md).

```bash
bash tools/check.sh
python3 tools/verify_uf2.py .build/target/zephyr/zephyr.uf2
.venv/bin/python -B -m python.analysis.replay /path/to/export /path/to/new_features.csv
```

The check script builds C with warnings as errors, parses the Apple source, executes Swift transport tests, runs the dual demo through binary recovery, exports, checks known rotations and tests the observable store on Linux. Host.swift replaces only the Combine and CoreBluetooth boundary. Python tests check shared signed bytes, truncation, loss, rollover, frames, filters, FFT, rhythm and temperature fit. The last step runs all four offline filters on the Swift export and prints per-turn descriptors. Synthetic exports use a new temporary directory per test. Copy out the printed directory if needed. No personal data is used.

MATLAB R2024b from the root

```matlab
addpath('matlab/validation')
checkSkiSense()
checkSkiSense('samples.csv')
```

Run the target build separately using [FLASHING.md](FLASHING.md). For updates run all checks again, verify the UF2 and follow [validation](VALIDATION.md). Use a Mac for Xcode tests and visual inspection.

The Linux GATT harness in tests/GATT compiles SkiCentral against a callback test double. Apple APIs and radio timing remain untested. `bash tools/endurance.sh` builds an optimized 75-minute virtual binary streaming test, using about 85 MB of temporary storage. It exercises transport, writing and reload independently of rendering. `python3 tools/verify_uf2.py .build/target/zephyr/zephyr.uf2` checks every magic number, block index, family and payload range. [Optional model checks](docs/dataset.md) require the training dependencies.

The aggregate suite prints a diagnostic for every GATT case. Run `tests/GATT/check.sh` separately to debug asynchronous subscription ordering or calibration refreshes. The portable tests exercise an asymmetric echo sequence that defeated the first midpoint gate, immediate fit invalidation, old calibration reads, pause boundaries, a roll/pitch motion with zero heading rate, local estimation without sync, redacted CSV and timeline gaps.
