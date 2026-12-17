# Data flow
Boot A and B have independent FIFO, processor time, radio connection and boot nonce. Native counts remain unmodified. The phone is the central and the only common time reference. Order of discovery never specifies a side.

|Boundary|Owner and invariant|
|---|---|
|Embedded|IRQ wakes the acquisition thread. A bounded queue separates FIFO reads from radio work. NVS holds side and calibration.|
|Protocol|BLE_PROTOCOL.md and shared fixture define little-endian v1. New incompatible fields require a new version.|
|Acquisition|SkiCentral negotiates the service. SkiTransport validates device epochs, counters and host time fits. DemoLink feeds identical public entry points.|
|Persistence|SkiRecordingWriter appends framed binary batches and context events with checksums. Recording starts before analysis. Partial tails can be recovered to a valid prefix.|
|Motion|SI conversion, per-device mounting, independent integration, nearest time pairing, hysteretic turns, reduced-rate frames.|
|Presentation|SkiStore publishes current state, opens cached analysis and reprocesses raw files on a serial queue. Swift Charts and SceneKit use the same timeline.|
|Offline|Python reads exported CSV plus analysis.json. MATLAB checks an analytic case and CSV import.|

One UUID names the .ski file and its .config, .complete, .summary and .analysis.json sidecars. Keep the set together. The config freezes mount matrices and filter choice. The raw file contains native bytes, receive times, epochs, calibration snapshots, settings events, gap markers and clock fits. Derived cache replacement preserves the raw recording. Playback frames are reduced to about 52 Hz. Live display has a bounded history. Offline replay currently materializes the full derived run.

No geographic position model exists. SceneKit uses a fixed local origin. Future changes can substitute a full affine calibration at SI conversion without changing the count stream.

## Separation of live and paired estimates
SoloTracker uses each board's own extended clock for the live local roll label. Its output never enters turn decisions. MotionPipeline applies both uncertainty budgets before bilateral metrics. Device notifications, delayed calibration callbacks, clock expiry and duplicate packets are exercised by tests/GATT and the portable transport suites. Info and data tag changes force a full calibration refresh. Handled pauses produce explicit gap events. Failed reads retry, and a missing calibration callback causes link recovery after five seconds.
