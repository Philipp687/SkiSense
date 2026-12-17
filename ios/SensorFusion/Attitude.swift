import Foundation

let degrees = 180.0 / Double.pi
typealias V = SIMD3<Double>
func dot(_ a: V, _ b: V) -> Double { a.x*b.x + a.y*b.y + a.z*b.z }
func norm(_ a: V) -> Double { sqrt(dot(a,a)) }
func cross(_ a: V,_ b: V) -> V {
    V(a.y*b.z-a.z*b.y, a.z*b.x-a.x*b.z, a.x*b.y-a.y*b.x)
}
extension SkiVector {
    var vector: V { V(x,y,z) }
}

/// Rows are boot basis vectors expressed in sensor coordinates.
struct Mount: Codable {
    let forward, left, up: V
    static let aligned = Mount(forward: V(1,0,0),left: V(0,1,0),up: V(0,0,1))
    init(forward: V, left: V, up: V) {
        self.forward = forward
        self.left = left
        self.up = up
    }
    init?(level: V, raised: V) {
        guard abs(norm(level)-9.80665)<0.35, abs(norm(raised)-9.80665)<0.35 else { return nil }
        let z = level/norm(level)
        let f = raised-dot(raised,z)*z
        guard norm(f)>3.3, dot(raised,z)>4 else { return nil }
        self.init(forward:f/norm(f), left:cross(z,f/norm(f)), up:z)
    }
    func rotate(_ v: V) -> V { V(dot(v,forward),dot(v,left),dot(v,up)) }
}

struct Pose: Codable {
    let w,x,y,z,acceleration,rate: Double
    let yawRate,lateral: Double
    var roll: Double { atan2(2*(w*x+y*z),1-2*(x*x+y*y))*degrees }
    var pitch: Double { asin(max(-1,min(1,2*(w*y-z*x))))*degrees }
    var yaw: Double { atan2(2*(w*z+x*y),1-2*(y*y+z*z))*degrees }
    func relativeAngle(to other: Pose) -> Double {
        let d = w*other.w+x*other.x+y*other.y+z*other.z
        return 2*acos(min(1,abs(d)))*degrees
    }
}

struct Attitude {
    private var q = SIMD4<Double>(1,0,0,0)
    private var last: Double?
    private var quiet = 0.0
    private var ready = false

    mutating func update(time: Double, a: V, g: V, adaptive: Bool) -> Pose? {
        let n = norm(a)
        let dt = time-(last ?? time)
        if dt <= 0 || dt > 0.012 || !n.isFinite || !norm(g).isFinite {
            self = Attitude()
            last = time
            return nil
        }
        last = time
        if !ready {
            // Require a quiet, level parallel start. Never infer yaw from gravity.
            quiet = abs(n-9.80665)<0.3 && norm(g)<0.05 && a.z>9.45 && hypot(a.x,a.y)<1 ? quiet+dt : 0
            guard quiet >= 0.45 else { return nil }
            let r = atan2(a.y,a.z)/2
            let p = atan2(-a.x,hypot(a.y,a.z))/2
            q = SIMD4(cos(r)*cos(p),sin(r)*cos(p),cos(r)*sin(p),-sin(r)*sin(p))
            ready = true
        }
        let w = q[0], x = q[1], y = q[2], z = q[3]
        let u = V(x,y,z)
        let v = w*g+cross(u,g)
        var dq = SIMD4(-dot(u,g),v.x,v.y,v.z)*0.5
        if adaptive && n > 1e-6 {
            let prediction = V(2*(x*z-w*y),2*(w*x+y*z),1-2*(x*x+y*y))
            let f = prediction-a/n
            let gradient = SIMD4(-2*y*f.x+2*x*f.y,
                                 2*z*f.x+2*w*f.y-4*x*f.z,
                                 -2*w*f.x+2*z*f.y-4*y*f.z,
                                 2*x*f.x+2*y*f.y)
            let weight = max(0,1-abs(n-9.80665)/1.5)*max(0,1-norm(f)/0.25)
            dq -= gradient*(0.025*weight/max(1e-9,sqrt((gradient*gradient).sum())))
        }
        q += dq*dt
        q /= sqrt((q*q).sum())
        let roll = atan2(2*(q[0]*q[1]+q[2]*q[3]),1-2*(q[1]*q[1]+q[2]*q[2]))
        let sinPitch = 2*(q[0]*q[2]-q[3]*q[1])
        let cosPitch = sqrt(max(0,1-sinPitch*sinPitch))
        guard cosPitch > 0.2 else { return nil }
        let headingRate = (sin(roll)*g.y+cos(roll)*g.z)/cosPitch
        return Pose(w:q[0],x:q[1],y:q[2],z:q[3],acceleration:n,rate:g.x*degrees,
                    yawRate:headingRate*degrees,lateral:a.y)
    }
}
