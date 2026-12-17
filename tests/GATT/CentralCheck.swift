import CoreBluetooth
import Foundation
import Glibc

private struct Failure: Error, CustomStringConvertible {
    let description: String
}

private func check(_ condition: @autoclosure () -> Bool, _ description: String, line: Int = #line) throws {
    guard condition() else { throw Failure(description: "line \(line): \(description)") }
}

private func eventually(_ description: String, timeout: Double = 3.5,
                        _ condition: () -> Bool) throws {
    let deadline = SkiTransport.monotonicNow + timeout
    while !condition() && SkiTransport.monotonicNow < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    try check(condition(), description)
}

private enum LinkError: Error { case injected }

private func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    for offset in 0..<MemoryLayout<T>.size {
        data.append(UInt8(truncatingIfNeeded: value >> (offset * 8)))
    }
}

private final class Sensor {
    let info = CBCharacteristic(uuid: CBUUID(string: SkiWire.infoUUID), properties: [.read, .notify])
    let cal = CBCharacteristic(uuid: CBUUID(string: SkiWire.calibrationUUID), properties: .read)
    let control = CBCharacteristic(uuid: CBUUID(string: SkiWire.controlUUID), properties: [.write, .notify])
    let data = CBCharacteristic(uuid: CBUUID(string: SkiWire.dataUUID), properties: .notify)
    let service: CBService
    let peripheral: CBPeripheral
    let id: UInt64
    let side: UInt8
    let boot: UInt32 = 0x12345678

    init(id: UInt64 = 77, side: UInt8 = 1, missingControl: Bool = false) {
        self.id = id
        self.side = side
        let chars = missingControl ? [info, cal, data] : [info, cal, control, data]
        service = CBService(uuid: CBUUID(string: SkiWire.serviceUUID), characteristics: chars)
        peripheral = CBPeripheral(services: [service])
    }

    var reads: [CBUUID] { peripheral.reads }
    var calReads: Int { reads.filter { $0 == cal.uuid }.count }
    var subscriptions: [CBUUID] { peripheral.notifyRequests }

    func infoPacket(_ revision: UInt32, battery: UInt16 = 3700) -> Data {
        var value = Data([1, side, 1, 0])
        append(id, to: &value)
        append(boot, to: &value)
        append(battery, to: &value)
        value.append(contentsOf: [tag(revision), 0])
        return value
    }

    func calibration(_ revision: UInt32) -> Data {
        var value = Data()
        for number: Float in [0, 0, 0, 1, 1, 1, Float(revision) / 8, 0, 0] {
            append(number.bitPattern, to: &value)
        }
        append(revision, to: &value)
        return value
    }

    func dataPacket(_ revision: UInt32, sequence: UInt32) -> Data {
        var value = Data([1, side, 1, 0])
        append(boot, to: &value)
        append(sequence, to: &value)
        append(Int16.min, to: &value)
        value.append(contentsOf: [tag(revision), 0])
        append(1_000_000 + sequence * 5_000, to: &value)
        for count: Int16 in [0, 0, 2049, 0, 0, 0] { append(count, to: &value) }
        return value
    }

    private func tag(_ revision: UInt32) -> UInt8 { UInt8(revision & 31) << 3 | 3 }
}

private final class Rig {
    let transport = SkiTransport()
    let central: SkiCentral
    let manager = CBCentralManager(delegate: nil, queue: .main)
    var batches: [SkiBatch] = []
    var issues: [SkiIssue] = []
    var gaps: [SkiGap] = []
    var states: [UUID: SkiCentral.LinkState] = [:]
    var revisions: [UInt32?] = []

    init() {
        central = SkiCentral(transport: transport)
        transport.onEvent = { [weak self] event in
            switch event {
            case let .batch(batch): self?.batches.append(batch)
            case let .issue(issue): self?.issues.append(issue)
            case let .gap(gap): self?.gaps.append(gap)
            case let .calibration(_, value, _): self?.revisions.append(value?.revision)
            default: break
            }
        }
        central.onLinkState = { [weak self] id, _, state in self?.states[id] = state }
        central.start()
    }

    func discover(_ sensor: Sensor) {
        central.centralManager(manager, didDiscover: sensor.peripheral, advertisementData: [:], rssi: -30)
    }

    func discoverCharacteristics(_ sensor: Sensor) {
        sensor.peripheral.state = .connected
        central.centralManager(manager, didConnect: sensor.peripheral)
        central.peripheral(sensor.peripheral, didDiscoverServices: nil)
        central.peripheral(sensor.peripheral, didDiscoverCharacteristicsFor: sensor.service, error: nil)
    }

    func receive(_ sensor: Sensor, _ characteristic: CBCharacteristic, _ value: Data?, error: Error? = nil) {
        characteristic.value = value
        central.peripheral(sensor.peripheral, didUpdateValueFor: characteristic, error: error)
    }

    func acknowledge(_ sensor: Sensor, _ characteristic: CBCharacteristic, error: Error? = nil) {
        characteristic.isNotifying = error == nil
        central.peripheral(sensor.peripheral, didUpdateNotificationStateFor: characteristic, error: error)
    }

    func connect(_ sensor: Sensor, revision: UInt32) {
        discover(sensor)
        discoverCharacteristics(sensor)
        completeSetup(sensor, revision: revision)
        acknowledge(sensor, sensor.data)
    }

    func completeSetup(_ sensor: Sensor, revision: UInt32) {
        receive(sensor, sensor.info, sensor.infoPacket(revision))
        receive(sensor, sensor.cal, sensor.calibration(revision))
        acknowledge(sensor, sensor.info)
        acknowledge(sensor, sensor.control)
    }

    func disconnect(_ sensor: Sensor) {
        sensor.peripheral.state = .disconnected
        for characteristic in [sensor.info, sensor.control, sensor.data] {
            characteristic.isNotifying = false
        }
        central.centralManager(manager, didDisconnectPeripheral: sensor.peripheral, error: LinkError.injected)
    }

    func sample(_ sensor: Sensor, revision: UInt32, sequence: UInt32) -> SkiSample? {
        let previousCount = batches.count
        receive(sensor, sensor.data, sensor.dataPacket(revision, sequence: sequence))
        return batches.count == previousCount + 1 ? batches.last?.samples.first : nil
    }
}

@main
enum CentralCheck {
    static func main() {
        let tests: [(String, () throws -> Void)] = [
            ("subscription ordering", subscription),
            ("revision refresh with unchanged battery and delayed responses", revisionChange),
            ("failed calibration read retries", calibrationRetry),
            ("missing calibration callback closes the affected link", missingCallback),
            ("reconnect rereads full revision on one side", reconnect),
            ("failed links and subscription recovery", failedLinks)
        ]
        var failures = 0
        for (name, test) in tests {
            do {
                try test()
                print("PASS \(name)")
            } catch {
                failures += 1
                print("FAIL \(name): \(error)")
            }
        }
        print("\(tests.count - failures)/\(tests.count) GATT scenarios passed")
        if failures > 0 { exit(1) }
    }

    static func subscription() throws {
        let rig = Rig()
        defer { rig.central.stop() }
        let sensor = Sensor()
        rig.discover(sensor)
        rig.discoverCharacteristics(sensor)
        try check(sensor.reads == [sensor.info.uuid] && sensor.subscriptions.isEmpty, "info is read first")
        rig.receive(sensor, sensor.info, sensor.infoPacket(1))
        try check(sensor.reads == [sensor.info.uuid, sensor.cal.uuid] && sensor.subscriptions.isEmpty,
                  "calibration is read before notifications")
        rig.receive(sensor, sensor.cal, sensor.calibration(1))
        try check(sensor.subscriptions == [sensor.info.uuid, sensor.control.uuid], "info and control requested first")
        rig.acknowledge(sensor, sensor.info)
        try check(!sensor.subscriptions.contains(sensor.data.uuid), "wait for control subscription acknowledgement")
        rig.acknowledge(sensor, sensor.control)
        try check(sensor.subscriptions.last == sensor.data.uuid, "request data after info and control acknowledgements")
        rig.acknowledge(sensor, sensor.data)
        try check(rig.states[sensor.peripheral.identifier] == .streaming, "acknowledged data goes live")
        try check(rig.sample(sensor, revision: 1, sequence: 0)?.angularVelocity?.x == -0.125, "apply revision 1 bias")

        let unassigned = Sensor(id: 99, side: 0)
        rig.discover(unassigned)
        rig.discoverCharacteristics(unassigned)
        rig.completeSetup(unassigned, revision: 0)
        try check(rig.states[unassigned.peripheral.identifier] == .configuring
                  && !unassigned.subscriptions.contains(unassigned.data.uuid), "unassigned remains control-only")
    }

    static func revisionChange() throws {
        let rig = Rig()
        defer { rig.central.stop() }
        let sensor = Sensor()
        rig.connect(sensor, revision: 1)
        try check(rig.sample(sensor, revision: 1, sequence: 0)?.quality.calibrationRevision == 1, "initial full revision")
        rig.receive(sensor, sensor.info, sensor.infoPacket(2, battery: 3700))
        try check(rig.transport.deviceInfo(for: sensor.id)?.batteryMillivolts == 3700 && sensor.calReads == 2,
                  "tag change with unchanged battery requests calibration")
        rig.receive(sensor, sensor.info, sensor.infoPacket(35, battery: 3700))
        try check(sensor.calReads == 2, "one calibration read in flight")
        rig.receive(sensor, sensor.cal, sensor.calibration(2))
        try check(sensor.calReads == 3 && !rig.revisions.contains(2), "superseded response is discarded")
        rig.receive(sensor, sensor.cal, sensor.calibration(1))
        let pending = rig.sample(sensor, revision: 35, sequence: 1)
        try check(pending?.raw.az == 2049 && pending?.angularVelocity == nil, "wrong tag leaves raw available and SI absent")
        try eventually("wrong tag is retried") { sensor.calReads == 4 }
        rig.receive(sensor, sensor.cal, sensor.calibration(35))
        try check(rig.sample(sensor, revision: 35, sequence: 2)?.angularVelocity?.x == -4.375,
                  "tag 3 accepts full revision 35")
        let priorReads = sensor.calReads
        rig.receive(sensor, sensor.info, sensor.infoPacket(35, battery: 3690))
        try check(rig.sample(sensor, revision: 35, sequence: 3)?.quality.calibrationRevision == 35,
                  "battery-only update retains calibrated samples")
        try check(sensor.calReads == priorReads,"battery-only info preserves the snapshot")
    }

    static func missingCallback() throws {
        let rig = Rig()
        defer { rig.central.stop() }
        let sensor = Sensor()
        rig.connect(sensor, revision: 1)
        rig.receive(sensor,sensor.info,sensor.infoPacket(2))
        try eventually("stalled calibration read disconnects",timeout:7) {
            sensor.peripheral.state == .disconnecting
        }
        try check(rig.issues.contains(where: { $0.error == .timeout }) && rig.gaps.count == 1, "timeout creates one gap")
    }

    static func calibrationRetry() throws {
        let rig = Rig()
        defer { rig.central.stop() }
        let sensor = Sensor()
        rig.connect(sensor, revision: 1)
        let pending = rig.sample(sensor, revision: 2, sequence: 0)
        try check(pending?.quality.calibrationRevision == nil && pending?.raw.az == 2049 && sensor.calReads == 2,
                  "data-only tag change preserves raw and starts read")
        rig.receive(sensor, sensor.cal, nil, error: LinkError.injected)
        try check(rig.issues.last?.error == .bluetooth, "ATT read error reported")
        try eventually("failed ATT read retries") { sensor.calReads == 3 }
        rig.receive(sensor, sensor.cal, sensor.calibration(2))
        try check(rig.sample(sensor, revision: 2, sequence: 1)?.quality.calibrationRevision == 2, "retry restores SI")
    }

    static func reconnect() throws {
        let rig = Rig()
        defer { rig.central.stop() }
        let left = Sensor()
        let right = Sensor(id: 88, side: 2)
        rig.connect(left, revision: 1)
        rig.connect(right, revision: 1)
        _ = rig.sample(left, revision: 1, sequence: 0)
        let leftEpoch = rig.batches.last?.epoch.id
        _ = rig.sample(right, revision: 1, sequence: 0)
        let rightEpoch = rig.batches.last?.epoch.id
        rig.disconnect(left)
        try check(rig.gaps.last?.epoch.id == leftEpoch && rig.gaps.last?.reason == .disconnect, "left disconnect gap")
        _ = rig.sample(right, revision: 1, sequence: 1)
        try check(rig.batches.last?.epoch.id == rightEpoch, "healthy side keeps streaming in its epoch")
        try eventually("left reconnect attempt") { left.peripheral.state == .connecting }
        rig.discoverCharacteristics(left)
        rig.completeSetup(left, revision: 33)
        rig.acknowledge(left, left.data)
        try check(left.calReads == 2 && rig.sample(left, revision: 33, sequence: 0)?.quality.calibrationRevision == 33,
                  "rereads full revision after reconnect despite identical low-five-bit tag")
        try check(rig.batches.last?.epoch.id != leftEpoch && rig.batches.last?.side == .left, "fresh epoch, stable side")
    }

    static func failedLinks() throws {
        let rig = Rig()
        defer { rig.central.stop() }
        let sensor = Sensor()
        rig.discover(sensor)
        sensor.peripheral.state = .disconnected
        rig.central.centralManager(rig.manager, didFailToConnect: sensor.peripheral, error: LinkError.injected)
        try check(rig.issues.last?.error == .bluetooth && rig.gaps.isEmpty, "connect failure before epoch")
        try eventually("failed connection is retried") { sensor.peripheral.state == .connecting }
        rig.discoverCharacteristics(sensor)
        rig.receive(sensor, sensor.info, sensor.infoPacket(1))
        rig.receive(sensor, sensor.cal, sensor.calibration(1))
        rig.acknowledge(sensor, sensor.control, error: LinkError.injected)
        try check(sensor.peripheral.state == .disconnecting && !sensor.subscriptions.contains(sensor.data.uuid)
                  && rig.transport.deviceInfo(for: sensor.id) == nil, "control subscription failure cancels before data")
        rig.disconnect(sensor)
        try eventually("control subscription failure retries") { sensor.peripheral.state == .connecting }
        rig.discoverCharacteristics(sensor)
        rig.completeSetup(sensor, revision: 1)
        rig.acknowledge(sensor, sensor.data)
        try check(rig.states[sensor.peripheral.identifier] == .streaming, "recovered link reaches streaming")

        let missing = Sensor(id: 99, missingControl: true)
        rig.discover(missing)
        rig.discoverCharacteristics(missing)
        try check(missing.peripheral.state == .disconnecting && missing.reads.isEmpty,
                  "missing GATT characteristic cancels setup")
    }
}
