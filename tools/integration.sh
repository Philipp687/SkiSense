set -e
export PATH="$PWD/.build/swift/usr/bin:$PATH"
swiftc ios/Bluetooth/*.swift ios/SensorFusion/*.swift ios/Analytics/*.swift ios/Storage/*.swift ios/SkiSense/RunArchive.swift ios/SkiSense/DemoLink.swift ios/SkiSense/SkiStore.swift ios/SkiSense/SoloTracker.swift ios/Features/SkiReplayTimeline.swift ios/Features/SkiChartData.swift ios/Tests/Host.swift ios/Tests/Integration.swift -o .build/integration
.build/integration
