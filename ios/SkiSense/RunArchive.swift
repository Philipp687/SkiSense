import Foundation

struct RunSummary: Identifiable, Codable {
    let id: String
    let date: Date
    let demo: Bool
    var duration = 0.0, count = 0, peak = 0.0, gaps = 0
}

struct AnalysisConfig: Codable {
    let mounts: [UInt64:Mount]
    let filter: String
    let version: String
}

struct AnalysisResult: Codable {
    var summary: RunSummary
    let config: AnalysisConfig
    var frames = [Frame]()
    var turns = [Turn]()
    var interrupted = false
}

final class RunArchive {
    let folder: URL
    init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    }
    func file(_ id: String,_ suffix: String) -> URL {
        folder.appendingPathComponent(id).appendingPathExtension(suffix)
    }
    private func persist<T: Encodable>(_ value: T, _ id: String, _ suffix: String) throws {
        try JSONEncoder().encode(value).write(to:file(id,suffix),options:.atomic)
    }
    func begin(demo: Bool, config: AnalysisConfig) throws -> SkiRecordingWriter {
        let metadata = SkiRecordingMetadata(source:demo ? .synthetic : .measured,label:config.version)
        let id = metadata.id.uuidString
        try persist(config,id,"config")
        return try SkiRecordingWriter(url:file(id,"ski"),metadata:metadata)
    }
    func save(_ result: AnalysisResult) throws {
        let id = result.summary.id
        try persist(result,id,"analysis.json")
        try persist(result.summary,id,"summary")
    }
    func list() throws -> [RunSummary] {
        let urls = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
        return urls.filter { $0.pathExtension == "ski" }.compactMap { url in
            let id = url.deletingPathExtension().lastPathComponent
            if let data = try? Data(contentsOf:file(id,"summary")),
               let result = try? JSONDecoder().decode(RunSummary.self,from:data) { return result }
            guard let m = try? SkiRecordingReader(url:url).metadata else { return nil }
            return RunSummary(id:id,date:m.createdAt,demo:m.source == .synthetic,gaps:1)
        }.sorted { $0.date > $1.date }
    }
    func read(_ id: String, filter: String? = nil) throws -> AnalysisResult {
        let cache = file(id,"analysis.json")
        if filter == nil, let data = try? Data(contentsOf:cache),
           let result = try? JSONDecoder().decode(AnalysisResult.self,from:data) { return result }
        let reader = try SkiRecordingReader(url:file(id,"ski"))
        let old = try JSONDecoder().decode(AnalysisConfig.self,from:Data(contentsOf:file(id,"config")))
        let config = AnalysisConfig(mounts:old.mounts,filter:filter ?? old.filter,version:"fusion-1/turn-1")
        let pipe = MotionPipeline(adaptive:config.filter == "Adaptive",mounts:config.mounts)
        var result = AnalysisResult(summary:RunSummary(id:id,date:reader.metadata.createdAt,
                                     demo:reader.metadata.source == .synthetic),config:config)
        pipe.onFrame = { frame in
            result.frames.append(frame)
            result.summary.peak = max(result.summary.peak,abs(frame.left.roll),abs(frame.right.roll))
        }
        pipe.onTurn = { result.turns.append($0) }
        var first: Double?
        let report = try reader.scan { event in
            if case let .batch(b) = event {
                if first == nil { first = b.receivedAt }
                result.summary.duration = max(result.summary.duration,b.receivedAt-(first ?? b.receivedAt))
            }
            if case .gap = event { result.summary.gaps += 1 }
            pipe.consume(event)
        }
        result.summary.count = result.turns.count
        result.interrupted = !report.finalized || report.terminalState != .cleanEOF || !FileManager.default.fileExists(atPath:file(id,"complete").path)
        if result.interrupted { result.summary.gaps += 1 }
        return result
    }
    func export(_ result: AnalysisResult, redactCSV: Bool = false) throws -> [URL] {
        let id = result.summary.id
        let reader = try SkiRecordingReader(url:file(id,"ski"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let csv = dir.appendingPathComponent("samples.csv")
        let json = dir.appendingPathComponent("metadata.json")
        let poses = dir.appendingPathComponent("analysis.json")
        _ = try reader.exportCSV(to:csv,redact:redactCSV)
        if redactCSV { return [csv] }
        _ = try reader.exportMetadataJSON(to:json)
        try JSONEncoder().encode(result).write(to:poses,options:.atomic)
        return [csv,json,poses,file(id,"ski")]
    }
}
