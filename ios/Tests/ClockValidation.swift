import Foundation

/// Held-out events are never supplied to the fit. Simulation times in seconds.
@main enum ClockValidation {
    static func main() {
        var seed: UInt64 = 401
        func jitter() -> Double {
            seed = seed &* 6364136223846793005 &+ 1
            return Double(seed >> 40)/16777216
        }
        let rates = [1.000045,0.999964]
        func ticks(_ side: Int, _ t: Double) -> UInt64 {
            UInt64(((t*rates[side]+Double(side+1)*321.0)*1e6).rounded())
        }
        for worstDelay in [0.0015,0.015] {
            var clocks = [SkiClockFit(),SkiClockFit()]
            var errors = [Double]()
            var accepted = [Double]()
            for index in 0..<900 {
                let t = Double(index)*2
                let event = t+0.25+1.5*jitter()
                var mapped = [Double]()
                var budget = 0.0
                for side in 0...1 {
                    let forward = 0.0003+worstDelay*jitter()
                    let back = 0.0003+worstDelay*jitter()
                    clocks[side].add(ticks:ticks(side,t),sentAt:t-forward,receivedAt:t+back)
                    guard let fit = clocks[side].estimate,
                          let estimate = fit.hostTime(forDeviceMicroseconds:ticks(side,event),receivedAt:event+0.05)
                    else { continue }
                    let bound = fit.bound(at:Double(ticks(side,event))/1e6)
                    precondition(abs(estimate-event) <= bound)
                    mapped.append(estimate)
                    budget += bound
                }
                if mapped.count == 2 {
                    let skew = abs(mapped[0]-mapped[1])
                    errors.append(skew*1000)
                    if skew+budget < 0.005 { accepted.append(skew*1000) }
                }
            }
            errors.sort()
            print("Jitter per leg ms",worstDelay*1000,"events",errors.count,"skew ms p50/p95/max",
                  errors[errors.count/2],errors[errors.count*95/100],errors.last!,
                  "accepted",accepted.count,"accepted max ms",accepted.max().map(String.init(describing:)) ?? "none")
            precondition(!errors.isEmpty && accepted.allSatisfy{$0 < 5})
            if worstDelay < 0.002 { precondition(accepted.count > 600) }
        }
    }
}
