import Foundation

public struct SkiDeviceSettings: Codable, Equatable {
    public var leftDeviceID: UInt64?
    public var rightDeviceID: UInt64?

    public init(leftDeviceID: UInt64? = nil, rightDeviceID: UInt64? = nil) {
        self.leftDeviceID = leftDeviceID
        self.rightDeviceID = rightDeviceID
    }

    public static func load(from defaults: UserDefaults, key: String = "SkiSense.deviceSettings") -> Self {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(Self.self, from: data),
              settings.isValid else { return Self() }
        return settings
    }

    public func save(to defaults: UserDefaults, key: String = "SkiSense.deviceSettings") throws {
        guard isValid else { throw SkiError.settingsConflict }
        defaults.set(try JSONEncoder().encode(self), forKey: key)
    }

    var isValid: Bool { leftDeviceID == nil || leftDeviceID != rightDeviceID }

    func permits(_ id: UInt64, on side: SkiSide) -> Bool {
        switch side {
        case .unassigned: return true
        case .left: return rightDeviceID != id && (leftDeviceID == nil || leftDeviceID == id)
        case .right: return leftDeviceID != id && (rightDeviceID == nil || rightDeviceID == id)
        }
    }
}

public struct SkiDeviceEpoch: Codable, Equatable {
    public let id: UUID
    public let hostClockID: UUID
    public let hardwareID: UInt64
    public let bootID: UInt32
    public let side: SkiSide
    public let source: SkiSource
}

public struct SkiGap: Codable, Equatable {
    public enum Reason: String, Codable {
        case sequence, disconnect, reconnect, reboot, roleChange, clockDiscontinuity, settings, pause
    }

    public let epoch: SkiDeviceEpoch
    public let reason: Reason
    public let hostTime: Double
    public let previousSequence: UInt32?
    public let nextSequence: UInt32?
    public let missingCount: UInt32?
}

public struct SkiIssue: Codable, Equatable {
    public let error: SkiError
    public let deviceID: UInt64?
    public let hostTime: Double?
    public let packet: Data?
    public let detail: String?
}

public struct SkiSample {
    public let raw: SkiRawSample
    public let sequence: UInt32
    public let extendedDeviceMicroseconds: UInt64
    public let receivedAt: Double
    public let estimatedHostTime: Double?
    public let acceleration: SkiVector?
    public let angularVelocity: SkiVector?
    /// The latest temperature reported for this batch.
    public let temperatureCelsius: Double?
    public let quality: SkiSampleQuality
}

public struct SkiSampleQuality {
    public let source: SkiSource
    public let errors: UInt8
    public let calibrationBits: UInt8
    public let calibrationRevision: UInt32?
    public let saturated: Bool
    public let clock: SkiClockEstimate?
}

public struct SkiBatch {
    public let epoch: SkiDeviceEpoch
    public let wireData: Data
    public let packet: SkiDataPacket
    public let receivedAt: Double
    public let firstExtendedDeviceMicroseconds: UInt64
    public let calibration: SkiCalibration?
    public let clock: SkiClockEstimate?

    public var hardwareID: UInt64 { epoch.hardwareID }
    public var side: SkiSide { epoch.side }
    public var source: SkiSource { epoch.source }

    public var samples: [SkiSample] {
        guard let first = packet.samples.first else { return [] }
        let calibration = self.calibration.flatMap { value in
            value.revision & 31 == UInt32(packet.calibrationBits >> 3) ? value : nil
        }
        let accelCalibrated = packet.calibrationBits & 1 != 0
        let gyroCalibrated = packet.calibrationBits & 2 != 0
        return packet.samples.enumerated().map { index, raw in
            let ticks = firstExtendedDeviceMicroseconds + UInt64(raw.deviceMicroseconds &- first.deviceMicroseconds)
            let acceleration = SkiVector(x: Double(raw.ax) * SkiWire.accelerationPerCount,
                                         y: Double(raw.ay) * SkiWire.accelerationPerCount,
                                         z: Double(raw.az) * SkiWire.accelerationPerCount)
            let gyro = SkiVector(x: Double(raw.gx) * SkiWire.angularVelocityPerCount,
                                 y: Double(raw.gy) * SkiWire.angularVelocityPerCount,
                                 z: Double(raw.gz) * SkiWire.angularVelocityPerCount)
            let time = clock?.hostTime(forDeviceMicroseconds: ticks, receivedAt: receivedAt)
            return SkiSample(raw: raw, sequence: packet.firstSequence &+ UInt32(index),
                             extendedDeviceMicroseconds: ticks, receivedAt: receivedAt,
                             estimatedHostTime: time,
                             acceleration: accelCalibrated ? calibration.map { value in
                                 let bias = value.accelerometerBias
                                 let scale = value.accelerometerScale
                                 return SkiVector(x: (acceleration.x - bias.x) * scale.x,
                                                  y: (acceleration.y - bias.y) * scale.y,
                                                  z: (acceleration.z - bias.z) * scale.z)
                             } : acceleration,
                             angularVelocity: gyroCalibrated ? calibration.map { value in
                                 let bias = value.gyroscopeBias
                                 return SkiVector(x: gyro.x - bias.x, y: gyro.y - bias.y, z: gyro.z - bias.z)
                             } : gyro,
                             temperatureCelsius: packet.temperatureCelsius,
                             quality: SkiSampleQuality(source: source, errors: packet.errors,
                                                       calibrationBits: packet.calibrationBits,
                                                       calibrationRevision: calibration?.revision,
                                                       saturated: raw.isSaturated,
                                                       clock: time == nil ? nil : clock))
        }
    }
}

public enum SkiEvent {
    case device(info: SkiDeviceInfo, epoch: SkiDeviceEpoch, at: Double)
    case calibration(epoch: SkiDeviceEpoch, value: SkiCalibration?, at: Double)
    case capture(epoch: SkiDeviceEpoch, progress: SkiCaptureProgress, at: Double)
    case clock(epoch: SkiDeviceEpoch, estimate: SkiClockEstimate, echo: Data, sentAt: Double, receivedAt: Double)
    case echo(epoch: SkiDeviceEpoch, packet: Data, sentAt: Double, receivedAt: Double)
    case settings(value: SkiDeviceSettings, at: Double)
    case gap(SkiGap)
    case issue(SkiIssue)
    case batch(SkiBatch)
}

public final class SkiTransport {
    private struct Device {
        var info: SkiDeviceInfo
        var epoch: SkiDeviceEpoch
        var calibration: SkiCalibration?
        var clock = SkiClockFit()
        var lastSample: SkiTickAnchor?
        var lastEcho: SkiTickAnchor?
        var lastSequence: UInt32?
        var recentSequences: UInt64 = 0
        var calibrationBits: UInt8

        var tickAnchor: SkiTickAnchor? {
            guard let lastEcho else { return lastSample }
            guard let lastSample else { return lastEcho }
            return lastEcho.hostTime > lastSample.hostTime ? lastEcho : lastSample
        }
    }

    private static let monotonicClock = ContinuousClock()
    private static let monotonicOrigin = monotonicClock.now
    public static var monotonicNow: Double {
        let origin = monotonicOrigin
        let elapsed = origin.duration(to: monotonicClock.now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }
    public let hostClockID = UUID()
    public private(set) var settings: SkiDeviceSettings
    public var onEvent: ((SkiEvent) -> Void)?

    private var devices: [UInt64: Device] = [:]
    private static let ambiguousTickInterval = 2_147.483648

    public init(settings: SkiDeviceSettings = SkiDeviceSettings()) {
        self.settings = settings.isValid ? settings : SkiDeviceSettings()
    }

    public func deviceInfo(for id: UInt64) -> SkiDeviceInfo? { devices[id]?.info }

    public func setSettings(_ value: SkiDeviceSettings, at time: Double) throws {
        try checkTime(time)
        guard value.isValid else { throw SkiError.settingsConflict }
        settings = value
        let removed = devices.keys.sorted().compactMap { id -> Device? in
            guard let device = devices[id], !value.permits(id, on: device.info.side) else { return nil }
            return devices.removeValue(forKey: id)
        }
        onEvent?(.settings(value: value, at: time))
        for device in removed { emitGap(.settings, device: device, at: time) }
    }

    @discardableResult
    public func connect(info: Data, calibration: Data, source: SkiSource, at time: Double) throws -> SkiDeviceInfo {
        var id: UInt64?
        var context = info
        do {
            try checkTime(time)
            let decoded = try SkiWire.info(info)
            id = decoded.hardwareID
            try checkSide(decoded)
            context = calibration
            let value = try SkiWire.calibration(calibration)
            let valid = value.revision & 31 == UInt32(decoded.calibrationBits >> 3)
            let device = makeDevice(decoded, source: source, calibration: valid ? value : nil)
            let previous = devices.updateValue(device, forKey: decoded.hardwareID)
            if let previous {
                let reason: SkiGap.Reason = previous.info.bootID == decoded.bootID ? .reconnect : .reboot
                emitGap(reason, device: previous, at: time)
            }
            emitDevice(device, at: time)
            return decoded
        } catch {
            throw report(error, deviceID: id, packet: context, at: time)
        }
    }

    public func disconnect(deviceID: UInt64, at time: Double) {
        guard time.isFinite, let device = devices.removeValue(forKey: deviceID) else { return }
        emitGap(.disconnect, device: device, at: time)
    }

    public func updateInfo(_ packet: Data, from id: UInt64, at time: Double) throws {
        do {
            try checkTime(time)
            let decoded = try SkiWire.info(packet)
            guard decoded.hardwareID == id, var device = devices[id] else { throw SkiError.unknownDevice }
            if device.info.bootID != decoded.bootID || device.info.side != decoded.side {
                let reason: SkiGap.Reason = device.info.bootID != decoded.bootID ? .reboot : .roleChange
                let previous = device
                devices.removeValue(forKey: id)
                try checkSideAfterEnding(decoded, previous: previous, reason: reason, at: time)
                device = makeDevice(decoded, source: previous.epoch.source, calibration: nil)
                devices[id] = device
                emitGap(reason, device: previous, at: time)
                emitDevice(device, at: time)
                return
            }
            // Flags include a rolling revision tag. Voltage and link status alone preserve SI.
            let hadCalibration = device.calibration != nil && device.calibrationBits != decoded.calibrationBits
            if hadCalibration { device.calibration = nil }
            device.calibrationBits = decoded.calibrationBits
            device.info = decoded
            devices[id] = device
            onEvent?(.device(info: decoded, epoch: device.epoch, at: time))
            if hadCalibration { onEvent?(.calibration(epoch: device.epoch, value: nil, at: time)) }
        } catch {
            throw report(error, deviceID: id, packet: packet, at: time)
        }
    }

    public func updateCalibration(_ packet: Data, from id: UInt64, at time: Double) throws {
        do {
            try checkTime(time)
            guard var device = devices[id] else { throw SkiError.unknownDevice }
            let calibration = try SkiWire.calibration(packet)
            guard calibration.revision & 31 == UInt32(device.calibrationBits >> 3) else {
                invalidateCalibration(for:id,at:time)
                throw SkiError.calibration
            }
            if device.calibration != calibration {
                device.calibration = calibration
                devices[id] = device
                onEvent?(.calibration(epoch: device.epoch, value: calibration, at: time))
            }
        } catch {
            throw report(error, deviceID: id, packet: packet, at: time)
        }
    }

    public func invalidateCalibration(for id: UInt64, at time: Double) {
        guard time.isFinite, var device = devices[id], device.calibration != nil else { return }
        device.calibration = nil
        devices[id] = device
        onEvent?(.calibration(epoch: device.epoch, value: nil, at: time))
    }

    public func receiveCapture(_ packet: Data, from id: UInt64, at time: Double) throws {
        do {
            try checkTime(time)
            guard let device = devices[id] else { throw SkiError.unknownDevice }
            let progress = try SkiWire.capture(packet)
            invalidateCalibration(for: id, at: time)
            onEvent?(.capture(epoch: device.epoch, progress: progress, at: time))
        } catch {
            throw report(error, deviceID: id, packet: packet, at: time)
        }
    }

    public func receiveEcho(_ packet: Data, from id: UInt64, sentAt: Double, receivedAt: Double) throws {
        do {
            try checkTime(sentAt)
            try checkTime(receivedAt)
            guard receivedAt >= sentAt else { throw SkiError.invalidTime }
            guard var device = devices[id] else { throw SkiError.unknownDevice }
            let echo = try SkiWire.echo(packet)
            if receivedAt - sentAt > 0.250 {
                onEvent?(.echo(epoch: device.epoch, packet: packet, sentAt: sentAt, receivedAt: receivedAt))
                return
            }
            if let previous = device.lastEcho {
                guard receivedAt > previous.hostTime else { throw SkiError.outOfOrder }
            }
            let ticks: UInt64
            if let anchor = device.tickAnchor {
                guard abs(receivedAt - anchor.hostTime) < Self.ambiguousTickInterval,
                      let nearby = anchor.nearby(echo.deviceMicroseconds) else {
                    throw SkiError.clockDiscontinuity
                }
                ticks = nearby
            } else {
                ticks = UInt64(echo.deviceMicroseconds)
            }
            if let previous = device.lastEcho, ticks <= previous.extended { throw SkiError.outOfOrder }
            device.lastEcho = SkiTickAnchor(raw: echo.deviceMicroseconds, extended: ticks, hostTime: receivedAt)
            let previousEstimate = device.clock.estimate
            device.clock.add(ticks: ticks, sentAt: sentAt, receivedAt: receivedAt)
            devices[id] = device
            if previousEstimate != nil && device.clock.estimate == nil {
                // Invalidate queued, unpaired points immediately, even when the
                // opposite peripheral delivers the next notification.
                emitGap(.clockDiscontinuity, device:device, at:receivedAt)
            }
            if let estimate = device.clock.estimate, estimate != previousEstimate {
                onEvent?(.clock(epoch: device.epoch, estimate: estimate, echo: packet,
                               sentAt: sentAt, receivedAt: receivedAt))
            } else {
                onEvent?(.echo(epoch: device.epoch, packet: packet, sentAt: sentAt, receivedAt: receivedAt))
            }
        } catch {
            throw report(error, deviceID: id, packet: packet, at: receivedAt)
        }
    }

    public func receive(data: Data, from id: UInt64, at time: Double) throws {
        do {
            try checkTime(time)
            let packet = try SkiWire.data(data)
            guard var device = devices[id] else { throw SkiError.unknownDevice }
            guard packet.side == device.info.side else { throw SkiError.side }
            guard packet.bootID == device.info.bootID else { throw SkiError.boot }
            guard let first = packet.samples.first, let last = packet.samples.last else { throw SkiError.count }
            let span = try timestampSpan(packet.samples)
            var gap: SkiGap?
            var epochChanged = false
            var firstTicks = UInt64(first.deviceMicroseconds)

            if let previous = device.lastSample, time < previous.hostTime { throw SkiError.outOfOrder }
            let previous = device.lastSample
            let anchor = device.tickAnchor
            let timerAmbiguous = (previous ?? anchor).map {
                abs(time - $0.hostTime) >= Self.ambiguousTickInterval
            } ?? false
            if !timerAmbiguous, let lastSequence = device.lastSequence {
                let expected = lastSequence &+ 1
                if packet.firstSequence != expected {
                    guard let skipped = skiForwardDelta(packet.firstSequence, from: lastSequence) else {
                        let duplicate = packet.samples.indices.allSatisfy { index in
                            let sequence = packet.firstSequence &+ UInt32(index)
                            let distance = lastSequence &- sequence
                            return distance < 64 && device.recentSequences & (UInt64(1) << distance) != 0
                        }
                        throw duplicate ? SkiError.duplicate : SkiError.outOfOrder
                    }
                    gap = makeGap(.sequence, device: device, at: time, next: packet.firstSequence,
                                  missing: skipped - 1)
                }
            }
            if let anchor {
                let nearby = anchor.nearby(first.deviceMicroseconds)
                let followsPrevious = previous.map { prior in
                    skiForwardDelta(first.deviceMicroseconds, from: prior.raw) != nil
                        && (nearby.map { $0 > prior.extended } ?? false)
                } ?? true
                if !timerAmbiguous, previous != nil, !followsPrevious { throw SkiError.clockDiscontinuity }
                if !timerAmbiguous, let nearby {
                    firstTicks = nearby
                } else {
                    epochChanged = true
                    gap = makeGap(.clockDiscontinuity, device: device, at: time, next: packet.firstSequence,
                                  missing: gap?.missingCount)
                    let bits = device.calibrationBits
                    device = makeDevice(device.info, source: device.epoch.source, calibration: device.calibration)
                    device.calibrationBits = bits
                }
            }
            let calibrationChanged = packet.calibrationBits != device.calibrationBits
            if calibrationChanged {
                device.calibration = nil
                device.calibrationBits = packet.calibrationBits
            }
            device.lastSample = SkiTickAnchor(raw: last.deviceMicroseconds, extended: firstTicks + span,
                                              hostTime: time)
            let lastSequence = packet.firstSequence &+ UInt32(packet.samples.count - 1)
            let sampleMask = (UInt64(1) << packet.samples.count) - 1
            let shift = device.lastSequence.map { lastSequence &- $0 } ?? 64
            device.recentSequences = (shift < 64 ? device.recentSequences << shift : 0) | sampleMask
            device.lastSequence = lastSequence
            devices[id] = device

            if let gap { onEvent?(.gap(gap)) }
            if epochChanged {
                emitDevice(device, at: time)
            } else if calibrationChanged {
                onEvent?(.calibration(epoch: device.epoch, value: nil, at: time))
            }
            let clock = device.clock.estimate.flatMap {
                $0.hostTime(forDeviceMicroseconds: firstTicks, receivedAt: time) == nil ? nil : $0
            }
            onEvent?(.batch(SkiBatch(epoch: device.epoch, wireData: data, packet: packet, receivedAt: time,
                                    firstExtendedDeviceMicroseconds: firstTicks, calibration: device.calibration,
                                    clock: clock)))
        } catch {
            throw report(error, deviceID: id, packet: data, at: time)
        }
    }

    @discardableResult
    func report(_ error: Error, deviceID: UInt64?, packet: Data? = nil, at time: Double,
                detail: String? = nil) -> SkiError {
        let classified = error as? SkiError ?? .bluetooth
        onEvent?(.issue(SkiIssue(error: classified, deviceID: deviceID, hostTime: time.isFinite && time >= 0 ? time : nil,
                                packet: packet, detail: detail ?? (error is SkiError ? nil : error.localizedDescription))))
        return classified
    }

    private func checkTime(_ time: Double) throws {
        guard time.isFinite, time >= 0 else { throw SkiError.invalidTime }
    }

    private func checkSide(_ info: SkiDeviceInfo) throws {
        guard settings.permits(info.hardwareID, on: info.side) else { throw SkiError.settingsConflict }
        if info.side != .unassigned, devices.values.contains(where: {
            $0.info.side == info.side && $0.info.hardwareID != info.hardwareID
        }) {
            throw SkiError.sideConflict
        }
    }

    private func checkSideAfterEnding(_ info: SkiDeviceInfo, previous: Device, reason: SkiGap.Reason,
                                      at time: Double) throws {
        do {
            try checkSide(info)
        } catch {
            emitGap(reason, device: previous, at: time)
            throw error
        }
    }

    private func makeDevice(_ info: SkiDeviceInfo, source: SkiSource, calibration: SkiCalibration?) -> Device {
        let epoch = SkiDeviceEpoch(id: UUID(), hostClockID: hostClockID, hardwareID: info.hardwareID,
                                   bootID: info.bootID, side: info.side, source: source)
        return Device(info: info, epoch: epoch, calibration: calibration, calibrationBits: info.calibrationBits)
    }

    private func emitDevice(_ device: Device, at time: Double) {
        onEvent?(.device(info: device.info, epoch: device.epoch, at: time))
        onEvent?(.calibration(epoch: device.epoch, value: device.calibration, at: time))
    }

    private func emitGap(_ reason: SkiGap.Reason, device: Device, at time: Double) {
        onEvent?(.gap(makeGap(reason, device: device, at: time)))
    }

    private func makeGap(_ reason: SkiGap.Reason, device: Device, at time: Double,
                         next: UInt32? = nil, missing: UInt32? = nil) -> SkiGap {
        SkiGap(epoch: device.epoch, reason: reason, hostTime: time, previousSequence: device.lastSequence,
               nextSequence: next, missingCount: missing)
    }
}

func timestampSpan(_ samples: [SkiRawSample]) throws -> UInt64 {
    var span: UInt64 = 0
    for (previous, next) in zip(samples, samples.dropFirst()) {
        guard let delta = skiForwardDelta(next.deviceMicroseconds, from: previous.deviceMicroseconds) else {
            throw SkiError.clockDiscontinuity
        }
        span += UInt64(delta)
        guard span < 0x80000000 else { throw SkiError.clockDiscontinuity }
    }
    return span
}
