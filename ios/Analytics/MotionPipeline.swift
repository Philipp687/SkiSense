import Foundation

struct Frame: Identifiable, Codable {
    let time: Double
    var id: Double { time }
    let left,right: Pose
    var bank: Double { (left.roll+right.roll)/2 }
}

struct Turn: Identifiable, Codable {
    let id: Int
    let start,end,apex,peak,lag,symmetry,smoothness: Double
    let direction,style,confidence: String
    let relativeAngle,steering,transitionSpeed,peakAcceleration: Double
}

/// Require a complete excursion from neutral through a peak and back.
struct Detector {
    private var start: Frame?
    private var samples = [Frame]()
    private var sign = 0.0
    private var armed = false
    private var previous: Double?

    mutating func push(_ f: Frame, id: Int) -> Turn? {
        if let t = previous, f.time-t > 0.04 || f.time <= t { self = Detector() }
        previous = f.time
        if start == nil {
            if abs(f.bank) < 3 { start = f }
            return nil
        }
        if sign == 0 {
            if abs(f.bank)<3 { start = f; return nil }
            sign = f.bank.sign == .plus ? 1 : -1
        }
        samples.append(f)
        guard let first = start, f.time-first.time <= 9 else { self = Detector(); return nil }
        if sign*f.bank >= 12 { armed = true }
        guard sign*f.bank < 3 else { return nil }
        defer {
            self = Detector()
            if abs(f.bank) < 3 { start = f }
        }
        guard armed, f.time-first.time > 0.42, samples.count > 10,
              let apex = samples.max(by:{abs($0.bank)<abs($1.bank)}),
              let l = samples.first(where:{sign*$0.left.roll>=8}),
              let r = samples.first(where:{sign*$0.right.roll>=8}) else { return nil }
        let count = Double(samples.count)
        var diff = 0.0, sum = 0.0, steering = 0.0, peak = 0.0, rel = 0.0, yaw = 0.0
        var prev = first
        for s in samples {
            diff += abs(s.left.roll-s.right.roll)
            let dt = s.time-prev.time
            let change = (s.left.rate+s.right.rate-prev.left.rate-prev.right.rate)/2
            sum += pow(change/dt,2)
            steering += abs(s.left.yawRate-s.right.yawRate)
            yaw += (s.left.yawRate+s.right.yawRate)/2
            peak = max(peak,s.left.acceleration,s.right.acceleration)
            rel += s.left.relativeAngle(to:s.right)
            prev = s
        }
        // Positive roll tilts the boot's up axis right. Require yaw corroboration.
        guard -sign*yaw/count > 3 else { return nil }
        let lag = r.time-l.time
        let smooth = sqrt(sum/count)
        let coordinated = diff/count < 6 && abs(lag)<0.12 && steering/count < 10
        let style = coordinated && smooth < 220 ? "Carve-like" : steering/count > 18 ? "Skid-like" : "Mixed"
        return Turn(id:id,start:first.time,end:f.time,apex:apex.time,peak:abs(apex.bank),
                    lag:lag,symmetry:diff/count,smoothness:smooth,
                    direction:sign > 0 ? "Right" : "Left",style:style,
                    confidence:coordinated ? "Coordinated · experimental" : "Low · experimental",
                    relativeAngle:rel/count,steering:steering/count,
                    transitionSpeed:abs(first.left.rate+first.right.rate)/2,peakAcceleration:peak)
    }
}

final class MotionPipeline {
    struct Point {
        let t: Double
        let pose: Pose
        let uncertainty: Double
    }
    private var estimators = [SkiSide:Attitude]()
    private var pending = [SkiSide:[Point]]()
    private var detector = Detector()
    private var last = -Double.infinity
    private var turnCount = 0
    private var epochs = [SkiSide:UUID]()
    private var origin: Double?
    private let adaptive: Bool
    private let mounts: [UInt64:Mount]
    var onFrame: ((Frame)->Void)?
    var onTurn: ((Turn)->Void)?
    var status = "Waiting for synchronized samples"
    init(adaptive: Bool, mounts: [UInt64:Mount]) {
        self.adaptive = adaptive
        self.mounts = mounts
    }
    func reset() {
        pending.removeAll()
        estimators.removeAll()
        detector = Detector()
        status = "Stand level and still with boots parallel"
    }
    func consume(_ e: SkiEvent) {
        if case .gap = e { reset(); return }
        guard case let .batch(b) = e else { return }
        if let old = epochs[b.side], old != b.epoch.id { reset() }
        epochs[b.side] = b.epoch.id
        if origin == nil { origin = b.receivedAt }
        guard let mount = mounts[b.hardwareID], b.packet.calibrationBits & 7 == 7 else {
            reset(); status = "Complete calibration and mounting"; return
        }
        guard let clock = b.clock, clock.uncertaintySeconds <= 0.025 else {
            reset(); status = "Clock fit pending or uncertain"; return
        }
        for s in b.samples {
            guard let t = s.estimatedHostTime, let a = s.acceleration, let g = s.angularVelocity,
                  !s.quality.saturated, s.quality.errors & 1 == 0 else { reset(); continue }
            let device = Double(s.extendedDeviceMicroseconds)*1e-6
            guard let pose = estimators[b.side,default:Attitude()].update(time:device,a:mount.rotate(a.vector),
                   g:mount.rotate(g.vector),adaptive:adaptive) else {
                status = "Stand level and still with boots parallel"
                continue
            }
            pending[b.side,default:[]].append(Point(t:t,pose:pose,uncertainty:clock.bound(at:device)))
            if pending[b.side,default:[]].count > 104 { pending[b.side]?.removeFirst() }
            pair()
        }
    }
    static func timingUsable(_ difference: Double,_ left: Double,_ right: Double) -> Bool {
        abs(difference)+left+right < 0.005
    }
    private func pair() {
        while let l = pending[.left]?.first, let r = pending[.right]?.first {
            let dt = l.t-r.t
            if dt < -0.003 { pending[.left]?.removeFirst(); continue }
            if dt > 0.003 { pending[.right]?.removeFirst(); continue }
            pending[.left]?.removeFirst()
            pending[.right]?.removeFirst()
            guard Self.timingUsable(dt,l.uncertainty,r.uncertainty) else {
                status = "Clock uncertainty too high · recording raw"
                detector = Detector()
                continue
            }
            let t = (l.t+r.t)/2-(origin ?? l.t)
            guard t > last else { continue }
            let frame = Frame(time:t,left:l.pose,right:r.pose)
            status = "Estimated · sync unverified"
            if let turn = detector.push(frame,id:turnCount+1) {
                turnCount += 1
                onTurn?(turn)
            }
            if t-last >= 0.019 {
                last = t
                onFrame?(frame)
            }
        }
    }
}
