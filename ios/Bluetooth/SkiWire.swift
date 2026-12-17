import Foundation

public enum SkiSide: UInt8, Codable, Hashable {
    case unassigned = 0, left, right
}

public enum SkiSource: UInt8, Codable {
    case measured = 1, synthetic
}

public enum SkiCalibrationFace: UInt8, Codable {
    case positiveX = 0, negativeX, positiveY, negativeY, positiveZ, negativeZ, diagonal, gyro
}

public enum SkiError: String, Error, Codable {
    case length, version, side, count, reserved, boot, calibration, control
    case invalidTime, unknownDevice, sideConflict, settingsConflict, duplicate, outOfOrder
    case clockDiscontinuity, bluetooth, timeout, busy
}

public struct SkiDeviceInfo: Codable, Equatable {
    public let side: SkiSide
    public let firmwareMajor: UInt8
    public let firmwareMinor: UInt8
    public let hardwareID: UInt64
    public let bootID: UInt32
    public let batteryMillivolts: UInt16?
    public let calibrationBits: UInt8
    public let errors: UInt8
}

public struct SkiVector: Codable, Equatable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }
}

public struct SkiCalibration: Codable, Equatable {
    public let accelerometerBias: SkiVector
    public let accelerometerScale: SkiVector
    public let gyroscopeBias: SkiVector
    public let revision: UInt32

    var wireData: Data {
        var data = Data()
        for vector in [accelerometerBias, accelerometerScale, gyroscopeBias] {
            for value in [vector.x, vector.y, vector.z] {
                data.writeLittleEndian(Float(value).bitPattern)
            }
        }
        data.writeLittleEndian(revision)
        return data
    }
}

public struct SkiRawSample: Equatable {
    public let deviceMicroseconds: UInt32
    public let ax, ay, az, gx, gy, gz: Int16

    public var isSaturated: Bool {
        [ax, ay, az, gx, gy, gz].contains { $0 == .min || $0 == .max }
    }
}

public struct SkiDataPacket: Equatable {
    public let side: SkiSide
    public let bootID: UInt32
    public let firstSequence: UInt32
    public let rawTemperature: Int16
    public let calibrationBits: UInt8
    public let errors: UInt8
    public let samples: [SkiRawSample]

    public var temperatureCelsius: Double? {
        rawTemperature == .min ? nil : 25 + Double(rawTemperature) / 256
    }
}

public struct SkiEcho: Equatable {
    public let token: UInt8
    public let deviceMicroseconds: UInt32
}

public struct SkiCaptureProgress: Codable, Equatable {
    public enum Status: UInt8, Codable {
        case running = 0, complete, failed
    }

    public let face: SkiCalibrationFace
    public let percent: UInt8
    public let status: Status
}

public enum SkiWire {
    public static let version: UInt8 = 1
    public static let serviceUUID = "79310000-9B72-4C41-82A1-518976AD0100"
    public static let dataUUID = "79310001-9B72-4C41-82A1-518976AD0100"
    public static let infoUUID = "79310002-9B72-4C41-82A1-518976AD0100"
    public static let controlUUID = "79310003-9B72-4C41-82A1-518976AD0100"
    public static let calibrationUUID = "79310004-9B72-4C41-82A1-518976AD0100"
    public static let accelerationPerCount = 0.000488 * 9.80665
    public static let angularVelocityPerCount = 0.070 * Double.pi / 180

    public static func info(_ data: Data) throws -> SkiDeviceInfo {
        guard data.count == 20 else { throw SkiError.length }
        let decoder = SkiBytes(data)
        guard decoder.byte(0) == version else { throw SkiError.version }
        guard let side = SkiSide(rawValue: decoder.byte(1)) else { throw SkiError.side }
        let battery: UInt16 = decoder.integer(16)
        return SkiDeviceInfo(side: side, firmwareMajor: decoder.byte(2), firmwareMinor: decoder.byte(3),
                             hardwareID: decoder.integer(4), bootID: decoder.integer(12),
                             batteryMillivolts: battery == 0 ? nil : battery,
                             calibrationBits: decoder.byte(18), errors: decoder.byte(19))
    }

    public static func calibration(_ data: Data) throws -> SkiCalibration {
        guard data.count == 40 else { throw SkiError.length }
        let decoder = SkiBytes(data)
        let values = (0..<9).map { Double(Float(bitPattern: decoder.integer($0 * 4))) }
        guard values.allSatisfy(\.isFinite), values[3...5].allSatisfy({ $0 > 0 }) else {
            throw SkiError.calibration
        }
        return SkiCalibration(
            accelerometerBias: SkiVector(x: values[0], y: values[1], z: values[2]),
            accelerometerScale: SkiVector(x: values[3], y: values[4], z: values[5]),
            gyroscopeBias: SkiVector(x: values[6], y: values[7], z: values[8]),
            revision: decoder.integer(36))
    }

    public static func data(_ data: Data) throws -> SkiDataPacket {
        guard data.count >= 16 else { throw SkiError.length }
        let decoder = SkiBytes(data)
        guard decoder.byte(0) == version else { throw SkiError.version }
        guard let side = SkiSide(rawValue: decoder.byte(1)), side != .unassigned else {
            throw SkiError.side
        }
        let count = Int(decoder.byte(2))
        guard (1...10).contains(count) else { throw SkiError.count }
        guard data.count == 16 + 16 * count else { throw SkiError.length }
        guard decoder.byte(15) == 0 else { throw SkiError.reserved }

        let samples = (0..<count).map { index -> SkiRawSample in
            let offset = 16 + 16 * index
            return SkiRawSample(deviceMicroseconds: decoder.integer(offset),
                                ax: decoder.integer(offset + 4), ay: decoder.integer(offset + 6),
                                az: decoder.integer(offset + 8), gx: decoder.integer(offset + 10),
                                gy: decoder.integer(offset + 12), gz: decoder.integer(offset + 14))
        }
        return SkiDataPacket(side: side, bootID: decoder.integer(4), firstSequence: decoder.integer(8),
                             rawTemperature: decoder.integer(12), calibrationBits: decoder.byte(14),
                             errors: decoder.byte(3), samples: samples)
    }

    public static func echo(_ data: Data) throws -> SkiEcho {
        guard data.count == 6 else { throw SkiError.length }
        let decoder = SkiBytes(data)
        guard decoder.byte(0) == 2 else { throw SkiError.control }
        return SkiEcho(token: decoder.byte(1), deviceMicroseconds: decoder.integer(2))
    }

    public static func capture(_ data: Data) throws -> SkiCaptureProgress {
        guard data.count == 4 else { throw SkiError.length }
        let decoder = SkiBytes(data)
        guard decoder.byte(0) == 3, let face = SkiCalibrationFace(rawValue: decoder.byte(1)),
              decoder.byte(2) <= 100, let status = SkiCaptureProgress.Status(rawValue: decoder.byte(3))
        else { throw SkiError.control }
        return SkiCaptureProgress(face: face, percent: decoder.byte(2), status: status)
    }
}

struct SkiBytes {
    let data: Data

    init(_ data: Data) { self.data = data }

    func byte(_ offset: Int) -> UInt8 { data[data.startIndex + offset] }

    func integer<T: FixedWidthInteger>(_ offset: Int) -> T {
        var value: T = 0
        let start = data.startIndex + offset
        _ = withUnsafeMutableBytes(of: &value) { buffer in
            data.copyBytes(to: buffer, from: start..<(start + buffer.count))
        }
        return T(littleEndian: value)
    }
}

extension Data {
    mutating func writeLittleEndian<T: FixedWidthInteger>(_ number: T) {
        var value = number.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}

func skiForwardDelta(_ next: UInt32, from previous: UInt32) -> UInt32? {
    let delta = next &- previous
    return delta > 0 && delta < 0x80000000 ? delta : nil
}
