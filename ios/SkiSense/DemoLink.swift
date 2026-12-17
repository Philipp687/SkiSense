import Foundation

private extension Data {
    mutating func put<T: FixedWidthInteger>(_ x: T) {
        var value = x.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf:$0) }
    }
}

/// Synthetic protocol source. Both sides cross a microsecond rollover.
final class DemoLink {
    static let mounts: [UInt64:Mount] = [1:.aligned,2:.aligned]
    private var seq = 0
    private let link: SkiTransport
    private let base: Double
    init(_ link: SkiTransport, start: Double) {
        self.link = link
        base = start
    }
    private func tick(_ side: Int,_ t: Double) -> UInt32 {
        let rate = side == 1 ? 1_000_045.0 : 999_964.0
        return UInt32(truncatingIfNeeded: 4293000000 + side*30000 + Int((t*rate).rounded()))
    }
    func connect() throws {
        for side in 1...2 {
            var info = Data([1,UInt8(side),1,0])
            info.put(UInt64(side))
            info.put(UInt32(side+10))
            info.put(UInt16(4030-side*45))
            info.append(contentsOf:[15,0])
            var cal = Data()
            for f: Float in [0,0,0,1,1,1,0,0,0] { cal.put(f.bitPattern) }
            cal.put(UInt32(1))
            _ = try link.connect(info:info,calibration:cal,source:.synthetic,at:base)
        }
    }
    static func roll(time: Double, side: Int) -> Double {
        let t = max(0,time-2.5-(side == 1 ? 0 : 0.045))
        return (side == 1 ? 34.0 : 31.0)/degrees*sin(t*Double.pi/2)*min(1,t*2)
    }
    func advance(until now: Double) throws {
        while base+Double(seq+8)/208 <= now {
            let time = Double(seq)/208
            for side in 1...2 {
                let id = UInt64(side)
                if seq % 104 == 0 {
                    var echo = Data([2, UInt8(truncatingIfNeeded:seq/104)])
                    echo.put(tick(side,time))
                    let mid = base+time+0.002
                    try link.receiveEcho(echo,from:id,sentAt:mid-0.001,receivedAt:mid+0.001)
                }
                var data = Data([1,UInt8(side),8,0])
                data.put(UInt32(side+10))
                data.put(UInt32(truncatingIfNeeded:seq))
                data.put(Int16(-512))
                data.append(contentsOf:[15,0])
                for i in seq..<seq+8 {
                    let t = Double(i)/208
                    let r = Self.roll(time:t,side:side)
                    let dr = (Self.roll(time:t+0.0001,side:side)-Self.roll(time:t-0.0001,side:side))*5000
                    let yawRate = -0.8*r
                    let lateral = 6*yawRate
                    let up = 9.80665+0.06*sin(2*Double.pi*37*t)
                    let a = V(0,lateral*cos(r)+up*sin(r),up*cos(r)-lateral*sin(r))
                    let g = V(dr,yawRate*sin(r),yawRate*cos(r))
                    data.put(tick(side,t))
                    for v in [a.x,a.y,a.z] { data.put(Int16((v/SkiWire.accelerationPerCount).rounded())) }
                    for v in [g.x,g.y,g.z] { data.put(Int16((v/SkiWire.angularVelocityPerCount).rounded())) }
                }
                try link.receive(data:data,from:id,at:base+time+0.04+Double(side)*0.004)
            }
            seq += 8
        }
    }
}
