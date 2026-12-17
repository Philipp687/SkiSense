# Labelled dataset
Copy protocol/specification/annotations.csv. One row per annotation. Use pseudonymous participant and session IDs. Mark synthetic data separately. Match at least two visible common events and fit session_time_s = clock_offset_s + video_time_s × (1 + drift_ppm × 1e-6). Log synchronization residual and exclude ambiguous windows. Use turn numbers from analysis.json and the same time origin. No video or external reference is consumed by the running app.

Style labels may be carved, skidded, mixed, straight, stationary or uncertain. Length is short, long or unavailable. Record independent annotator IDs and disagreement. Reserve disjoint participants and runs for training, validation and final test. Join the numerical table from python.analysis.replay on session and turn. Exclude labels, IDs, synthetic fixtures and video timing from model inputs. Fit transforms only on training groups. Compare random forest, gradient-boosted trees and XGBoost using per-class recall, macro F1, confusion matrices and abstention coverage. Do not deploy before out-of-sample validation.

## Optional offline baseline experiment

Use the full export with identifiers and analysis metadata. Redacted CSV alone cannot resolve mounts. Generate one feature file per session with the replay command in TESTING.md. Use a single agreed label per turn. Record participant, session and video IDs in exactly one of train, validation or test. The script checks IDs, splits, finite values, event ordering and a provisional 50 ms video alignment tolerance. Only adjudicated carved, skidded and mixed turns enter this experiment. Exclude synthetic and non-turn windows before creating the input manifest. Replace example paths with your own local files.

```bash
.venv/bin/python -m pip install -r python/requirements-training.txt
.venv/bin/python -m python.testing.training
.venv/bin/python -m python.analysis.training annotations.csv features/*.csv
```

All three candidates use a fixed seed. Selection uses validation macro F1 and a single held-out confusion matrix for the selected candidate. The smoke test feeds artificial feature values solely to test code paths. No field data, model weights, validated scores or deployable classifiers are included. NumPy, SciPy and scikit-learn use BSD terms. VQF is MIT and XGBoost is Apache-2.0. These optional Python packages are not linked into firmware or iOS.

Each replay feature row includes source and the detected start, apex and end in session seconds. The exporter checks session ID, source and CSV epochs against metadata.json. The training join rejects non-measured rows and requires the three annotated event times to match the extracted turn within 200 ms each. This is a provisional quality gate. Track exclusions separately to detect selection bias. The synthetic training smoke exercises the measured-input schema with invented temporary fixtures only.
