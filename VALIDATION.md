# Evidence and acceptance protocol

## Synthetic results

Pinned Python dependencies, 208 Hz and right sensor, deterministic seed 7. Each 12 s run starts level. The simulated sensor bias, scale, temperature relationship and mounting transform are known to the correction step. Roll RMSE in degrees is computed with wrapped signed residuals against simulation truth. No real records have been evaluated.

|Run|Gyro|Adaptive|VQF 6D|Error-state|
|---|---:|---:|---:|---:|
|Stationary|0.0111|0.0275|0.0134|0.0146|
|Known roll and pitch, no centripetal term|0.0766|0.1536|0.0790|0.0647|
|Short, 2.2 s alternation cycle|0.1358|0.4674|0.7639|2.2479|
|Asymmetric long, 5.8 s cycle|0.0407|0.5874|3.0968|1.5249|

The Swift demo emitted 1,459 paired display frames with 13 complete excursions in 30 s. All 13 directions and apex times matched the analytic sequence within 0.2 s. Left roll RMSE was 0.808°. Maximum timestamp skew was 0.00138 ms over 5,928 paired mappings with idealized symmetric echoes. Replay reproduced stored left roll within 1e-8°. A separate binary endurance test kept 1,872,000 raw samples in 82,582,892 bytes with two rolling timer crossings per device in 75 simulated minutes. 1,871,480 samples had a valid clock fit. This test excludes UI and radio costs.

Held-out event checks used independent 45 and −36 ppm clocks, 900 echoes 2 s apart, and a 0.3 ms baseline delay plus uniform per-leg jitter. Each of the 898 events after startup occurred between sync exchanges. The last column is coverage of the uncertainty gate. The distribution includes rejected events.

|Jitter range|Median skew ms|P95 ms|Worst ms|Admitted|
|---|---:|---:|---:|---:|
|0–1.5 ms|0.103|0.289|0.452|875/898|
|0–15 ms|1.114|2.987|5.330|0/898|

The high-jitter case demonstrates complete loss of paired coverage despite apparently small median skew. Do not loosen the gate to obtain more turns. Validate the oscillator assumption and transport timing on real boards. Independent sensor-local motion remains useful.

## Bench and field gates

1. Confirm both Sense revisions, bootloader layout, IMU ID, FIFO timestamp bytes, gyro and acceleration signs, observed ODR, clipping and temperature. Cross-check battery readings during USB and LiPo operation. Check current idle and streaming. Measure flash write rate and watchdog recovery under injected I²C stalls.
2. Run six-face calibration plus the independent diagonal and reserved inclinations. Log raw means, scale, variance, bias, temperature and failures. Mount both boards rigidly with different rotations. Use a known level and controlled toe-up motion. Hold out inclinations and report static and dynamic RMSE, signed bias, p95, maxima, lag and valid coverage per boot. Targets are <1° static and <3° dynamic. No absolute heading test is justified.
3. Record common sharp rotation events on the rigid pair, excluding those events from synchronization. Estimate relative lag by cross-correlation with sub-sample interpolation. Report absolute p50, p95, worst, missingness and retained coverage against the <5 ms target. Repeat near rollover, on device reset, during screen lock and RF interference. At 150°/s, 5 ms contributes 0.75°.
4. Force a disconnect mid-turn. Require a gap, healthy-side continuity and abstention until realigned. Reverse reconnect order, check IDs, interrupt the app, fill storage in a controlled test, reopen the last recording, verify exported counts and byte checksums. Test an all-day run for memory, thermal load, battery and display cadence.
5. Freeze thresholds and validate on held-out participants and sessions with independently annotated turn transitions. Match events one-to-one within ±0.2 s. Report precision, recall, confusion matrix, timing residuals, missed transitions, false positives, excluded time and confidence intervals. Check short turns, long traverses, stationary stops, skating and mixed technique. Video is optional external evaluation material only.
