# SkiSense transport API

Add the Swift files in `ios/Bluetooth` and `ios/Storage` to the Swift 5.9 iOS 17 app target. `SkiCentral` uses Core Bluetooth. `SkiTransport`, the wire decoder and session storage also build on Foundation hosts. The target needs `NSBluetoothAlwaysUsageDescription`. Apps that need to continue scanning or receiving BLE events in the background should opt into `bluetooth-central` and validate that behavior on a phone. [Apple Core Bluetooth background processing](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html)

## Live and synthetic inputs

```swift
let transport = SkiTransport()
transport.onEvent = { event in
    if case let .batch(batch) = event {
        for sample in batch.samples {
            // sample.raw, sample.acceleration, sample.angularVelocity,
            // sample.extendedDeviceMicroseconds, sample.estimatedHostTime
        }
    }
}
let central = SkiCentral(transport: transport)
central.onState = { state in /* Bluetooth availability */ }
central.start()
```

Keep the transport and central alive. Call the central on the main queue. The central delivers its callbacks there. Portable `SkiTransport` methods and their synchronous callbacks run on the caller's serial queue. Install one event handler to fan out batches and other events to the app and recorder. Schedule further transport or central mutations after the callback returns. Timestamp inputs with `SkiTransport.monotonicNow`, in continuous monotonic seconds, or supply an explicit clock for synthetic inputs.

- `try transport.connect(info: Data, calibration: Data, source: .synthetic, at: Double)` decodes wire info and calibration and returns `SkiDeviceInfo`. Use `.measured` for received hardware packets. Repeating `connect` for a device starts a new epoch. `SkiCentral` calls this when a peripheral is ready.
- `try transport.receive(data: Data, from: UInt64, at: Double)` accepts a raw wire data notification. `from` is the hardware ID returned by `connect`. `disconnect(deviceID:at:)` terminates that device's epoch. Use handled errors or the `.issue` events for rejected input.
- `try transport.updateInfo(_:from:at:)`, `try transport.updateCalibration(_:from:at:)` and `try transport.receiveEcho(_:from:sentAt:receivedAt:)` consume the other wire packets. Every info update invalidates the current calibration snapshot. The central reads it again and discards a read superseded by newer info. Portable callers should supply a fresh calibration response after updating info. `SkiWire` also exposes standalone wire decoders.
- `central.setSide(_:for:)`, `central.capture(_:for:)` and `central.refreshCalibration(for:)` take stable `UInt64` hardware IDs. `SkiSide` has `.unassigned`, `.left`, `.right`. `SkiCalibrationFace` has `.positiveX`, `.negativeX`, `.positiveY`, `.negativeY`, `.positiveZ`, `.negativeZ`, `.diagonal` and `.gyro`. Watch `.capture`, `.device`, `.calibration`, `.gap`, `.issue` and `.clock` events for progress and outcomes. `central.stop()` closes links and scanning. `central.onState` reports Bluetooth manager state. `central.onDeviceInfo` also reports discovered devices blocked from streaming. `central.onLinkState` reports setup and streaming state by peripheral UUID, with a hardware ID once identified.
- `SkiDeviceSettings` has optional `leftDeviceID` and `rightDeviceID` allowlists. Pass settings to `SkiTransport(settings:)`. Use `try central.setSettings(_:)` during a live BLE session or `try transport.setSettings(_:at:)` for a portable transport. `SkiDeviceSettings.load(from:)` and `try settings.save(to:)` use an explicitly supplied `UserDefaults`. Unassigned devices can be configured. Duplicate side claims are rejected until the incumbent leaves or the settings resolve the conflict.

## Samples and time

`SkiEvent.batch` provides `SkiBatch` with wire `Data`, stable hardware ID, side, epoch UUID, provenance, receive time, first extended device time, calibration snapshot, and current clock estimate. `batch.samples` decodes ordered `SkiSample` values. Raw signed counts, raw device ticks, raw temperature and wrapped sequence remain available. SI acceleration is in m/s² and angular velocity in rad/s along the native sensor X, Y and Z axes. The mount transform into the boot frame is stored in the separate `analysis.json` export. An unset calibration bit gives nominal SI for that sensor. An unknown calibration snapshot gives unavailable SI for sensor groups whose bit is set. Each sample exposes the temperature of its batch in °C. The wire missing sentinel is represented by `nil` in °C.

Quality includes wire errors and calibration bits, calibration revision when known, saturation, provenance and an optional clock estimate. `estimatedHostTime` is absent until the epoch has a fit and for samples beyond its 30-second horizon. Arrival time is available independently. Clock fits use at least three low-delay echo midpoints spanning at least one device second. They expose rate, offset, round-trip delay, residual, and estimated uncertainty. Epochs change on reconnect, device boot change, role change and when prolonged silence makes the device tick ambiguous. Malformed tick steps are rejected within an active epoch. Use `.gap` events to break downstream time series. A sequence gap has a modular missing count. Disconnects and other epoch boundaries can have an unknown missing count. Each side can continue independently.

## Recording and export

Create `try SkiRecordingWriter(url: URL, metadata: SkiRecordingMetadata)` with a new file URL. Append every transport event with `try writer.append(event)`, checkpoint with `try writer.flush()` and finish with `try writer.close()`. Handle errors in the app. A writer performs synchronous I/O and expects serialized use. Resume an unfinalized recording with `try SkiRecordingWriter(resuming: URL)`. Resume preserves metadata and complete frames and trims an incomplete last frame. A checksum or framing failure requires reading the verified prefix. On process restart, use fresh transport epochs. The recording retains the originating `hostClockID` for each epoch.

Use `try SkiRecordingReader(url: URL)` to read `metadata`. Use `try reader.scan { event in ... }` for streaming reload and a `SkiRecordingReport` containing complete-event count, valid byte count, terminal recovery state and `finalized`. An interrupted file may have `.cleanEOF` with `finalized == false` when its last frame reached disk intact. This memory-bounded path preserves packet bytes, event order, epoch, per-event calibration, and the original fit. `try reader.exportCSV(to: URL)` streams sample rows and explicit gaps. `try reader.exportMetadataJSON(to: URL)` exports metadata and side/epoch/settings/clock/calibration/gap events. Both exports expect new file URLs in existing directories. `SkiRecordingMetadata` takes `source: SkiSource`, an optional `label` and an optional `deviceSettings` snapshot. All exported times use seconds except fields explicitly labeled microseconds. CSV rows carry segment identity and provenance. Retain the `.ski` binary for full-fidelity reload.

## Linux host checks

```sh
mkdir -p .build/transport
.build/swift/usr/bin/swiftc -swift-version 5 -D TRANSPORT_HOST_TESTS \
  -module-cache-path .build/transport/module-cache \
  ios/Bluetooth/*.swift ios/Storage/*.swift ios/Tests/TransportHostTests.swift \
  -o .build/transport/host-tests
.build/transport/host-tests protocol/test_vectors/data.hex
```

The five suites cover the shared fixture and malformed input, rollover and loss, identity after reversed reconnect order, synthetic drift and delayed echoes, calibration changes with identical info bytes, and recording reload, export and recovery. The supplied Linux Swift 6.1.2 compiler runs in Swift 5 language mode. Apple SDK compilation, physical BLE, screen-lock behavior and timing accuracy on hardware require a Mac and paired sensors. Clock uncertainty is estimated from the echo exchanges and can be affected by link asymmetry. Calibration revisions come from the calibration characteristic. Reception of an info update marks the earliest point at which the receiver can detect a same-flags revision change.

## Current v1 integration

Sensor counts and corrected SI are in native IMU axes until the per-device Mount is applied. Use the low three calibration bits for status and the top five for the revision tag. Battery-only info preserves the coefficient snapshot. A mismatched revision leaves corrected channels unavailable, and a lost read callback triggers link recovery. A dropped fit immediately emits a recorded clock discontinuity, even before another data batch arrives. Pairing uses the projected bound at the actual device sample time. CSV redaction is opt-in. The app prepares no accompanying identifying files in that mode.
