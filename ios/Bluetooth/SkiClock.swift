import Foundation

public struct SkiClockEstimate: Codable, Equatable {
    public let rate: Double
    public let offset: Double
    public let roundTripSeconds: Double
    public let residualSeconds: Double
    public let uncertaintySeconds: Double
    public let referenceDeviceSeconds: Double
    public let lastEchoHostTime: Double
    public let observations: Int

    // Assume a running hardware timebase within 500 ppm. Carry rate uncertainty
    // through extrapolation, including the fitted slope's departure from unity.
    func bound(at deviceSeconds: Double) -> Double {
        uncertaintySeconds + abs(deviceSeconds-referenceDeviceSeconds)*(0.0005+abs(rate-1))
    }

    public func hostTime(forDeviceMicroseconds ticks: UInt64, receivedAt: Double) -> Double? {
        let seconds = Double(ticks) / 1_000_000
        guard abs(seconds - referenceDeviceSeconds) <= 30,
              abs(receivedAt - lastEchoHostTime) <= 30 else { return nil }
        return rate * seconds + offset
    }
}

struct SkiClockFit {
    struct Observation {
        let deviceSeconds: Double
        let midpoint: Double
        let delay: Double
        let receivedAt: Double
    }

    private var observations: [Observation] = []
    private(set) var estimate: SkiClockEstimate?

    mutating func add(ticks: UInt64, sentAt: Double, receivedAt: Double) {
        let delay = receivedAt - sentAt
        // Never reuse a previous fit when a new set fails admission. If the
        // new exchange cannot overlap the prior prediction, rebuild from it.
        if let prior = estimate {
            let device = Double(ticks)/1_000_000
            let prediction = prior.rate*device + prior.offset
            let margin = prior.bound(at:device) + 0.000032
            if prediction+margin < sentAt || prediction-margin > receivedAt {
                observations.removeAll(keepingCapacity:true)
            }
        }
        estimate = nil
        observations.removeAll { receivedAt - $0.receivedAt > 90 }
        observations.append(Observation(deviceSeconds: Double(ticks) / 1_000_000,
                                        midpoint: sentAt + delay / 2, delay: delay,
                                        receivedAt: receivedAt))
        if observations.count > 32 { observations.removeFirst() }

        guard let bestDelay = observations.map(\.delay).min() else { return }
        let points = observations.filter { $0.delay <= bestDelay + 0.020 }
        guard points.count >= 3, let first = points.first, let last = points.last,
              last.deviceSeconds - first.deviceSeconds >= 1 else { return }
        let n = Double(points.count)
        let meanX = points.reduce(0) { $0 + $1.deviceSeconds } / n
        let meanY = points.reduce(0) { $0 + $1.midpoint } / n
        var xx = 0.0
        var xy = 0.0
        for point in points {
            let dx = point.deviceSeconds - meanX
            xx += dx * dx
            xy += dx * (point.midpoint - meanY)
        }
        let rate = xy / xx
        guard (0.98...1.02).contains(rate) else { return }
        let offset = meanY - rate * meanX
        let residual = sqrt(points.reduce(0) { sum, point in
            let error = point.midpoint - meanY - rate * (point.deviceSeconds - meanX)
            return sum + error * error
        } / n)
        // Each device echo occurred between send and receipt. Project every
        // interval onto the latest echo and intersect, allowing quantization.
        let ref = last.deviceSeconds
        var lower = -Double.infinity, upper = Double.infinity
        for obs in observations {
            let dt = ref-obs.deviceSeconds
            let radius = obs.delay/2 + abs(dt)*0.0005 + 0.000032
            lower = max(lower,obs.midpoint+dt-radius)
            upper = min(upper,obs.midpoint+dt+radius)
        }
        guard lower <= upper else { estimate = nil; return }
        let prediction = rate*ref+offset
        let bound = max(abs(prediction-lower),abs(prediction-upper))
        estimate = SkiClockEstimate(rate: rate, offset: offset, roundTripSeconds: bestDelay,
                                    residualSeconds: residual,
                                    uncertaintySeconds: bound,
                                    referenceDeviceSeconds: last.deviceSeconds,
                                    lastEchoHostTime: last.receivedAt, observations: points.count)
    }
}

struct SkiTickAnchor {
    let raw: UInt32
    let extended: UInt64
    let hostTime: Double

    func nearby(_ tick: UInt32) -> UInt64? {
        let difference = tick &- raw
        guard difference != 0x80000000 else { return nil }
        let signed = Int64(Int32(bitPattern: difference))
        if signed >= 0 {
            return extended + UInt64(signed)
        }
        let magnitude = UInt64(-signed)
        return magnitude <= extended ? extended - magnitude : nil
    }
}
