# SkiSense
Two XIAO nRF52840 Sense boards send timestamped native IMU counts to an iPhone. The phone records both streams locally and estimates relative boot motion. The initial prototype includes an in-process dual-board simulator.

## Try it
On the provisioned WSL checkout, run `bash tools/check.sh`. This compiles the portable Swift path, generates a 30 s run, writes and reloads a binary session, exports it and computes offline features. For another host follow [WSL setup](WSL_SETUP.md). For the app follow [iOS setup](IOS_SETUP.md). Start in simulation, wait 10–30 s and stop to review turns and 3D playback.

## Bring-up
Read [hardware](HARDWARE.md), [build and UF2](FLASHING.md), [calibration](CALIBRATION.md) and [validation](VALIDATION.md) before touching a board. Check board revision and bootloader compatibility. One firmware image serves both sides. Real sessions can be raw-only when calibration, mounting, timing or the initial still pose is missing. Raw logs remain the source of truth.

[Status](DEVELOPMENT_STATUS.md) · [Architecture](ARCHITECTURE.md) · [Wire format](BLE_PROTOCOL.md) · [Model](MATHEMATICAL_MODEL.md) · [Fusion](SENSOR_FUSION.md) · [Tests](TESTING.md) · [Limitations](KNOWN_LIMITATIONS.md) · [Roadmap](ROADMAP.md)

Experimental engineering software. Boot motion cannot establish edge engagement, foot forces, slope or geographical motion. No hardware measurements or on-snow validation are included.
