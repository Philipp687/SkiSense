# SkiSense v1
All little endian packed. No padding. UUID 79310000-9B72-4C41-82A1-518976AD0100 service. Replace first group with 79310001 data notify, 79310002 info read+notify, 79310003 control write with response+notify (echo), 79310004 calibration read.
Info 20 bytes u8 version=1, side (0 unknown 1 L 2 R), fwMajor, fwMinor, u64 hardware ID, u32 boot random, u16 battery mV (0 missing), u8 calibration bits (1 accel 2 gyro 4 validated), u8 errors (1 sensor 2 FIFO 4 queue 8 flash 16 link 32 calibration). Advertise service. Read info then calibration before subscribing to data. Unassigned may configure only. Persist role via control [1,side]. Control [2,token u8] returns notification [2,token,u32 device us at receipt]. [3,face u8] starts guided capture (+X -X +Y -Y +Z -Z = 0..5, 6 independent diagonal validation, 7 gyro); reply notifications [3,face,percent,status] status 0 running,1 complete,2 failed. Read calibration after changes. Calibration 40 bytes LE IEEE float32x9 accel biases xyz m/s², accel scales xyz, gyro bias xyz rad/s, then u32 revision. Correction scale*(SI-bias). Raw transmitted always.
Data 16+16*n bytes. u8 version=1, side, count 1..10, errors, u32 boot, u32 first sample sequence, i16 latest raw temperature (25+raw/256 °C, -32768 missing), u8 cal bits, u8 reserved zero. Each sample u32 acquisition microseconds modulo 2^32 then i16 ax ay az gx gy gz (0.488 mg/count, 70 mdps/count, g=9.80665). 208 Hz. Consecutive sequences in batch, split on gaps. Max count min(10,floor((ATT_MTU-19)/16)), require MTU>=35. Target 8 samples ~3744 payload bytes/s per board. Reject bad version/side/count/length/reserved, mismatched boot or role. Modulo forward deltas 1..<2^31 only. Reboot resets epoch. Record gaps and disconnects. Re-sync after reconnect, never compare across epochs. Repeated echo midpoint fit phone monotonic seconds = a * extended device seconds + b, track delay, residual, uncertainty separately.
Example data hex in protocol/test_vectors/data.hex. L boot 0x12345678 seq 42 time 1000000 temperature 24°C valid accel+gyro, counts -32768 32767 -1 0 1 -2. Removing last byte or replacing version with 02 invalid.

In both info and data, bits 3–7 of the calibration byte carry the low five bits of the persisted calibration revision. A change invalidates cached SI calibration at that boundary, even with unchanged validity flags. Read the full u32 revision and coefficients. Firmware flushes queued old-revision samples on change. Reconnection always rereads full calibration. The tag is a change detector within one stream, not a globally unique revision. The example uses revision 0. Sequence discontinuities can include deliberate FIFO restart markers, so the gap number is an observed counter difference.

## Optional diagnostic snapshot

Read characteristic `79310005-9B72-4C41-82A1-518976AD0100`. Offset zero freezes a little-endian snapshot for subsequent blob reads on the same connection. The eight-byte header holds u8 version 1, u8 entry size 12, u8 count 0…32, u8 zero and u32 boot ID. Each entry holds u32 device microseconds, u8 type, u8 argument A, u8 argument B, u8 zero and u32 value. Order is oldest to newest. RAM overwrites the oldest entry on overflow.

|Type|A|B|Value|
|---|---|---|---|
|1 boot|side|errors|loaded calibration revision|
|2 link|1 connect, 2 disconnect, 3 failure|HCI reason/status|link epoch|
|3 errors|previous mask|new mask|0|
|4 calibration|validity bits|0|revision|
|5 queue overflow|0|0|rejected samples|
|6 capture|face|status|progress percent|

The app records info, data flags and gap events independently. The optional firmware ring is for bench diagnostics.

## Timing uncertainty

An echo gives a device reading x between central send s and receive r. At reference device time X, project the midpoint by X−x. The radius is (r−s)/2 + 0.0005 |X−x| + 32 µs. Intersect these intervals across up to 32 observations from the last 90 s. Fit a straight line to midpoints within 20 ms of the minimum round-trip time. Require three observations spanning one second. Use the farthest feasible reference endpoint from the fitted prediction as uncertainty. Add |x_sample−X| × (0.0005 + |a−1|) for extrapolation. This assumes a continuous device clock within 500 ppm. The fit expires after 30 s. Conflicting intervals invalidate it and contradictory new observations require fresh alignment. The bound covers the echo model only. FIFO timestamp reconstruction, IMU delay and mounting dynamics require independent validation.
