#!/usr/bin/env bash
set -euo pipefail
mkdir -p .build
export PATH="$PWD/.build/swift/usr/bin:$PWD/.venv/bin:$PATH"
cc -std=c11 -O2 -Wall -Wextra -Wpedantic -Werror -Ifirmware/calibration -Ifirmware/drivers -Ifirmware/bluetooth firmware/tests/host.c firmware/calibration/calibration.c firmware/bluetooth/wire.c -lm -o .build/host
.build/host protocol/test_vectors/data.hex
swiftc -frontend -parse ios/{Bluetooth,DesignSystem,Analytics,Features,SensorFusion,SkiSense,Storage}/*.swift
swiftc -D TRANSPORT_HOST_TESTS ios/Bluetooth/*.swift ios/Storage/*.swift ios/Tests/TransportHostTests.swift -o .build/transport-check
.build/transport-check protocol/test_vectors/data.hex
swiftc ios/Bluetooth/SkiClock.swift ios/Tests/ClockValidation.swift -o .build/clock-validation
.build/clock-validation
if [[ $(uname -s) == Linux ]]; then bash tests/GATT/check.sh; fi
bash tools/integration.sh | tee .build/demo.log
python3 -B -m python.testing.validate
python3 -B -m python.testing.metrics
csv=$(awk '/^Export / {print $2}' .build/demo.log)
python3 -B -m python.analysis.replay "$(dirname "$csv")"
