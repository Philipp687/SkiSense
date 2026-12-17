import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct SkiRecordingMetadata: Codable, Equatable {
    public let id: UUID
    public let createdAt: Date
    public let source: SkiSource
    public let label: String?
    public let deviceSettings: SkiDeviceSettings?
    public let wireVersion: UInt8
    public let formatVersion: UInt8

    public init(source: SkiSource, label: String? = nil, deviceSettings: SkiDeviceSettings? = nil,
                createdAt: Date = Date()) {
        id = UUID()
        self.createdAt = createdAt
        self.source = source
        self.label = label
        self.deviceSettings = deviceSettings
        wireVersion = SkiWire.version
        formatVersion = 1
    }
}

public struct SkiRecordingReport: Codable, Equatable {
    public enum TerminalState: String, Codable {
        case cleanEOF, partialFrame, invalidFrame, checksumFailure
    }

    public let eventCount: UInt64
    public let validByteCount: UInt64
    public let terminalState: TerminalState
    public let finalized: Bool
}

public enum SkiRecordingError: Error {
    case header, unsupportedVersion, invalidFrame, frameTooLarge, closed
    case sourceMismatch, unsafeResume, invalidExportDestination
}

// Only low-rate events use JSON. A batch frame uses a fixed binary context and the exact BLE payload.
enum SkiStoredEvent: Codable {
    case device(info: SkiDeviceInfo, epoch: SkiDeviceEpoch, at: Double)
    case calibration(epoch: SkiDeviceEpoch, value: SkiCalibration?, at: Double)
    case capture(epoch: SkiDeviceEpoch, progress: SkiCaptureProgress, at: Double)
    case clock(epoch: SkiDeviceEpoch, estimate: SkiClockEstimate, echo: Data, sentAt: Double, receivedAt: Double)
    case echo(epoch: SkiDeviceEpoch, packet: Data, sentAt: Double, receivedAt: Double)
    case settings(value: SkiDeviceSettings, at: Double)
    case gap(SkiGap)
    case issue(SkiIssue)

    init(_ event: SkiEvent) throws {
        switch event {
        case let .device(info, epoch, at): self = .device(info: info, epoch: epoch, at: at)
        case let .calibration(epoch, value, at): self = .calibration(epoch: epoch, value: value, at: at)
        case let .capture(epoch, progress, at): self = .capture(epoch: epoch, progress: progress, at: at)
        case let .clock(epoch, estimate, echo, sent, received):
            self = .clock(epoch: epoch, estimate: estimate, echo: echo, sentAt: sent, receivedAt: received)
        case let .echo(epoch, packet, sent, received):
            self = .echo(epoch: epoch, packet: packet, sentAt: sent, receivedAt: received)
        case let .settings(value, at): self = .settings(value: value, at: at)
        case let .gap(gap): self = .gap(gap)
        case let .issue(issue): self = .issue(issue)
        case .batch: throw SkiRecordingError.invalidFrame
        }
    }

    var event: SkiEvent {
        switch self {
        case let .device(info, epoch, at): return .device(info: info, epoch: epoch, at: at)
        case let .calibration(epoch, value, at): return .calibration(epoch: epoch, value: value, at: at)
        case let .capture(epoch, progress, at): return .capture(epoch: epoch, progress: progress, at: at)
        case let .clock(epoch, estimate, echo, sent, received):
            return .clock(epoch: epoch, estimate: estimate, echo: echo, sentAt: sent, receivedAt: received)
        case let .echo(epoch, packet, sent, received):
            return .echo(epoch: epoch, packet: packet, sentAt: sent, receivedAt: received)
        case let .settings(value, at): return .settings(value: value, at: at)
        case let .gap(gap): return .gap(gap)
        case let .issue(issue): return .issue(issue)
        }
    }
}

private extension SkiEvent {
    var recordingSource: SkiSource? {
        switch self {
        case let .device(_, epoch, _), let .calibration(epoch, _, _), let .capture(epoch, _, _),
             let .clock(epoch, _, _, _, _), let .echo(epoch, _, _, _):
            return epoch.source
        case let .gap(gap): return gap.epoch.source
        case let .batch(batch): return batch.source
        case .issue, .settings: return nil
        }
    }
}

private enum SkiFrame {
    static let magic = Data([0x53, 0x4b, 0x49, 0x53, 0x45, 0x4e, 0x53, 1])
    static let maxPayload = 1_048_576
    static let metadataKind: UInt8 = 0
    static let batchKind: UInt8 = 1
    static let eventKind: UInt8 = 2
    static let endKind: UInt8 = 3
    static let framingSize = 12

    enum Read {
        case payload(Data)
        case end(SkiRecordingReport.TerminalState)
    }

    static func write(_ payload: Data, to file: FileHandle) throws {
        guard !payload.isEmpty, payload.count <= maxPayload else { throw SkiRecordingError.frameTooLarge }
        var frame = Data(capacity: framingSize + payload.count)
        let length = UInt32(payload.count)
        frame.writeLittleEndian(length)
        frame.writeLittleEndian(~length)
        frame.writeLittleEndian(checksum(payload))
        frame.append(payload)
        try file.write(contentsOf: frame)
    }

    static func read(from file: FileHandle) throws -> Read {
        let header = try readBytes(framingSize, from: file)
        guard !header.isEmpty else { return .end(.cleanEOF) }
        guard header.count == framingSize else { return .end(.partialFrame) }
        let decoder = SkiBytes(header)
        let length: UInt32 = decoder.integer(0)
        let lengthComplement: UInt32 = decoder.integer(4)
        let crc: UInt32 = decoder.integer(8)
        guard length == ~lengthComplement, length > 0, length <= maxPayload else { return .end(.invalidFrame) }
        let payload = try readBytes(Int(length), from: file)
        guard payload.count == length else { return .end(.partialFrame) }
        guard checksum(payload) == crc else { return .end(.checksumFailure) }
        return .payload(payload)
    }

    static func readBytes(_ count: Int, from file: FileHandle) throws -> Data {
        guard var result = try file.read(upToCount: count) else { return Data() }
        while result.count < count {
            guard let tail = try file.read(upToCount: count - result.count), !tail.isEmpty else { break }
            result.append(tail)
        }
        return result
    }

    static func readMetadata(from file: FileHandle) throws -> SkiRecordingMetadata {
        let header = try readBytes(magic.count, from: file)
        guard header.count == magic.count, header.dropLast() == magic.dropLast() else { throw SkiRecordingError.header }
        guard header == magic else { throw SkiRecordingError.unsupportedVersion }
        guard case let .payload(frame) = try read(from: file), frame.first == metadataKind,
              let metadata = try? JSONDecoder().decode(SkiRecordingMetadata.self, from: frame.dropFirst()) else {
            throw SkiRecordingError.header
        }
        guard metadata.wireVersion == SkiWire.version, metadata.formatVersion == 1 else {
            throw SkiRecordingError.unsupportedVersion
        }
        return metadata
    }

    private static let checksumTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xedb88320)
        }
        return value
    }

    private static func checksum(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc = (crc >> 8) ^ checksumTable[Int((crc ^ UInt32(byte)) & 0xff)]
        }
        return ~crc
    }
}

private extension Data {
    mutating func writeUUID(_ id: UUID) {
        var bytes = id.uuid
        Swift.withUnsafeBytes(of: &bytes) { append(contentsOf: $0) }
    }

    mutating func writeDouble(_ value: Double) { writeLittleEndian(value.bitPattern) }
}

private extension SkiBytes {
    func uuid(_ offset: Int) -> UUID {
        UUID(uuid: (byte(offset), byte(offset + 1), byte(offset + 2), byte(offset + 3),
                    byte(offset + 4), byte(offset + 5), byte(offset + 6), byte(offset + 7),
                    byte(offset + 8), byte(offset + 9), byte(offset + 10), byte(offset + 11),
                    byte(offset + 12), byte(offset + 13), byte(offset + 14), byte(offset + 15)))
    }

    func double(_ offset: Int) -> Double { Double(bitPattern: integer(offset)) }
}

private enum SkiBatchFrame {
    static let contextSize = 59
    static let clockSize = 58

    static func encode(_ batch: SkiBatch) -> Data {
        var payload = Data(capacity: contextSize + 40 + clockSize + batch.wireData.count)
        payload.append(SkiFrame.batchKind)
        payload.writeUUID(batch.epoch.id)
        payload.writeUUID(batch.epoch.hostClockID)
        payload.writeLittleEndian(batch.hardwareID)
        payload.append(batch.source.rawValue)
        payload.writeDouble(batch.receivedAt)
        payload.writeLittleEndian(batch.firstExtendedDeviceMicroseconds)
        let flags: UInt8 = (batch.calibration == nil ? 0 : 1) | (batch.clock == nil ? 0 : 2)
        payload.append(flags)
        if let calibration = batch.calibration { payload.append(calibration.wireData) }
        if let clock = batch.clock {
            for value in [clock.rate, clock.offset, clock.roundTripSeconds, clock.residualSeconds,
                          clock.uncertaintySeconds, clock.referenceDeviceSeconds, clock.lastEchoHostTime] {
                payload.writeDouble(value)
            }
            payload.writeLittleEndian(UInt16(clock.observations))
        }
        payload.append(batch.wireData)
        return payload
    }

    static func decode(_ payload: Data) throws -> SkiBatch {
        guard payload.count >= contextSize + 32 else { throw SkiRecordingError.invalidFrame }
        let decoder = SkiBytes(payload)
        let flags = decoder.byte(58)
        let receivedAt = decoder.double(42)
        let ticks: UInt64 = decoder.integer(50)
        guard flags & 0xfc == 0, let source = SkiSource(rawValue: decoder.byte(41)),
              receivedAt.isFinite, receivedAt >= 0 else { throw SkiRecordingError.invalidFrame }
        var cursor = contextSize
        let calibration: SkiCalibration?
        if flags & 1 != 0 {
            guard payload.count >= cursor + 40 else { throw SkiRecordingError.invalidFrame }
            calibration = try SkiWire.calibration(payload.dropFirst(cursor).prefix(40))
            cursor += 40
        } else {
            calibration = nil
        }
        let clock: SkiClockEstimate?
        if flags & 2 != 0 {
            guard payload.count >= cursor + clockSize else { throw SkiRecordingError.invalidFrame }
            let values = (0..<7).map { decoder.double(cursor + $0 * 8) }
            let observations: UInt16 = decoder.integer(cursor + 56)
            guard values.allSatisfy(\.isFinite), (3...32).contains(observations),
                  (0.98...1.02).contains(values[0]), values[2...6].allSatisfy({ $0 >= 0 }) else {
                throw SkiRecordingError.invalidFrame
            }
            clock = SkiClockEstimate(rate: values[0], offset: values[1], roundTripSeconds: values[2],
                                     residualSeconds: values[3], uncertaintySeconds: values[4],
                                     referenceDeviceSeconds: values[5], lastEchoHostTime: values[6],
                                     observations: Int(observations))
            cursor += clockSize
        } else {
            clock = nil
        }
        let wireData = Data(payload.dropFirst(cursor))
        let packet = try SkiWire.data(wireData)
        let span = try timestampSpan(packet.samples)
        guard let first = packet.samples.first, UInt32(truncatingIfNeeded: ticks) == first.deviceMicroseconds,
              ticks <= UInt64.max - span else { throw SkiRecordingError.invalidFrame }
        let epoch = SkiDeviceEpoch(id: decoder.uuid(1), hostClockID: decoder.uuid(17),
                                   hardwareID: decoder.integer(33), bootID: packet.bootID,
                                   side: packet.side, source: source)
        return SkiBatch(epoch: epoch, wireData: wireData, packet: packet, receivedAt: receivedAt,
                        firstExtendedDeviceMicroseconds: ticks, calibration: calibration, clock: clock)
    }
}

public final class SkiRecordingWriter {
    public let metadata: SkiRecordingMetadata
    private var file: FileHandle?
    private let encoder = JSONEncoder()

    public init(url: URL, metadata: SkiRecordingMetadata) throws {
        self.metadata = metadata
        let handle = try skiOpenExclusive(url)
        self.file = handle
        do {
            try skiLock(handle)
            try handle.write(contentsOf: SkiFrame.magic)
            var payload = Data([SkiFrame.metadataKind])
            payload.append(try encoder.encode(metadata))
            try SkiFrame.write(payload, to: handle)
            try handle.synchronize()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    public init(resuming url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        do {
            try skiLock(handle)
            metadata = try SkiFrame.readMetadata(from: handle)
            let report = try SkiRecordingReader.scanEvents(from: handle, source: metadata.source) { _ in }
            guard !report.finalized else { throw SkiRecordingError.unsafeResume }
            switch report.terminalState {
            case .partialFrame:
                try handle.truncate(atOffset: report.validByteCount)
            case .cleanEOF:
                break
            case .invalidFrame, .checksumFailure:
                throw SkiRecordingError.unsafeResume
            }
            try handle.seek(toOffset: report.validByteCount)
            file = handle
        } catch {
            try? handle.close()
            throw error
        }
    }

    public func append(_ event: SkiEvent) throws {
        guard let file else { throw SkiRecordingError.closed }
        if let source = event.recordingSource, source != metadata.source { throw SkiRecordingError.sourceMismatch }
        let payload: Data
        if case let .batch(batch) = event {
            payload = SkiBatchFrame.encode(batch)
        } else {
            var json = Data([SkiFrame.eventKind])
            json.append(try encoder.encode(SkiStoredEvent(event)))
            payload = json
        }
        do {
            try SkiFrame.write(payload, to: file)
        } catch SkiRecordingError.frameTooLarge {
            throw SkiRecordingError.frameTooLarge
        } catch {
            try? file.close()
            self.file = nil
            throw error
        }
    }

    public func flush() throws {
        guard let file else { throw SkiRecordingError.closed }
        try file.synchronize()
    }

    public func close() throws {
        guard let file else { return }
        self.file = nil
        do {
            try SkiFrame.write(Data([SkiFrame.endKind]), to: file)
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
    }
}

public struct SkiRecordingReader {
    public let url: URL
    public let metadata: SkiRecordingMetadata

    public init(url: URL) throws {
        self.url = url
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        metadata = try SkiFrame.readMetadata(from: file)
    }

    @discardableResult
    public func scan(_ handleEvent: (SkiEvent) throws -> Void) throws -> SkiRecordingReport {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try SkiFrame.readMetadata(from: file) == metadata else { throw SkiRecordingError.header }
        return try Self.scanEvents(from: file, source: metadata.source, handleEvent)
    }

    fileprivate static func scanEvents(from file: FileHandle, source: SkiSource,
                                       _ handleEvent: (SkiEvent) throws -> Void) throws -> SkiRecordingReport {
        var offset = try file.offset()
        var count: UInt64 = 0
        let decoder = JSONDecoder()
        while true {
            switch try SkiFrame.read(from: file) {
            case let .end(state):
                return SkiRecordingReport(eventCount: count, validByteCount: offset, terminalState: state,
                                          finalized: false)
            case let .payload(payload):
                if payload == Data([SkiFrame.endKind]) {
                    offset += UInt64(payload.count + SkiFrame.framingSize)
                    let atEOF = try SkiFrame.readBytes(1, from: file).isEmpty
                    return SkiRecordingReport(eventCount: count, validByteCount: offset,
                                              terminalState: atEOF ? .cleanEOF : .invalidFrame, finalized: atEOF)
                }
                let event: SkiEvent
                do {
                    switch payload.first {
                    case SkiFrame.batchKind: event = .batch(try SkiBatchFrame.decode(payload))
                    case SkiFrame.eventKind:
                        event = try decoder.decode(SkiStoredEvent.self, from: payload.dropFirst()).event
                    default: throw SkiRecordingError.invalidFrame
                    }
                    if let origin = event.recordingSource, origin != source { throw SkiRecordingError.sourceMismatch }
                } catch {
                    return SkiRecordingReport(eventCount: count, validByteCount: offset, terminalState: .invalidFrame,
                                              finalized: false)
                }
                try handleEvent(event)
                count += 1
                offset += UInt64(payload.count + SkiFrame.framingSize)
            }
        }
    }
}

func skiOpenExclusive(_ url: URL) throws -> FileHandle {
    guard url.isFileURL else { throw SkiRecordingError.invalidExportDestination }
    let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
        guard let path else { return -1 }
        return open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    }
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}

private func skiLock(_ handle: FileHandle) throws {
    guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
