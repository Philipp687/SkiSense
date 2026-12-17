import Foundation
#if canImport(Combine)
import Combine
#endif

struct Instrument: Identifiable {
    let id: UInt64
    var side: SkiSide = .unassigned
    var battery: Int?
    var firmware = "—", quality = "Awaiting sync", progress = "", calibration = "Required", live = "—"
    var hz = 0.0, loss = 0
    var completedFace: SkiCalibrationFace?
    var mountStep = 0
    var mounted = false, connected = false
}

final class SkiStore: ObservableObject {
    @Published var demo = true {
        didSet {
            guard demo != oldValue else { return }
            disconnect()
            devices = []
            if !demo { scan() }
        }
    }
    @Published var redactCSV = UserDefaults.standard.bool(forKey:"redactCSV") {
        didSet {
            UserDefaults.standard.set(redactCSV,forKey:"redactCSV")
            exports = []
            exportRequest = UUID()
        }
    }
    private var exportRequest = UUID()
    @Published var filter = "Adaptive"
    @Published private(set) var recording = false
    @Published private(set) var paused = false
    @Published private(set) var elapsed = 0.0
    @Published private(set) var message = "Start a simulation or connect two sensors"
    @Published private(set) var devices = [Instrument]()
    @Published private(set) var frames = [Frame]()
    @Published private(set) var turns = [Turn]()
    @Published private(set) var history = [RunSummary]()
    @Published private(set) var selected: RunSummary?
    @Published private(set) var exports = [URL]()
    private var archive: RunArchive?
    private var writer: SkiRecordingWriter?
    private var motion: MotionPipeline?
    private let link = SkiTransport()
    private var simulator: DemoLink?
    private var central: SkiCentral?
    private var mounts = [UInt64:Mount]()
    private var levels = [UInt64:V]()
    private var quiet = [UInt64:[V]]()
    private var solo = [UInt64:SoloTracker]()
    private var lastSeen = [UInt64:Double]()
    private var snapshots = [UInt64:SkiEvent]()
    private var freshPair = 0.0
    private var startTime = 0.0, lastFlush = 0.0
    private var timer: Timer?
    private var job = UUID()
    private var result: AnalysisResult?
    private var now: Double { SkiTransport.monotonicNow }

    init(folder: URL? = nil) {
        do {
            let base = try folder ?? FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,
                                                               appropriateFor:nil,create:true).appendingPathComponent("Runs")
            archive = try RunArchive(folder:base)
            history = try archive?.list() ?? []
            if let data = UserDefaults.standard.data(forKey:"mounts") {
                mounts = try JSONDecoder().decode([UInt64:Mount].self,from:data)
            }
        } catch { message = "Storage error · \(error)" }
        link.onEvent = { [weak self] in self?.consume($0) }
        timer = Timer.scheduledTimer(withTimeInterval:0.05,repeats:true) { [weak self] _ in self?.tick() }
    }
    deinit { timer?.invalidate() }

    func scan() {
        guard !demo else {
            for id: UInt64 in [1,2] {
                edit(id) { d in
                    d.side = id == 1 ? .left : .right
                    d.connected = true
                    d.battery = 4030-Int(id)*45
                    d.firmware = "Demo 1.0"
                    d.mounted = true
                    d.calibration = "Synthetic"
                }
            }
            message = "Simulated sensors · start to stream"
            return
        }
        if central == nil {
            central = SkiCentral(transport:link)
            central?.onDeviceInfo = { [weak self] info in
                self?.edit(info.hardwareID) { d in
                    d.side = info.side
                    d.connected = true
                    d.battery = info.batteryMillivolts.map(Int.init)
                    d.firmware = "\(info.firmwareMajor).\(info.firmwareMinor)"
                }
            }
            central?.onLinkState = { [weak self] _,id,state in
                guard let id, state == .blocked || state == .disconnected else { return }
                self?.edit(id) { device in
                    device.connected = false
                    device.live = "—"
                    device.quality = state == .blocked ? "Link conflict" : "Disconnected"
                }
            }
            central?.onState = { [weak self] state in self?.message = "Bluetooth · \(state)" }
        }
        central?.start()
    }
    func disconnect() {
        central?.stop()
        central = nil
        for d in devices {
            link.disconnect(deviceID:d.id,at:now)
            edit(d.id) { $0.connected = false; $0.live = "—" }
        }
        snapshots.removeAll()
        quiet.removeAll()
        levels.removeAll()
        lastSeen.removeAll()
        solo.removeAll()
    }
    func assign(_ id: UInt64,_ side: SkiSide) {
        guard !recording else { return }
        if demo { message = "Demo sides are fixed"; return }
        do { try central?.setSide(side,for:id) } catch { message = "Assignment · \(error)" }
    }
    func capture(_ id: UInt64,_ face: SkiCalibrationFace) {
        guard !recording else { return }
        edit(id) { $0.completedFace = nil; $0.progress = "Waiting" }
        if demo {
            edit(id) { $0.completedFace = face; $0.progress = "Simulated \(face) · 100%" }
            return
        }
        do { try central?.capture(face,for:id) } catch { message = "Capture · \(error)" }
    }
    func mount(_ id: UInt64,_ tilted: Bool) {
        edit(id) { $0.mountStep = 0 }
        if demo { edit(id) { $0.mountStep = tilted ? 2 : 1 }; message = tilted ? "Simulated alignment saved" : "Simulated level saved"; return }
        guard !recording, let values = quiet[id],values.count >= 104,
              now-(lastSeen[id] ?? 0)<0.4 else { message = "Hold still for at least half a second"; return }
        let mean = values.reduce(V.zero,+)/Double(values.count)
        guard values.allSatisfy({norm($0-mean)<0.25}) else { message = "Movement detected · retry"; return }
        if !tilted {
            levels[id] = mean
            edit(id) { $0.mountStep = 1 }
            message = "Level saved · raise toes 25–45° without rolling"
        } else if let level = levels[id], let mount = Mount(level:level,raised:mean) {
            mounts[id] = mount
            edit(id) { $0.mountStep = 2 }
            levels[id] = nil
            saveMount(id)
        } else { message = "Retry level and raised captures" }
    }
    func clearMount(_ id: UInt64) {
        guard !recording else { return }
        mounts[id] = nil
        levels[id] = nil
        saveMount(id)
    }
    private func saveMount(_ id: UInt64) {
        solo[id] = nil
        do {
            UserDefaults.standard.set(try JSONEncoder().encode(mounts),forKey:"mounts")
            edit(id) { $0.mounted = mounts[id] != nil }
            message = mounts[id] == nil ? "Alignment removed" : "Alignment saved"
        } catch { message = "Mount error · \(error)" }
    }
    private func edit(_ id: UInt64,_ update: (inout Instrument)->Void) {
        var item = devices.first { $0.id == id } ?? Instrument(id:id)
        update(&item)
        if let index = devices.firstIndex(where:{ $0.id == id }) { devices[index] = item }
        else { devices.append(item) }
    }
    private func consume(_ e: SkiEvent) {
        if recording && !paused {
            do {
                try writer?.append(e)
                motion?.consume(e)
            } catch { fail(error); return }
        }
        switch e {
        case let .device(info,epoch,_):
            snapshots[info.hardwareID] = e
            edit(info.hardwareID) { d in
                d.connected = true
                d.side = info.side
                d.battery = info.batteryMillivolts.map(Int.init)
                d.firmware = "\(info.firmwareMajor).\(info.firmwareMinor)"
                d.mounted = epoch.source == .synthetic || mounts[d.id] != nil
                d.calibration = info.calibrationBits & 7 == 7 ? "Validated" : "Flags \(info.calibrationBits & 7) / 7"
            }
        case let .capture(epoch,p,_):
            edit(epoch.hardwareID) { $0.completedFace = p.status == .complete ? p.face : nil; $0.progress = "\(p.face) · \(p.percent)% · \(p.status)" }
        case .gap(let gap):
            let id = gap.epoch.hardwareID
            solo[id] = nil
            quiet[id] = nil
            edit(id) { d in
                d.loss += Int(gap.missingCount ?? 0)
                d.quality = "\(gap.reason)"
                if gap.reason == .disconnect { d.connected = false; d.live = "—"; snapshots[id] = nil }
            }
        case .batch(let b):
            let id = b.hardwareID
            let samples = b.samples
            let mount = b.source == .synthetic ? Mount.aligned : mounts[id]
            let preview = solo[id,default:SoloTracker()].update(b,mount:mount,adaptive:filter == "Adaptive")
            if !recording {
                for s in samples {
                    guard let a = s.acceleration?.vector, let g = s.angularVelocity?.vector,
                          s.quality.calibrationBits & 7 == 7, !s.quality.saturated,
                          s.quality.errors & 1 == 0, norm(g)<0.045, abs(norm(a)-9.80665)<0.3 else {
                        quiet[id] = nil
                        continue
                    }
                    quiet[id,default:[]].append(a)
                    if quiet[id,default:[]].count > 120 { quiet[id]?.removeFirst() }
                }
            }
            guard b.receivedAt-(lastSeen[id] ?? -1)>0.2, let first = samples.first, let last = samples.last else { return }
            lastSeen[id] = b.receivedAt
            edit(id) { d in
                d.connected = true
                let span = Double(last.extendedDeviceMicroseconds-first.extendedDeviceMicroseconds)
                if span>0 { d.hz = 1e6*Double(samples.count-1)/span }
                if let a = last.acceleration, let w = last.angularVelocity {
                    d.live = String(format:"%.2f m/s² · %.1f °/s",norm(a.vector),norm(w.vector)*degrees)
                    if let preview { d.live += String(format:" · local roll est. %.1f°",preview.roll) }
                } else { d.live = "Calibration pending" }
                d.quality = b.clock.map { String(format:"Sync uncertainty %.1f ms",1000*$0.bound(at:Double(last.extendedDeviceMicroseconds)*1e-6)) } ?? "Aligning clocks"
                if b.packet.errors != 0 { d.quality += " · flags \(b.packet.errors)" }
            }
        case .issue(let issue): message = "Transport · \(issue.error)"
        default: break
        }
    }

    func start() {
        guard !recording, let archive else { return }
        job = UUID()
        selected = nil
        exports = []
        result = nil
        frames = []
        turns = []
        elapsed = 0
        startTime = now
        lastFlush = startTime
        let config = AnalysisConfig(mounts:demo ? DemoLink.mounts : mounts,filter:filter,version:"fusion-1/turn-1")
        do {
            writer = try archive.begin(demo:demo,config:config)
            motion = MotionPipeline(adaptive:filter == "Adaptive",mounts:config.mounts)
            motion?.onFrame = { [weak self] f in
                guard let self else { return }
                self.freshPair = self.now
                self.frames.append(f)
                if self.frames.count > 6000 { self.frames.removeFirst(1000) }
            }
            motion?.onTurn = { [weak self] in self?.turns.append($0) }
            paused = false
            recording = true
            if demo {
                simulator = DemoLink(link,start:startTime)
                try simulator?.connect()
            } else {
                for e in snapshots.values { try writer?.append(e) }
                scan()
            }
        } catch { fail(error) }
    }
    private func tick() {
        let t = now
        for d in devices where d.connected && t-(lastSeen[d.id] ?? t)>1 && d.live != "—" {
            edit(d.id) { $0.live = "—"; $0.quality = "Stale" }
        }
        guard recording else { return }
        do {
            try simulator?.advance(until:t)
            guard !paused, recording else { return }
            elapsed = t-startTime
            if t-lastFlush >= 5 { try writer?.flush(); lastFlush = t }
            if let motion { message = motion.status }
            if !frames.isEmpty, t-freshPair>1 {
                frames.removeAll()
                message = "No current pair · stand level and still"
            }
        } catch { fail(error) }
    }
    func pause() {
        guard recording else { return }
        if !paused {
            for event in snapshots.values {
                guard case let .device(_,epoch,_) = event else { continue }
                let boundary = SkiGap(epoch:epoch,reason:.pause,hostTime:now,previousSequence:nil,
                                      nextSequence:nil,missingCount:nil)
                do { try writer?.append(.gap(boundary)) } catch { fail(error); return }
            }
        }
        solo.removeAll()
        paused.toggle()
        motion?.reset()
        if paused {
            do { try writer?.flush() } catch { fail(error) }
        } else {
            // Keep the monotonic wall-time axis. Missing samples split replay.
            frames.removeAll()
            for e in snapshots.values {
                do { try writer?.append(e) } catch { fail(error); return }
            }
        }
    }
    private func finish() {
        recording = false
        paused = false
        writer = nil
        simulator = nil
        motion = nil
        if demo { disconnect() }
    }
    private func fail(_ error: Error) {
        try? writer?.close()
        finish()
        history = (try? archive?.list()) ?? history
        message = "Recording interrupted · \(error)"
    }
    func stop() {
        guard let writer, let archive else { return }
        let id = writer.metadata.id.uuidString
        do {
            try writer.close()
            try Data().write(to:archive.file(id,"complete"),options:.atomic)
            finish()
            history = try archive.list()
            analyze(id,using:nil)
        } catch { fail(error) }
    }
    func load(_ run: RunSummary) {
        guard !recording else { return }
        selected = run
        analyze(run.id,using:nil)
    }
    func reprocess() {
        guard !recording, let selected else { return }
        analyze(selected.id,using:filter)
    }
    private let io = DispatchQueue(label:"SkiSense.archive",qos:.userInitiated)
    private func analyze(_ id: String,using requested: String?) {
        guard let archive else { return }
        let token = UUID()
        job = token
        frames = []
        turns = []
        result = nil
        exports = []
        message = "Reading recording…"
        io.async {
            do {
                let read = try archive.read(id,filter:requested)
                try archive.save(read)
                let updated = try archive.list()
                DispatchQueue.main.async {
                    guard self.job == token else { return }
                    self.history = updated
                    self.result = read
                    self.selected = read.summary
                    self.frames = read.frames
                    self.turns = read.turns
                    self.elapsed = read.summary.duration
                    self.message = read.interrupted ? "Recovered partial recording" : "Saved locally · \(read.config.filter)"
                }
            } catch {
                DispatchQueue.main.async { if self.job == token { self.message = "Read failed · \(error)" } }
            }
        }
    }
    func export() {
        guard let result,let archive else { message = "Open a saved session first"; return }
        let token = job
        let request = UUID()
        exportRequest = request
        let redact = redactCSV
        exports = []
        io.async {
            do {
                let urls = try archive.export(result,redactCSV:redact)
                DispatchQueue.main.async { if self.job == token && self.exportRequest == request { self.exports = urls } }
            } catch {
                DispatchQueue.main.async { if self.job == token { self.message = "Export failed · \(error)" } }
            }
        }
    }
}
