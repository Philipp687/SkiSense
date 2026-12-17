import Foundation

extension SkiRecordingReader {
    @discardableResult
    public func exportCSV(to destination: URL, redact: Bool = false) throws -> SkiRecordingReport {
        // Remap session-local epochs for joins without exposing persistent IDs.
        var epochs = [UUID:Int]()
        func identifiers(_ e: SkiDeviceEpoch) -> [String] {
            guard redact else { return epochColumns(e) }
            if epochs[e.id] == nil { epochs[e.id] = epochs.count+1 }
            return [String(describing:e.source),String(describing:e.side),"","","segment-\(epochs[e.id]!)",""]
        }
        return try writeExport(to: destination) { output in
            try output.write(
                "kind,source,side,hardware_id,boot_id,epoch,host_clock_id,sequence,device_us_raw,device_us_extended,"
                + "received_seconds,estimated_host_seconds,clock_rtt_seconds,clock_residual_seconds,"
                + "clock_uncertainty_seconds,ax_counts,ay_counts,az_counts,gx_counts,gy_counts,gz_counts,"
                + "ax_m_s2,ay_m_s2,az_m_s2,gx_rad_s,gy_rad_s,gz_rad_s,batch_temperature_raw,batch_temperature_c,"
                + "errors,calibration_bits,calibration_revision,saturated,gap_reason,missing_count,next_sequence\n"
            )
            return try scan { event in
                switch event {
                case let .batch(batch):
                    for sample in batch.samples {
                        try output.write(csvRow(batch: batch, sample: sample, identifiers: identifiers(batch.epoch)))
                    }
                case let .gap(gap):
                    let row = ["gap"] + identifiers(gap.epoch) + [csv(gap.previousSequence), "", "", csv(gap.hostTime)]
                        + Array(repeating: "", count: 22)
                        + [gap.reason.rawValue, csv(gap.missingCount), csv(gap.nextSequence)]
                    try output.write(row.joined(separator: ",") + "\n")
                default:
                    break
                }
            }
        }
    }

    @discardableResult
    public func exportMetadataJSON(to destination: URL) throws -> SkiRecordingReport {
        try writeExport(to: destination) { output in
            struct Schema: Encodable {
                let deviceTimeUnit = "microseconds"
                let hostTimeUnit = "monotonic seconds within hostClockID"
                let accelUnit = "m/s²"
                let gyroUnit = "rad/s"
                let temperatureUnit = "°C"
                let sampleFrame = "native sensor frame"
                let axes = ["x", "y", "z"]
                let accelerationPerCount = SkiWire.accelerationPerCount
                let angularVelocityPerCount = SkiWire.angularVelocityPerCount
            }

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try output.write("{\"recording\":")
            try output.write(encoder.encode(metadata))
            try output.write(",\"schema\":")
            try output.write(encoder.encode(Schema()))
            try output.write(",\"events\":[")
            var first = true
            let report = try scan { event in
                if case .batch = event { return }
                if !first { try output.write(",") }
                try output.write(encoder.encode(SkiStoredEvent(event)))
                first = false
            }
            try output.write("],\"recovery\":")
            try output.write(encoder.encode(report))
            try output.write("}\n")
            return report
        }
    }

    private func writeExport(to destination: URL,
                             _ body: (SkiExportBuffer) throws -> SkiRecordingReport) throws -> SkiRecordingReport {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".ski-export-\(UUID().uuidString)")
        let file = try skiOpenExclusive(temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let report: SkiRecordingReport
        do {
            let buffer = SkiExportBuffer(file: file)
            report = try body(buffer)
            try buffer.flush()
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return report
    }

    private func csvRow(batch: SkiBatch, sample: SkiSample, identifiers: [String]) -> String {
        let raw = sample.raw
        let quality = sample.quality
        var columns = ["sample"] + identifiers
        columns += [csv(sample.sequence), csv(raw.deviceMicroseconds), csv(sample.extendedDeviceMicroseconds),
                    csv(sample.receivedAt), csv(sample.estimatedHostTime), csv(quality.clock?.roundTripSeconds),
                    csv(quality.clock?.residualSeconds), csv(quality.clock?.bound(at: Double(sample.extendedDeviceMicroseconds)*1e-6))]
        columns += [csv(raw.ax), csv(raw.ay), csv(raw.az), csv(raw.gx), csv(raw.gy), csv(raw.gz)]
        columns += [csv(sample.acceleration?.x), csv(sample.acceleration?.y), csv(sample.acceleration?.z),
                    csv(sample.angularVelocity?.x), csv(sample.angularVelocity?.y), csv(sample.angularVelocity?.z)]
        columns += [csv(batch.packet.rawTemperature), csv(sample.temperatureCelsius), csv(quality.errors),
                    csv(quality.calibrationBits), csv(quality.calibrationRevision), quality.saturated ? "1" : "0",
                    "", "", ""]
        return columns.joined(separator: ",") + "\n"
    }

    private func epochColumns(_ epoch: SkiDeviceEpoch) -> [String] {
        [String(describing: epoch.source), String(describing: epoch.side), String(epoch.hardwareID),
         String(epoch.bootID), epoch.id.uuidString, epoch.hostClockID.uuidString]
    }
}

private func csv<T>(_ value: T?) -> String {
    value.map { String(describing: $0) } ?? ""
}

private final class SkiExportBuffer {
    private let file: FileHandle
    private var bytes = Data()

    init(file: FileHandle) { self.file = file }

    func write(_ value: String) throws { try write(Data(value.utf8)) }

    func write(_ data: Data) throws {
        bytes.append(data)
        if bytes.count >= 64 * 1024 { try flush() }
    }

    func flush() throws {
        if !bytes.isEmpty {
            try file.write(contentsOf: bytes)
            bytes.removeAll(keepingCapacity: true)
        }
    }
}
