import Foundation

enum SkiTrace: String, CaseIterable, Identifiable {
    case roll = "Boot roll"
    case pitch = "Boot pitch"
    case yaw = "Boot yaw"
    case rate = "Roll rate"
    case acceleration = "Acceleration"

    var id: Self { self }

    var unit: String {
        switch self {
        case .roll, .pitch, .yaw: return "°"
        case .rate: return "°/s"
        case .acceleration: return "m/s²"
        }
    }

    var sourceLabel: String {
        switch self {
        case .roll, .pitch: return "Estimated orientation"
        case .yaw: return "Estimated yaw from the session’s orientation reference"
        case .rate: return "Angular velocity about boot X"
        case .acceleration: return "Sensor acceleration magnitude"
        }
    }

    func value(in pose: Pose) -> Double {
        switch self {
        case .roll: return pose.roll
        case .pitch: return pose.pitch
        case .yaw: return pose.yaw
        case .rate: return pose.rate
        case .acceleration: return pose.acceleration
        }
    }
}

struct SkiChartData {
    struct Point: Identifiable {
        let id: Int
        let time: Double
        let value: Double
    }

    struct TraceRun: Identifiable {
        let id: Int
        let side: SkiSide
        let points: [Point]
    }

    let gaps: [ClosedRange<Double>]
    let runs: [SkiTrace: [TraceRun]]

    init(_ timeline: SkiReplayTimeline) {
        gaps = timeline.gaps
        let frames = timeline.visibleFrames
        runs = Dictionary(uniqueKeysWithValues: SkiTrace.allCases.map { trace in
            (trace, Self.makeRuns(trace: trace, frames: frames))
        })
    }

    private static func makeRuns(trace: SkiTrace, frames: ArraySlice<Frame>) -> [TraceRun] {
        let bucketSize = max(1, (frames.count + 319) / 320)
        var runs: [TraceRun] = []
        var segment: [Point] = []
        for side in [SkiSide.left, .right] {
            var previous: Point?
            for (index, frame) in frames.enumerated() {
                let value = trace.value(in: side == .left ? frame.left : frame.right)
                let discontinuity = previous.map {
                    SkiReplayTimeline.isGap(from: $0.time, to: frame.time)
                        || ((trace == .yaw || trace == .roll) && abs($0.value - value) > 180)
                } ?? false
                if discontinuity || !value.isFinite {
                    finishSegment(&segment, side: side, bucketSize: bucketSize, runs: &runs)
                }
                if value.isFinite {
                    let point = Point(id: index, time: frame.time, value: value)
                    segment.append(point)
                    previous = point
                } else {
                    previous = nil
                }
            }
            finishSegment(&segment, side: side, bucketSize: bucketSize, runs: &runs)
        }
        return runs
    }

    private static func finishSegment(_ segment: inout [Point], side: SkiSide, bucketSize: Int, runs: inout [TraceRun]) {
        guard !segment.isEmpty else { return }
        var points: [Point] = []
        if bucketSize <= 4 {
            points = segment
        } else {
            for start in stride(from: 0, to: segment.count, by: bucketSize) {
                let bucket = segment[start..<min(start + bucketSize, segment.count)]
                guard let first = bucket.first, let last = bucket.last,
                      let minimum = bucket.min(by: { $0.value < $1.value }),
                      let maximum = bucket.max(by: { $0.value < $1.value }) else { continue }
                let keep = Set([first.id, last.id, minimum.id, maximum.id])
                points.append(contentsOf: bucket.filter { keep.contains($0.id) })
            }
        }
        runs.append(TraceRun(id: runs.count, side: side, points: points))
        segment.removeAll(keepingCapacity: true)
    }
}
