# iOS integration map

SkiSenseApp injects the observable SkiStore into RootView. Core Bluetooth callbacks and the demo both feed SkiTransport. View code sees a reduced-rate projection. The raw writer gets every transport event during active recording.

|Interface|Meaning|
|---|---|
|demo, filter, redactCSV|Simulation toggle, adaptive or gyro-only estimator, privacy-preserving CSV-only export option|
|scan, disconnect, assign|BLE lifecycle and persisted sensor role by stable hardware ID|
|capture, mount, clearMount|Wire face sequence followed by independent level and raised-toe reference poses|
|start, pause, stop|Begin, toggle recording suspension or finish. Pause writes a boundary for each currently registered device.|
|load, reprocess, export|Open cached or recovered data, recompute using the chosen filter, or prepare files for the system share sheet|
|Instrument|Device identity, side, mV, firmware, observed Hz, missing sequence count, quality, calibration status and current local measurements|
|Frame|Time in seconds from the first observed batch. A synchronized left and right pose. Missing time ranges must remain gaps.|
|Pose|Unit quaternion in wxyz order, roll, pitch and relative heading change in degrees, acceleration magnitude in m/s² and angular rates in °/s|
|Turn|Detected boundaries and apex in seconds, peak mean roll magnitude, timing difference, motion descriptors and heuristic class|
|RunSummary|Session UUID, date, synthetic provenance, observed duration, count, peak and gap events|

The Swift tests cover the portable model and timeline. On iOS verify navigation, rendering, accessibility and sharing before accepting the UI. See [transport API](../ios/Bluetooth/API.md) and [setup](../IOS_SETUP.md).
