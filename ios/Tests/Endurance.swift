import Foundation

/// Exercise the real binary writer and streaming reader across two tick wraps.
@main enum Endurance {
    static func main() throws {
        let duration = 75 * 60
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = try RunArchive(folder:folder)
        defer { try? FileManager.default.removeItem(at:folder) }
        let writer = try archive.begin(demo:true,config:AnalysisConfig(mounts:DemoLink.mounts,
                                        filter:"Adaptive",version:"fusion-1/turn-1"))
        let link = SkiTransport()
        let source = DemoLink(link,start:100)
        var problem: Error?
        var received = 0
        link.onEvent = { event in
            do { try writer.append(event) } catch { problem = error }
            if case .batch(let b) = event { received += b.packet.samples.count }
        }
        try source.connect()
        for second in 1...duration {
            try source.advance(until:Double(second+100))
            if let error = problem { throw error }
            if second.isMultiple(of:60) { try writer.flush() }
        }
        try writer.close()
        let reader = try SkiRecordingReader(url:archive.file(writer.metadata.id.uuidString,"ski"))
        var next = [SkiSide:UInt32]()
        var previous = [SkiSide:UInt64]()
        var maxError = 0.0, mapped = 0
        let report = try reader.scan { event in
            switch event {
            case .batch(let batch):
                for s in batch.samples {
                    precondition(s.sequence == next[batch.side,default:0])
                    next[batch.side,default:0] += 1
                    precondition(s.extendedDeviceMicroseconds > previous[batch.side,default:0])
                    previous[batch.side] = s.extendedDeviceMicroseconds
                    if let t = s.estimatedHostTime {
                        mapped += 1
                        maxError = max(maxError,abs(t-(100.002+Double(s.sequence)/208)))
                    }
                }
            case .gap, .issue: fatalError("unexpected interruption")
            default: break
            }
        }
        precondition(received == duration*416 && report.finalized)
        precondition(next[.left] == UInt32(duration*208) && next[.right] == next[.left])
        precondition(maxError<0.00001 && mapped>received-1000)
        print("PASS 75 synthetic minutes, samples",received,"mapped",mapped,"max ideal clock error s",maxError,
              "bytes",report.validByteCount)
    }
}
