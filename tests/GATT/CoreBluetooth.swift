// Linux test double for the conditionally compiled GATT lifecycle.
import Foundation

public enum CBManagerState { case poweredOn, poweredOff }
public enum CBPeripheralState { case disconnected, connecting, connected, disconnecting }
public enum CBCharacteristicWriteType { case withResponse }
public struct CBUUID: Hashable {
    let value: String
    public init(string: String) { value = string }
}
public struct CBCharacteristicProperties: OptionSet {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let read = Self(rawValue: 1)
    public static let write = Self(rawValue: 2)
    public static let notify = Self(rawValue: 4)
}
public class CBCharacteristic {
    public let uuid: CBUUID
    public let properties: CBCharacteristicProperties
    public var isNotifying = false
    public var value: Data?
    public init(uuid: CBUUID, properties: CBCharacteristicProperties) {
        self.uuid = uuid
        self.properties = properties
    }
}
public class CBService {
    public let uuid: CBUUID
    public let characteristics: [CBCharacteristic]?
    public init(uuid: CBUUID, characteristics: [CBCharacteristic]) {
        self.uuid = uuid
        self.characteristics = characteristics
    }
}
public protocol CBCentralManagerDelegate: AnyObject {
    func centralManagerDidUpdateState(_ central: CBCentralManager)
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber)
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral)
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?)
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?)
}
public protocol CBPeripheralDelegate: AnyObject {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?)
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?)
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?)
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?)
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?)
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService])
}
public class CBPeripheral {
    public let identifier = UUID()
    public var state = CBPeripheralState.disconnected
    public let services: [CBService]?
    public private(set) var reads: [CBUUID] = []
    public private(set) var notifyRequests: [CBUUID] = []
    public weak var delegate: CBPeripheralDelegate?
    public init(services: [CBService]) { self.services = services }
    public func discoverServices(_ serviceUUIDs: [CBUUID]?) {}
    public func discoverCharacteristics(_ characteristicUUIDs: [CBUUID]?, for service: CBService) {}
    public func readValue(for characteristic: CBCharacteristic) { reads.append(characteristic.uuid) }
    public func setNotifyValue(_ enabled: Bool, for characteristic: CBCharacteristic) {
        if enabled { notifyRequests.append(characteristic.uuid) }
    }
    public func writeValue(_ data: Data, for characteristic: CBCharacteristic, type: CBCharacteristicWriteType) {}
}
public class CBCentralManager {
    public let state = CBManagerState.poweredOn
    public let isScanning = false
    public init(delegate: CBCentralManagerDelegate?, queue: DispatchQueue?) {}
    public func scanForPeripherals(withServices serviceUUIDs: [CBUUID]?, options: [String: Any]?) {}
    public func stopScan() {}
    public func connect(_ peripheral: CBPeripheral, options: [String: Any]?) { peripheral.state = .connecting }
    public func cancelPeripheralConnection(_ peripheral: CBPeripheral) { peripheral.state = .disconnecting }
}
