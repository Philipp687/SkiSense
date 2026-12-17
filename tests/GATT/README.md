# GATT host checks

Run `tests/GATT/check.sh` from the repository root on Linux. It uses `.build/swift/usr/bin/swiftc` when available, otherwise `swiftc` on PATH. Set `SWIFTC` to select a compiler. Build products are under `.build/gatt-only`.

The harness compiles the production Bluetooth sources against a local Core Bluetooth test double and drives delegate callbacks on the main queue. It covers subscription ordering, calibration revisions and delayed replies, bad ATT responses, and failure and reconnect paths. Retry tests use the production timer and bounded waits. Radio behavior and Apple framework integration require device testing.
