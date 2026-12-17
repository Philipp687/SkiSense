import Foundation

@main enum Integration {
    static func main() throws {
        precondition(!MotionPipeline.timingUsable(0.000385,0.007,0.007))
        precondition(MotionPipeline.timingUsable(0.001,0.001,0.001))
        var recovery = SkiClockFit()
        for i in [2,4,6] {
            recovery.add(ticks:UInt64(i)*1_000_000,sentAt:99.999+Double(i),receivedAt:100.001+Double(i))
        }
        precondition(recovery.estimate != nil)
        recovery.add(ticks:8_000_000,sentAt:108.199,receivedAt:108.201)
        precondition(recovery.estimate == nil)
        recovery.add(ticks:10_000_000,sentAt:110.199,receivedAt:110.201)
        recovery.add(ticks:12_000_000,sentAt:112.199,receivedAt:112.201)
        precondition(abs((recovery.estimate?.offset ?? 0)-100.2)<1e-8)
        var biased = SkiClockFit()
        for (i,d) in [0.002,0.010,0.020].enumerated() {
            biased.add(ticks:UInt64(i)*1_000_000,sentAt:10+Double(i)-0.001,receivedAt:10+Double(i)-0.001+d)
        }
        precondition((biased.estimate?.bound(at:2) ?? 1)>0.005)
        var attitude = Attitude()
        var detector = Detector()
        var maxYaw = 0.0
        for i in 0..<650 {
            let time = Double(i)/208
            let t = min(2,max(0,time-0.6))
            let r = sin(t*Double.pi/2)*30/degrees
            let dr = t>0 && t<2 ? cos(t*Double.pi/2)*15*Double.pi/degrees : 0
            let dp = t>0 && t<2 ? 20/degrees : 0
            let body = V(dr,dp*cos(r),-dp*sin(r))
            if let p = attitude.update(time:time,a:V(0,0,9.80665),g:body,adaptive:false) {
                maxYaw = max(maxYaw,abs(p.yawRate))
                precondition(detector.push(Frame(time:time,left:p,right:p),id:1) == nil)
            }
        }
        precondition(maxYaw<0.2)
        let mount = Mount(level:V(0,9.80665,0),raised:V(0,8.493,4.903))!
        precondition(norm(mount.rotate(V(0,0,1))-V(1,0,0)) < 1e-8)
        precondition(Mount(level:V(0,0,9.8),raised:V(0,0,9.8)) == nil)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = try RunArchive(folder:dir)
        let writer = try archive.begin(demo:true,config:AnalysisConfig(mounts:DemoLink.mounts,filter:"Adaptive",version:"fusion-1/turn-1"))
        let transport = SkiTransport()
        let pipe = MotionPipeline(adaptive:true,mounts:DemoLink.mounts)
        var frames = [Frame](), turns = [Turn](), errors = [Double]()
        var solo = SoloTracker()
        var sawUnsyncedEstimate = false
        var stamps = [UInt32:Double](), skew = [Double]()
        pipe.onFrame = { f in
            frames.append(f)
            let truth = DemoLink.roll(time:f.time+0.044,side:1)*degrees
            errors.append(abs(f.left.roll-truth))
            let p = f.right
            precondition(abs(p.w*p.w+p.x*p.x+p.y*p.y+p.z*p.z-1) < 1e-9)
        }
        pipe.onTurn = { turns.append($0) }
        transport.onEvent = { event in
            try! writer.append(event)
            pipe.consume(event)
            if case let .batch(b) = event {
                if b.side == .left, solo.update(b,mount:.aligned,adaptive:true) != nil && b.clock == nil {
                    sawUnsyncedEstimate = true
                }
                for s in b.samples {
                    if let t = s.estimatedHostTime {
                        if b.side == .left { stamps[s.sequence] = t }
                        else if let other = stamps[s.sequence] { skew.append(abs(t-other)*1000) }
                    }
                }
            }
        }
        let demo = DemoLink(transport,start:100)
        try demo.connect()
        try demo.advance(until:130)
        precondition(sawUnsyncedEstimate)
        let timeline = SkiReplayTimeline(frames, range:0...30)
        precondition(timeline.frame(at:0.1) == nil)
        precondition(timeline.frame(at:10) != nil)
        let withGap = SkiReplayTimeline(frames.filter{ $0.time < 8 || $0.time > 9 },range:0...30)
        precondition(withGap.frame(at:8.5) == nil && withGap.gaps.contains(where:{$0.contains(8.5)}))
        precondition(SkiChartData(withGap).runs[.roll]?.count == 4)
        let rms = sqrt(errors.reduce(0){$0+$1*$1}/Double(errors.count))
        print("frames",frames.count,"turns",turns.count,"roll RMSE",rms,"skew ms pairs/max",skew.count,skew.max() ?? -1)
        precondition(skew.count>5700 && skew.max()! < 5)
        precondition(rms < 3 && turns.count == 13)
        for (i,t) in turns.enumerated() {
            precondition(t.direction == (i%2 == 0 ? "Right" : "Left"))
            precondition(abs(t.apex-(3.5+2*Double(i)))<0.2)
        }
        try writer.close()
        let id = writer.metadata.id.uuidString
        let recovered = try archive.read(id)
        precondition(recovered.interrupted && recovered.turns.count == 13)
        try Data().write(to:archive.file(id,"complete"))
        let replay = try archive.read(id)
        precondition(!replay.interrupted && replay.frames.count == frames.count)
        precondition(zip(replay.frames,frames).allSatisfy{ abs($0.left.roll-$1.left.roll)<1e-8 })
        try archive.save(replay)
        let loaded = try archive.list()
        precondition(loaded.count == 1 && loaded[0].count == 13)
        let files = try archive.export(replay)
        let safe = try archive.export(replay,redactCSV:true)
        precondition(safe.count == 1)
        let redacted = try String(contentsOf:safe[0],encoding:.utf8)
        let first = redacted.split(separator:"\n")[1].split(separator:",",omittingEmptySubsequences:false)
        precondition(first[3].isEmpty && first[4].isEmpty && first[5]=="segment-1" && first[6].isEmpty)
        print("Export",files[0].path)
        transport.onEvent = { pipe.consume($0) }
        pipe.reset()
        let count = frames.count
        try demo.advance(until:131)
        precondition(frames.count == count)
        let store = SkiStore(folder:dir)
        store.start()
        RunLoop.current.run(until:Date().addingTimeInterval(2.4))
        precondition(!store.frames.isEmpty && store.devices.count == 2)
        store.pause()
        precondition(store.paused)
        store.pause()
        store.stop()
        RunLoop.current.run(until:Date().addingTimeInterval(0.5))
        precondition(store.history.count == 2 && (store.selected?.gaps ?? 0) >= 2)
        print("PASS")
    }
}
