# SkiSense calibration

Use a rigid fixture that references the installed sensor or boot frame. Connect to one board, read info and calibration, and subscribe to control notifications. A guided capture uses a control write with response `[3, pose]` and reports `[3, pose, percent, status]`. A status of 1 means complete and 2 means failed. The running percent can return to zero when movement or a sample gap invalidates the window. Keep the fixture still until the terminal notification. Re-read calibration and info after changes. [SkiSense wire contract](BLE_PROTOCOL.md)

| Pose | Fixture orientation |
|---|---|
| 0, 1 | +X up, then −X up |
| 2, 3 | +Y up, then −Y up |
| 4, 5 | +Z up, then −Z up |
| 6 | Independent +X/+Y/+Z diagonal up, with equal positive projections on all three axes |
| 7 | Stationary in any orientation for an explicit gyro bias estimate |

Each pose requires at least 0.75 s to settle, followed by five uninterrupted seconds of qualifying samples. The firmware applies raw magnitude, expected pose, rate and deviation gates, and measures per-axis variance with Welford's algorithm. A rate or acceleration excursion, irregular sample time or sequence gap restarts the window. Each guided command has a 60 s deadline. Disconnecting or disabling control notifications cancels the active capture.

The first five completed accelerometer poses stage temporary means in RAM. The sixth allows the firmware to fit a midpoint bias and a two-point scale for each accelerometer axis. The off-axis residuals must agree with the fixture before the firmware stores the result. A failed six-face fit leaves the earlier poses available for recapture. A reboot clears staged means. A new accepted fit clears the independent validation bit.

For pose 6, use a separate diagonal fixture or independently set the orientation. With `g = 9.80665 m/s²`, the target is `(+g, +g, +g) / √3`. Acceptance requires Euclidean residual ≤0.40 m/s² and magnitude error ≤0.20 m/s². A measured diagonal that fails these checks clears an earlier validation. These are firmware acceptance thresholds for controlled static captures. Bench data is needed to characterize the thresholds and accuracy.

The guided gyro estimate uses the mean stationary rate in rad/s. While streaming, the firmware can seed a missing gyro bias from a sufficiently quiet window. For an existing bias, the automatic correction is one quarter of the observed residual, limited to 0.002 rad/s per axis, and requires a change of at least 0.0005 rad/s on some axis. Accepted automatic updates are stored at least ten minutes apart. A failed automatic write is also rate-limited. Quiet-window inference can confuse sufficiently slow rotation with bias, so use the guided stationary fixture for a reference.

The board stores role and calibrated SI coefficients in internal flash with record validation. Calibration revision advances with persisted changes. The correction is `accelScale * (rawSI - accelBias)` per axis and `gyroSI - gyroBias` for rate. The wire measurement remains the original signed raw sample. Per-board measured counts, estimated coefficients and synthetic host-test inputs have distinct provenance. The validation bit describes the independent static fixture check.

## Mounting each boot

Perform the six faces and diagonal with respect to the IMU package. Once mounted, the board need not follow the boot axes. Use the same rigid location every time. Stand both boots flat on a horizontal surface, heels aligned and toes pointing forward. Select level capture for each. Raise the toes without roll by roughly 25–45° and capture again. Keep the fixture still for at least 0.6 s per position. The app uses a window of 104–120 good samples per device. A moving or degenerate capture cannot advance the wizard. Verify with a third controlled pitch angle and a right tilt, checking both signs. Recalibrate after remounting. The two measured up vectors set a local longitudinal axis. Heading relative to Earth is unobservable. See [the frame model](MATHEMATICAL_MODEL.md).
