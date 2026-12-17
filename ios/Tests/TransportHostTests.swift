#if TRANSPORT_HOST_TESTS
import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String,
                   line: UInt = #line) throws {
    guard condition() else { throw TestFailure(description: "line \(line): \(message)") }
}

private func expect(_ error: SkiError, _ operation: () throws -> Void, line: UInt = #line) throws {
    do {
        try operation()
    } catch let actual as SkiError {
        try check(actual == error, "expected \(error), got \(actual)", line: line)
        return
    }
    throw TestFailure(description: "line \(line): expected \(error)")
}

private func integer<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    for offset in 0..<MemoryLayout<T>.size {
        data.append(UInt8(truncatingIfNeeded: value >> (offset * 8)))
    }
}

private func issueInfo(_ id: UInt64, _ side: UInt8, _ boot: UInt32, bits: UInt8 = 3) -> Data {
    var data = Data([1, side, 2, 4])
    integer(id, to: &data)
    integer(boot, to: &data)
    integer(UInt16(3700), to: &data)
    data.append(contentsOf: [bits, 0])
    return data
}

private func calibration(revision: UInt32, biased: Bool = false) -> Data {
    let values: [Float] = biased ? [1, 2, 3, 2, 3, 4, 0.125, -0.25, 0.5] : [0, 0, 0, 1, 1, 1, 0, 0, 0]
    var data = Data()
    for value in values { integer(value.bitPattern, to: &data) }
    integer(revision, to: &data)
    return data
}

private func packet(side: UInt8 = 1, boot: UInt32 = 0x12345678, sequence: UInt32,
                    ticks: [UInt32], bits: UInt8 = 3) -> Data {
    var data = Data([1, side, UInt8(ticks.count), 4])
    integer(boot, to: &data)
    integer(sequence, to: &data)
    integer(Int16.min, to: &data)
    data.append(contentsOf: [bits, 0])
    for tick in ticks {
        integer(tick, to: &data)
        for value in [Int16(0), 0, 2049, 0, 0, 0] { integer(value, to: &data) }
    }
    return data
}

private func echo(_ token: UInt8, _ tick: UInt32) -> Data {
    var data = Data([2, token])
    integer(tick, to: &data)
    return data
}

private final class EventLog {
    var events: [SkiEvent] = []
    var batches: [SkiBatch] { events.compactMap { if case let .batch(batch) = $0 { return batch }; return nil } }
    var gaps: [SkiGap] { events.compactMap { if case let .gap(gap) = $0 { return gap }; return nil } }

    func attach(to transport: SkiTransport) {
        transport.onEvent = { [weak self] in self?.events.append($0) }
    }
}

@main
enum TransportHostTests {
    static func main() throws {
        let fixture = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "protocol/test_vectors/data.hex")
        try wire(fixture)
        try identityAndLoss()
        try timing()
        try contradictoryClock()
        try changes()
        try recording()
        print("PASS 5 transport suites (shared wire fixture, identity/loss, timing, calibration, recording)")
    }

    static func wire(_ fixture: URL) throws {
        let hex = try String(contentsOf: fixture, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        var wire = Data()
        var cursor = hex.startIndex
        while cursor < hex.endIndex {
            let end = hex.index(cursor, offsetBy: 2)
            guard let byte = UInt8(hex[cursor..<end], radix: 16) else { throw TestFailure(description: "bad fixture hex") }
            wire.append(byte)
            cursor = end
        }
        let packet = try SkiWire.data(wire)
        try check(packet.side == .left && packet.bootID == 0x12345678 && packet.firstSequence == 42, "fixture header")
        try check(packet.temperatureCelsius == 24 && packet.calibrationBits == 3, "temperature and flags")
        let raw = packet.samples[0]
        try check(raw.deviceMicroseconds == 1_000_000, "independent fixture tick")
        try check([raw.ax, raw.ay, raw.az, raw.gx, raw.gy, raw.gz] == [-32768, 32767, -1, 0, 1, -2], "signed raw counts")
        try expect(.length) { _ = try SkiWire.data(wire.dropLast()) }
        var changed = wire
        changed[0] = 2
        try expect(.version) { _ = try SkiWire.data(changed) }
        changed = wire
        changed[15] = 1
        try expect(.reserved) { _ = try SkiWire.data(changed) }
        changed = wire
        changed[2] = 0
        try expect(.count) { _ = try SkiWire.data(changed) }
        changed = wire
        changed[1] = 0
        try expect(.side) { _ = try SkiWire.data(changed) }
        var padded = Data([0, 0])
        padded.append(wire)
        let fromSlice = try SkiWire.data(padded.dropFirst(2))
        try check(fromSlice == packet, "nonzero Data index")
        let transport = SkiTransport()
        let log = EventLog()
        log.attach(to: transport)
        try transport.connect(info: issueInfo(55, 1, 0x12345678), calibration: calibration(revision: 0, biased: true),
                              source: .synthetic, at: 100)
        try transport.receive(data: wire, from: 55, at: 101)
        let sample = log.batches[0].samples[0]
        try check(sample.quality.saturated && sample.quality.source == .synthetic, "quality from fixture")
        try check(abs(sample.acceleration!.x - (-32768 * 0.000488 * 9.80665 - 1) * 2) < 1e-10, "accel correction")
        try check(abs(sample.angularVelocity!.y - (0.070 * .pi / 180 + 0.25)) < 1e-10, "gyro correction")
        try check(sample.estimatedHostTime == nil && sample.receivedAt == 101, "arrival with absent alignment")
    }

    static func identityAndLoss() throws {
        let engine = SkiTransport()
        let log = EventLog()
        log.attach(to: engine)
        let left: UInt64 = .max - 1
        let right: UInt64 = .max
        let boot: UInt32 = 0x12345678
        let cal = calibration(revision: 0)
        try engine.connect(info: issueInfo(left, 1, boot), calibration: cal, source: .measured, at: 0)
        try engine.connect(info: issueInfo(right, 2, boot), calibration: cal, source: .measured, at: 0)
        try expect(.sideConflict) {
            try engine.connect(info: issueInfo(11, 1, boot), calibration: cal, source: .measured, at: 0)
        }
        let first = packet(sequence: .max - 1, ticks: [UInt32.max - 4, 2])
        try engine.receive(data: first, from: left, at: 1)
        let next = packet(sequence: 0, ticks: [9])
        try engine.receive(data: next, from: left, at: 2)
        try expect(.duplicate) { try engine.receive(data: next, from: left, at: 2) }
        try engine.receive(data: packet(sequence: 16, ticks: [20]), from: left, at: 3)
        try expect(.duplicate) { try engine.receive(data: first, from: left, at: 3) }
        try expect(.outOfOrder) {
            try engine.receive(data: packet(sequence: 15, ticks: [18]), from: left, at: 3)
        }
        try expect(.side) { try engine.receive(data: packet(side: 2, sequence: 17, ticks: [21]), from: left, at: 3) }
        try expect(.boot) { try engine.receive(data: packet(boot: 4, sequence: 17, ticks: [21]), from: left, at: 3) }
        try check(log.batches[0].samples[1].extendedDeviceMicroseconds == UInt64(UInt32.max) + 3, "in-batch rollover")
        try check(log.batches[1].samples[0].extendedDeviceMicroseconds == UInt64(UInt32.max) + 10, "across-batch rollover")
        try check(log.gaps.last?.missingCount == 15 && log.gaps.last?.nextSequence == 16, "exact sequence gap")
        let oldLeft = log.batches[0].epoch.id
        engine.disconnect(deviceID: left, at: 4)
        try engine.receive(data: packet(side: 2, sequence: 1, ticks: [10]), from: right, at: 4)
        let rightEpoch = log.batches.last?.epoch.id
        try engine.connect(info: issueInfo(left, 1, boot), calibration: cal, source: .measured, at: 5)
        try engine.receive(data: packet(sequence: 19, ticks: [9]), from: left, at: 5)
        try check(log.batches.last?.epoch.id != oldLeft && log.batches.last?.side == .left, "same-boot reconnect epoch")
        try engine.updateInfo(issueInfo(left, 1, 9), from: left, at: 5)
        try check(log.gaps.last?.reason == .reboot, "explicit reboot gap")
        try engine.receive(data: packet(boot: 9, sequence: 0, ticks: [2]), from: left, at: 5)
        try check(log.batches.last?.samples.first?.acceleration == nil, "reboot awaits calibration")
        try engine.receive(data: packet(side: 2, sequence: 2, ticks: [20]), from: right, at: 6)
        try check(log.batches.last?.epoch.id == rightEpoch, "healthy side retains its epoch")
        engine.disconnect(deviceID: left, at: 6)
        engine.disconnect(deviceID: right, at: 6)
        try engine.connect(info: issueInfo(right, 2, boot), calibration: cal, source: .measured, at: 6)
        try engine.connect(info: issueInfo(left, 1, 9), calibration: cal, source: .measured, at: 6)
        try check(engine.deviceInfo(for: left)?.side == .left && engine.deviceInfo(for: right)?.side == .right,
                  "hardware identity and side survive opposite connection order")
        try engine.setSettings(SkiDeviceSettings(leftDeviceID: 8, rightDeviceID: right), at: 7)
        try check(engine.deviceInfo(for: left) == nil && engine.deviceInfo(for: right) != nil, "settings apply per side")
        try expect(.settingsConflict) {
            try engine.setSettings(SkiDeviceSettings(leftDeviceID: 7, rightDeviceID: 7), at: 8)
        }
        try engine.connect(info: issueInfo(8, 0, boot), calibration: cal, source: .measured, at: 8)
        try engine.updateInfo(issueInfo(8, 1, boot), from: 8, at: 9)
        try check(log.gaps.last?.reason == .roleChange && engine.deviceInfo(for: 8)?.side == .left, "role starts new epoch")
    }

    static func contradictoryClock() throws {
        let engine = SkiTransport()
        let log = EventLog()
        log.attach(to:engine)
        try engine.connect(info:issueInfo(1,1,0x12345678),calibration:calibration(revision:0),source:.synthetic,at:0)
        for t in [2,4,6] {
            try engine.receiveEcho(echo(UInt8(t),UInt32(t)*1_000_000),from:1,
                                   sentAt:99.999+Double(t),receivedAt:100.001+Double(t))
        }
        try engine.receive(data:packet(sequence:0,ticks:[6_100_000]),from:1,at:106.12)
        try check(log.batches.last?.clock != nil && log.gaps.isEmpty,"fit established")
        try engine.receiveEcho(echo(8,8_000_000),from:1,sentAt:108.199,receivedAt:108.201)
        try check(log.gaps.last?.reason == .clockDiscontinuity,"break pairing before next notification")
        try engine.receive(data:packet(sequence:1,ticks:[8_100_000]),from:1,at:108.32)
        try check(log.batches.count == 2 && log.batches.last?.clock == nil,"raw preserved, fit unavailable")
    }

    static func timing() throws {
        let engine = SkiTransport()
        let log = EventLog()
        log.attach(to: engine)
        try engine.connect(info: issueInfo(1, 1, 0x12345678), calibration: calibration(revision: 0),
                           source: .synthetic, at: 9)
        // Phone time = 10 + device seconds * 1.00025. The 100 ms exchange is an outlier.
        for second in 1...6 {
            let midpoint = 10 + Double(second) * 1.00025
            let halfDelay = second == 4 ? 0.050 : 0.002
            try engine.receiveEcho(echo(UInt8(second), UInt32(second * 1_000_000)), from: 1,
                                   sentAt: midpoint - halfDelay, receivedAt: midpoint + halfDelay)
        }
        try engine.receiveEcho(echo(7, 0), from: 1, sentAt: 15, receivedAt: 16.25)
        try engine.receive(data: packet(sequence: 0, ticks: [6_100_000]), from: 1, at: 16.3)
        let first = log.batches[0]
        let sample = first.samples[0]
        try check(abs(first.clock!.rate - 1.00025) < 1e-10, "drift slope")
        try check(abs(sample.estimatedHostTime! - 16.101525) < 1e-9, "device mapped to monotonic midpoint fit")
        try check(first.clock!.observations == 5 && abs(first.clock!.roundTripSeconds - 0.004) < 1e-9,
                  "delay and outlier selection")
        try check(first.clock!.uncertaintySeconds >= 0.002 - 1e-12 && first.clock!.residualSeconds < 1e-9,
                  "residual and uncertainty distinguished")
        try engine.receive(data: packet(sequence: 1, ticks: [60_000_000]), from: 1, at: 71)
        try check(log.batches.last?.samples[0].estimatedHostTime == nil, "stale fit expires")
        try expect(.clockDiscontinuity) {
            try engine.receive(data: packet(sequence: 2, ticks: [64]), from: 1, at: 72)
        }
        try check(log.batches.count == 2, "backwards counter does not become an accepted sample")
        try expect(.clockDiscontinuity) {
            try engine.receive(data: packet(sequence: 2, ticks: [60_000_010, 60_000_009]), from: 1, at: 73)
        }
        try engine.receive(data: packet(sequence: 2, ticks: [60_000_010, 60_000_011]), from: 1, at: 73)
        try check(log.batches.last?.samples.count == 2, "malformed batch does not advance sequence")
        try engine.receive(data: packet(sequence: 1, ticks: [75]), from: 1, at: 3_000)
        try check(log.gaps.last?.reason == .clockDiscontinuity, "more than half-wrap silence splits epoch")
        try check(log.batches.last?.epoch.id != first.epoch.id, "clock discontinuity epoch")
    }

    static func changes() throws {
        let engine = SkiTransport()
        let log = EventLog()
        log.attach(to: engine)
        try engine.connect(info: issueInfo(1, 1, 0x12345678), calibration: calibration(revision: 0),
                           source: .synthetic, at: 0)
        try engine.receive(data: packet(sequence: 1, ticks: [1]), from: 1, at: 1)
        try engine.receiveCapture(Data([3, 7, 40, 0]), from: 1, at: 2)
        try engine.receive(data: packet(sequence: 2, ticks: [2]), from: 1, at: 2)
        try engine.receiveCapture(Data([3, 7, 100, 1]), from: 1, at: 3)
        try engine.updateInfo(issueInfo(1,1,0x12345678,bits:19),from:1,at:3)
        try expect(.calibration) {
            try engine.updateCalibration(calibration(revision:1),from:1,at:3)
        }
        try engine.updateCalibration(calibration(revision: 2, biased: true), from: 1, at: 3)
        try engine.receive(data: packet(sequence: 3, ticks: [3],bits:19), from: 1, at: 3)
        var battery = issueInfo(1, 1, 0x12345678,bits:19)
        battery[16] &+= 1
        try engine.updateInfo(battery, from: 1, at: 4)
        try engine.receive(data: packet(sequence: 4, ticks: [4],bits:19), from: 1, at: 4)
        try engine.updateInfo(issueInfo(1,1,0x12345678,bits:27),from:1,at:5)
        try engine.updateCalibration(calibration(revision: 3), from: 1, at: 5)
        try engine.receive(data: packet(sequence: 5, ticks: [5],bits:27), from: 1, at: 5)
        try engine.receive(data: packet(sequence: 6, ticks: [6], bits: 1), from: 1, at: 6)
        let batches = log.batches
        try check(batches[0].samples[0].acceleration!.z > 9.8, "upright fixture is +g Z")
        try check(batches[1].samples[0].acceleration == nil && batches[1].samples[0].angularVelocity == nil,
                  "capture preserves raw samples and makes affected SI unavailable")
        try check(batches[2].calibration?.revision == 2 && batches[2].samples[0].angularVelocity?.x == -0.125,
                  "updated correction snapshot")
        try check(batches[3].calibration?.revision == 2 && batches[3].packet.calibrationBits == 19,
                  "battery updates preserve bias when the tag is unchanged")
        try check(batches[4].calibration?.revision == 3 && batches[4].samples[0].angularVelocity?.x == 0,
                  "same-flags gyro revision replaces prior bias")
        try check(batches[5].samples[0].acceleration == nil && batches[5].samples[0].angularVelocity?.x == 0,
                  "bit change invalidates snapshot and keeps nominal SI for unset group")
        try check(batches[5].packet.rawTemperature == .min && batches[5].samples[0].temperatureCelsius == nil, "missing temp")
    }

    static func recording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("transport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("session.ski")
        let csv = directory.appendingPathComponent("samples.csv")
        let json = directory.appendingPathComponent("metadata.json")
        let engine = SkiTransport()
        let log = EventLog()
        log.attach(to: engine)
        let hardwareID: UInt64 = .max
        try engine.connect(info: issueInfo(hardwareID, 1, 0x12345678), calibration: calibration(revision: 32, biased: true),
                           source: .synthetic, at: 1)
        for second in 1...3 {
            try engine.receiveEcho(echo(UInt8(second), UInt32(second) * 1_000_000), from: hardwareID,
                                   sentAt: Double(second) + 2, receivedAt: Double(second) + 2.01)
        }
        let wire = packet(sequence: 1, ticks: [3_100_000])
        try engine.receive(data: wire, from: hardwareID, at: 5.2)
        try engine.receive(data: packet(sequence: 3, ticks: [3_200_000]), from: hardwareID, at: 5.3)
        let metadata = SkiRecordingMetadata(source: .synthetic, label: "host fixture",
                                            deviceSettings: SkiDeviceSettings(leftDeviceID: hardwareID))
        var writer: SkiRecordingWriter? = try SkiRecordingWriter(url: url, metadata: metadata)
        do {
            _ = try SkiRecordingWriter(resuming: url)
            throw TestFailure(description: "second writer opened an active recording")
        } catch is POSIXError {}
        for event in log.events { try writer!.append(event) }
        try writer!.flush()
        writer = nil

        let reader = try SkiRecordingReader(url: url)
        let replay = EventLog()
        let report = try reader.scan { replay.events.append($0) }
        try check(report.terminalState == .cleanEOF && report.eventCount == UInt64(log.events.count), "complete reload")
        try check(!report.finalized, "frame-aligned interruption distinguished from graceful close")
        try check(reader.metadata == metadata, "metadata round-trip")
        let first = replay.batches[0]
        try check(first.wireData == wire && first.hardwareID == hardwareID, "unmodified source bytes and full-width ID")
        try check(first.epoch == log.batches[0].epoch && first.clock == log.batches[0].clock, "epoch and fit round-trip")
        try check(first.calibration == log.batches[0].calibration && replay.gaps == log.gaps, "calibration and gaps round-trip")
        try reader.exportCSV(to: csv)
        let rows = try String(contentsOf: csv, encoding: .utf8).split(separator: "\n")
        try check(rows.count == 4 && rows.allSatisfy { $0.split(separator: ",", omittingEmptySubsequences: false).count == 36 },
                  "CSV samples and explicit gap with matching columns")
        try check(rows[1].contains(String(hardwareID)) && rows[2].hasSuffix(",sequence,1,3"), "CSV identity and gap")
        try reader.exportMetadataJSON(to: json)
        let jsonData = try Data(contentsOf: json)
        let exported = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        try check((exported?["events"] as? [Any])?.count == log.events.count - 2, "metadata JSON events")
        let schema = exported?["schema"] as? [String: Any]
        try check(schema?["sampleFrame"] as? String == "native sensor frame"
                  && schema?["axes"] as? [String] == ["x", "y", "z"], "export identifies native sensor axes")
        do {
            try reader.exportCSV(to: csv)
            throw TestFailure(description: "overwrote an existing export")
        } catch is CocoaError {}

        let append = try FileHandle(forWritingTo: url)
        try append.seekToEnd()
        try append.write(contentsOf: Data([10, 0, 0, 0, 245, 255, 255, 255, 1, 2, 3, 4, 5]))
        try append.close()
        let partial = try reader.scan { _ in }
        try check(partial.terminalState == .partialFrame && partial.validByteCount == report.validByteCount,
                  "stop at incomplete frame")
        engine.disconnect(deviceID: hardwareID, at: 6)
        let resumed = try SkiRecordingWriter(resuming: url)
        try resumed.append(log.events.last!)
        try resumed.close()
        let resumedReport = try reader.scan { _ in }
        try check(resumedReport.terminalState == .cleanEOF && resumedReport.finalized
                  && resumedReport.eventCount == report.eventCount + 1,
                  "resume preserves complete frames and appends")
        do {
            _ = try SkiRecordingWriter(resuming: url)
            throw TestFailure(description: "resumed a finalized recording")
        } catch SkiRecordingError.unsafeResume {}

        let corrupt = try FileHandle(forUpdating: url)
        try corrupt.seek(toOffset: resumedReport.validByteCount - 1)
        try corrupt.write(contentsOf: Data([0]))
        try corrupt.close()
        let corruptReport = try reader.scan { _ in }
        try check(corruptReport.terminalState == .checksumFailure && corruptReport.eventCount == report.eventCount + 1,
                  "checksum detects full-length corruption")
        do {
            _ = try SkiRecordingWriter(resuming: url)
            throw TestFailure(description: "overwrote a checksum failure")
        } catch SkiRecordingError.unsafeResume {}
    }
}
#endif
