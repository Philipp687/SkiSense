#if canImport(CoreBluetooth)
import CoreBluetooth
import Foundation

public final class SkiCentral: NSObject {
    public enum LinkState: Equatable {
        case connecting, discovering, configuring, streaming, disconnected, blocked
    }

    public let transport: SkiTransport
    public var onState: ((CBManagerState) -> Void)?
    public var onDeviceInfo: ((SkiDeviceInfo) -> Void)?
    public var onLinkState: ((UUID, UInt64?, LinkState) -> Void)?

    private static let service = CBUUID(string: SkiWire.serviceUUID)
    private static let info = CBUUID(string: SkiWire.infoUUID)
    private static let calibration = CBUUID(string: SkiWire.calibrationUUID)
    private static let data = CBUUID(string: SkiWire.dataUUID)
    private static let control = CBUUID(string: SkiWire.controlUUID)

    private enum Command {
        case side(SkiSide)
        case capture(SkiCalibrationFace)
        case echo(UInt8)
    }

    private final class Link {
        let peripheral: CBPeripheral
        var state = LinkState.disconnected
        var info: SkiDeviceInfo?
        var infoPacket: Data?
        var calibrationPacket: Data?
        var characteristics: [CBUUID: CBCharacteristic] = [:]
        var registered = false
        var deadline: Double?
        var retryAt = 0.0
        var retryCount = 0
        var cancelled = false
        var terminalBlock = false
        var nextInfoReadAt = 0.0
        var dataNotifyRequested = false
        var controlNotifyRequested = false
        var infoNotifyRequested = false
        var calibrationDeadline: Double?
        var calibrationInFlight = false
        var repeatCalibrationRead = false
        var calibrationRetryAt: Double?
        var calibrationBits: UInt8?
        var write: (command: Command, deadline: Double)?
        var pendingEcho: (token: UInt8, sent: Double)?
        var nextToken: UInt8 = 0
        var nextSyncAt = 0.0
        var role: (side: SkiSide, deadline: Double, nextRead: Double)?
        var capture: (face: SkiCalibrationFace, deadline: Double)?

        init(_ peripheral: CBPeripheral) { self.peripheral = peripheral }

        func reset() {
            info = nil
            infoPacket = nil
            calibrationPacket = nil
            characteristics.removeAll()
            deadline = nil
            registered = false
            cancelled = false
            terminalBlock = false
            nextInfoReadAt = 0
            dataNotifyRequested = false
            controlNotifyRequested = false
            infoNotifyRequested = false
            calibrationDeadline = nil
            calibrationInFlight = false
            repeatCalibrationRead = false
            calibrationRetryAt = nil
            calibrationBits = nil
            write = nil
            pendingEcho = nil
            nextSyncAt = 0
            role = nil
            capture = nil
        }
    }

    private lazy var manager = CBCentralManager(delegate: self, queue: .main)
    private var links: [UUID: Link] = [:]
    private var running = false
    private var timer: DispatchSourceTimer?

    public init(transport: SkiTransport = SkiTransport()) {
        self.transport = transport
        super.init()
    }

    public func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !running else { return }
        running = true
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
        if manager.state == .poweredOn { scan() }
    }

    public func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard running else { return }
        running = false
        timer?.cancel()
        timer = nil
        manager.stopScan()
        for link in Array(links.values) {
            if link.peripheral.state == .disconnected {
                end(link)
                links.removeValue(forKey: link.peripheral.identifier)
            } else {
                cancel(link)
            }
        }
    }

    public func setSettings(_ settings: SkiDeviceSettings) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        try transport.setSettings(settings, at: SkiTransport.monotonicNow)
        reconcileAdmissions()
    }

    public func setSide(_ side: SkiSide, for hardwareID: UInt64) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        let link = try link(for: hardwareID)
        guard link.info?.side != side else { return }
        guard transport.settings.permits(hardwareID, on: side) else { throw SkiError.settingsConflict }
        guard side == .unassigned || !links.values.contains(where: {
            $0.registered && $0.info?.hardwareID != hardwareID && $0.info?.side == side
        }) else { throw SkiError.sideConflict }
        let now = SkiTransport.monotonicNow
        try write(.side(side), to: link, at: now)
        link.role = (side, now + 8, now + 0.75)
    }

    public func capture(_ face: SkiCalibrationFace, for hardwareID: UInt64) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        let link = try link(for: hardwareID)
        guard link.registered else { throw SkiError.sideConflict }
        let now = SkiTransport.monotonicNow
        try write(.capture(face), to: link, at: now)
        link.capture = (face, now + 60)
        link.calibrationPacket = nil
        transport.invalidateCalibration(for: hardwareID, at: now)
    }

    public func refreshCalibration(for hardwareID: UInt64) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        let link = try link(for: hardwareID)
        guard link.capture == nil else { throw SkiError.busy }
        readCalibration(link)
    }

    private func scan() {
        guard running, manager.state == .poweredOn, !manager.isScanning else { return }
        manager.scanForPeripherals(withServices: [Self.service], options: nil)
    }

    private func link(for id: UInt64) throws -> Link {
        guard running, let link = links.values.first(where: { $0.info?.hardwareID == id && !$0.cancelled })
        else { throw SkiError.unknownDevice }
        return link
    }

    private func currentLink(for peripheral: CBPeripheral) -> Link? {
        guard running, let link = links[peripheral.identifier],
              link.peripheral === peripheral, !link.cancelled else { return nil }
        return link
    }

    private func state(_ value: LinkState, for link: Link) {
        guard link.state != value else { return }
        link.state = value
        onLinkState?(link.peripheral.identifier, link.info?.hardwareID, value)
    }

    private func begin(_ link: Link, now: Double) {
        guard running, manager.state == .poweredOn, !link.cancelled,
              link.state == .disconnected, link.peripheral.state == .disconnected else { return }
        link.reset()
        link.deadline = now + 12
        manager.connect(link.peripheral, options: nil)
        state(.connecting, for: link)
    }

    private func end(_ link: Link) {
        if link.registered, let id = link.info?.hardwareID {
            link.registered = false
            transport.disconnect(deviceID: id, at: SkiTransport.monotonicNow)
        }
        state(.disconnected, for: link)
        link.reset()
    }

    private func cancel(_ link: Link) {
        guard !link.cancelled else { return }
        link.cancelled = true
        link.deadline = nil
        manager.cancelPeripheralConnection(link.peripheral)
        if link.registered, let id = link.info?.hardwareID {
            link.registered = false
            transport.disconnect(deviceID: id, at: SkiTransport.monotonicNow)
        }
        state(.disconnected, for: link)
    }

    private func retry(_ link: Link, error: Error?) {
        if let error, !link.cancelled { issue(error, on: link) }
        end(link)
        if running {
            link.retryCount = min(5, link.retryCount + 1)
            link.retryAt = SkiTransport.monotonicNow + pow(2, Double(link.retryCount - 1))
            reconcileAdmissions()
        } else {
            links.removeValue(forKey: link.peripheral.identifier)
        }
    }

    private func issue(_ error: Error, on link: Link, packet: Data? = nil, detail: String? = nil) {
        transport.report(error, deviceID: link.info?.hardwareID, packet: packet,
                         at: SkiTransport.monotonicNow, detail: detail)
    }

    private func readInfo(_ link: Link) {
        let now = SkiTransport.monotonicNow
        guard now >= link.nextInfoReadAt, let characteristic = link.characteristics[Self.info] else { return }
        link.nextInfoReadAt = now + 0.5
        link.peripheral.readValue(for: characteristic)
    }

    private func readCalibration(_ link: Link, repeatIfBusy: Bool = false) {
        guard let characteristic = link.characteristics[Self.calibration], link.capture == nil else { return }
        if link.calibrationInFlight {
            if repeatIfBusy { link.repeatCalibrationRead = true }
            return
        }
        link.calibrationRetryAt = nil
        link.calibrationDeadline = SkiTransport.monotonicNow + 5
        link.calibrationInFlight = true
        link.peripheral.readValue(for: characteristic)
    }

    private func reconcileAdmissions() {
        for link in Array(links.values) where !link.cancelled && !link.terminalBlock && link.info != nil {
            if link.registered, let id = link.info?.hardwareID, transport.deviceInfo(for: id) == nil {
                link.registered = false
            }
            configure(link)
        }
    }

    private func configure(_ link: Link) {
        guard !link.cancelled, !link.terminalBlock, let info = link.info,
              let infoPacket = link.infoPacket, let calibration = link.calibrationPacket,
              let infoCharacteristic = link.characteristics[Self.info],
              let control = link.characteristics[Self.control], let data = link.characteristics[Self.data] else { return }
        if !link.infoNotifyRequested {
            link.infoNotifyRequested = true
            link.peripheral.setNotifyValue(true, for: infoCharacteristic)
        }
        if !link.controlNotifyRequested {
            link.controlNotifyRequested = true
            link.peripheral.setNotifyValue(true, for: control)
        }
        guard control.isNotifying, infoCharacteristic.isNotifying else { return }
        if !link.registered {
            do {
                try transport.connect(info: infoPacket, calibration: calibration, source: .measured,
                                      at: SkiTransport.monotonicNow)
                link.registered = true
            } catch {
                link.deadline = nil
                if data.isNotifying {
                    link.dataNotifyRequested = false
                    link.peripheral.setNotifyValue(false, for: data)
                }
                state(.blocked, for: link)
                return
            }
        }
        if info.side == .unassigned {
            if data.isNotifying {
                link.dataNotifyRequested = false
                link.peripheral.setNotifyValue(false, for: data)
            }
            link.deadline = nil
            state(.configuring, for: link)
        } else if data.isNotifying {
            link.deadline = nil
            link.retryCount = 0
            state(.streaming, for: link)
        } else if !link.dataNotifyRequested {
            link.dataNotifyRequested = true
            link.deadline = SkiTransport.monotonicNow + 8
            link.peripheral.setNotifyValue(true, for: data)
        }
    }

    private func write(_ command: Command, to link: Link, at now: Double) throws {
        guard let control = link.characteristics[Self.control], control.isNotifying else { throw SkiError.control }
        guard link.write == nil, link.role == nil, link.capture == nil else { throw SkiError.busy }
        let payload: Data
        switch command {
        case let .side(side): payload = Data([1, side.rawValue])
        case let .capture(face): payload = Data([3, face.rawValue])
        case let .echo(token): payload = Data([2, token])
        }
        link.write = (command, now + 5)
        link.peripheral.writeValue(payload, for: control, type: .withResponse)
    }

    private func tick() {
        guard running, manager.state == .poweredOn else { return }
        let now = SkiTransport.monotonicNow
        for link in Array(links.values) where !link.cancelled {
            if link.state == .disconnected {
                if now >= link.retryAt { begin(link, now: now) }
                continue
            }
            if let deadline = link.calibrationDeadline, now >= deadline {
                // Core Bluetooth has no calibration read ID. Reconnect rather than
                // accepting a delayed response as the next request's snapshot.
                issue(SkiError.timeout, on: link, detail: "Calibration read timed out")
                cancel(link)
                continue
            }
            if link.deadline.map({ now >= $0 }) == true || link.write.map({ now >= $0.deadline }) == true {
                issue(SkiError.timeout, on: link, detail: "Bluetooth setup or ATT write timed out")
                cancel(link)
                continue
            }
            if let role = link.role, now >= role.nextRead {
                if now >= role.deadline {
                    link.role = nil
                    issue(SkiError.timeout, on: link, detail: "Role write was not confirmed by device info")
                } else {
                    link.role?.nextRead = now + 0.75
                }
                readInfo(link)
            }
            if let capture = link.capture, now >= capture.deadline {
                link.capture = nil
                issue(SkiError.timeout, on: link, detail: "Calibration capture timed out")
                readInfo(link)
                readCalibration(link, repeatIfBusy: true)
            }
            if let retryAt = link.calibrationRetryAt, now >= retryAt, link.capture == nil {
                readCalibration(link, repeatIfBusy: true)
            }
            if let echo = link.pendingEcho, now - echo.sent >= 2 {
                link.pendingEcho = nil
                issue(SkiError.timeout, on: link, detail: "Clock echo timed out")
            }
            guard link.state == .streaming, link.registered, link.pendingEcho == nil,
                  link.write == nil, link.role == nil, link.capture == nil, now >= link.nextSyncAt else { continue }
            link.nextToken &+= 1
            let token = link.nextToken
            do {
                try write(.echo(token), to: link, at: now)
                link.pendingEcho = (token, now)
                link.nextSyncAt = now + 2
            } catch {
                issue(error, on: link)
                link.nextSyncAt = now + 2
            }
        }
    }

    private func receivedInfo(_ packet: Data, on link: Link, at now: Double) throws {
        let info = try SkiWire.info(packet)
        let previous = link.info
        guard previous.map({ $0.hardwareID == info.hardwareID }) ?? true,
              !links.values.contains(where: {
                  $0 !== link && !$0.cancelled && !$0.terminalBlock && $0.info?.hardwareID == info.hardwareID
              }) else {
            link.terminalBlock = true
            throw SkiError.unknownDevice
        }
        link.info = info
        link.infoPacket = packet
        let changedTag = link.calibrationBits != info.calibrationBits
        link.calibrationBits = info.calibrationBits

        let epochChanged = previous.map { $0.bootID != info.bootID || $0.side != info.side } ?? false
        if epochChanged {
            link.pendingEcho = nil
            link.capture = nil
            link.nextSyncAt = now
        }
        if link.role?.side == info.side { link.role = nil }
        if link.registered {
            do {
                try transport.updateInfo(packet, from: info.hardwareID, at: now)
            } catch {
                link.registered = transport.deviceInfo(for: info.hardwareID) != nil
            }
        }
        if epochChanged || changedTag || link.calibrationPacket == nil {
            link.calibrationPacket = nil
            readCalibration(link, repeatIfBusy: epochChanged || changedTag)
        }
        onDeviceInfo?(info)
    }

    private func receivedCalibration(_ packet: Data, on link: Link, at now: Double) throws {
        link.calibrationInFlight = false
        link.calibrationDeadline = nil
        if link.repeatCalibrationRead {
            link.repeatCalibrationRead = false
            readCalibration(link)
            return
        }
        guard link.capture == nil else { return }
        let coefficients = try SkiWire.calibration(packet)
        guard let bits = link.calibrationBits, coefficients.revision & 31 == UInt32(bits >> 3) else {
            link.calibrationPacket = nil
            link.calibrationRetryAt = now + 1
            readInfo(link)
            return
        }
        link.calibrationPacket = packet
        if link.registered, let id = link.info?.hardwareID {
            try transport.updateCalibration(packet, from: id, at: now)
        }
        configure(link)
    }

    private func receivedControl(_ packet: Data, on link: Link, at now: Double) {
        guard link.registered, let id = link.info?.hardwareID else { return }
        do {
            switch packet.first {
            case 2:
                let echo = try SkiWire.echo(packet)
                guard let pending = link.pendingEcho, pending.token == echo.token else { throw SkiError.outOfOrder }
                link.pendingEcho = nil
                try? transport.receiveEcho(packet, from: id, sentAt: pending.sent, receivedAt: now)
            case 3:
                let progress = try SkiWire.capture(packet)
                guard link.capture?.face == progress.face else { throw SkiError.outOfOrder }
                try? transport.receiveCapture(packet, from: id, at: now)
                if progress.status != .running {
                    link.capture = nil
                    readInfo(link)
                    readCalibration(link, repeatIfBusy: true)
                }
            default:
                throw SkiError.control
            }
        } catch {
            issue(error, on: link, packet: packet)
        }
    }
}

extension SkiCentral: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onState?(central.state)
        guard central.state == .poweredOn else {
            for link in Array(links.values) { end(link) }
            links.removeAll()
            return
        }
        scan()
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard running else { return }
        let link = links[peripheral.identifier] ?? Link(peripheral)
        links[peripheral.identifier] = link
        let now = SkiTransport.monotonicNow
        if now >= link.retryAt { begin(link, now: now) }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let link = currentLink(for: peripheral) else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        link.deadline = SkiTransport.monotonicNow + 12
        peripheral.delegate = self
        peripheral.discoverServices([Self.service])
        state(.discovering, for: link)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard let link = links[peripheral.identifier], peripheral === link.peripheral else { return }
        retry(link, error: error ?? SkiError.bluetooth)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                               error: Error?) {
        guard let link = links[peripheral.identifier], peripheral === link.peripheral else { return }
        retry(link, error: error)
    }
}

extension SkiCentral: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let link = currentLink(for: peripheral) else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            issue(error ?? SkiError.bluetooth, on: link, detail: "Telemetry service discovery failed")
            cancel(link)
            return
        }
        peripheral.discoverCharacteristics([Self.info, Self.calibration, Self.control, Self.data], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let link = currentLink(for: peripheral), service.uuid == Self.service else { return }
        for characteristic in service.characteristics ?? [] {
            link.characteristics[characteristic.uuid] = characteristic
        }
        guard error == nil, link.characteristics[Self.info]?.properties.contains([.read, .notify]) == true,
              link.characteristics[Self.calibration]?.properties.contains(.read) == true,
              link.characteristics[Self.control]?.properties.contains([.write, .notify]) == true,
              link.characteristics[Self.data]?.properties.contains(.notify) == true else {
            issue(error ?? SkiError.bluetooth, on: link, detail: "Required GATT characteristics unavailable")
            cancel(link)
            return
        }
        readInfo(link)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard let link = currentLink(for: peripheral), link.characteristics[characteristic.uuid] === characteristic else {
            return
        }
        if let error {
            issue(error, on: link)
            cancel(link)
            return
        }
        if characteristic.uuid == Self.data, !characteristic.isNotifying {
            link.dataNotifyRequested = false
        }
        if link.state != .blocked { configure(link) }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                           error: Error?) {
        let now = SkiTransport.monotonicNow
        guard let link = currentLink(for: peripheral), link.characteristics[characteristic.uuid] === characteristic else {
            return
        }
        guard error == nil, let packet = characteristic.value else {
            if characteristic.uuid == Self.calibration {
                link.calibrationInFlight = false
                link.calibrationDeadline = nil
                link.repeatCalibrationRead = false
                if link.calibrationPacket == nil { link.calibrationRetryAt = now + 2 }
            }
            issue(error ?? SkiError.bluetooth, on: link)
            return
        }
        do {
            switch characteristic.uuid {
            case Self.info:
                try receivedInfo(packet, on: link, at: now)
            case Self.calibration:
                try receivedCalibration(packet, on: link, at: now)
            case Self.control:
                receivedControl(packet, on: link, at: now)
            case Self.data:
                guard link.registered, let id = link.info?.hardwareID else { return }
                do {
                    try transport.receive(data: packet, from: id, at: now)
                    let bits = SkiBytes(packet).byte(14)
                    if bits != link.calibrationBits {
                        link.calibrationBits = bits
                        link.calibrationPacket = nil
                        readCalibration(link, repeatIfBusy: true)
                    }
                } catch SkiError.boot {
                    readInfo(link)
                } catch SkiError.side {
                    readInfo(link)
                } catch SkiError.unknownDevice {
                    reconcileAdmissions()
                } catch {
                    // The portable decoder emits issues with the rejected bytes.
                }
            default:
                break
            }
        } catch {
            issue(error, on: link, packet: packet)
            if characteristic.uuid == Self.calibration && link.calibrationPacket == nil {
                link.calibrationRetryAt = now + 2
            }
            if link.terminalBlock { cancel(link) }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard let link = currentLink(for: peripheral), characteristic.uuid == Self.control,
              link.characteristics[Self.control] === characteristic, let pending = link.write else { return }
        link.write = nil
        if let error {
            issue(error, on: link)
            switch pending.command {
            case .side: link.role = nil
            case .capture:
                link.capture = nil
                readInfo(link)
                readCalibration(link, repeatIfBusy: true)
            case .echo: link.pendingEcho = nil
            }
        } else if case .side = pending.command {
            readInfo(link)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard let link = currentLink(for: peripheral),
              invalidatedServices.contains(where: { $0.uuid == Self.service }) else { return }
        cancel(link)
    }
}
#endif
