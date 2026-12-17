#!/usr/bin/env bash
set -euo pipefail
export PATH="$PWD/.build/swift/usr/bin:$PATH"
mkdir -p .build
swiftc -O ios/Bluetooth/*.swift ios/Storage/*.swift ios/Analytics/*.swift ios/SensorFusion/*.swift \
  ios/SkiSense/{DemoLink,RunArchive}.swift ios/Tests/Endurance.swift -o .build/endurance
.build/endurance
