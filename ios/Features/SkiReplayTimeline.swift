import Foundation

/// Shared time lookup for the scrubber, charts and pose renderer.
struct SkiReplayTimeline {
    static let maximumSampleInterval = 0.1
    private static let timeTolerance = 1e-8

    let frames: [Frame]
    let range: ClosedRange<Double>

    init(_ frames: [Frame], range: ClosedRange<Double>) {
        self.frames = frames
        self.range = range
    }

    var visibleFrames: ArraySlice<Frame> {
        frames[index(atOrAfter: range.lowerBound)..<index(atOrAfter: range.upperBound + Self.timeTolerance)]
    }

    var gaps: [ClosedRange<Double>] {
        let visible = visibleFrames
        guard let first = visible.first, let last = visible.last else { return [range] }
        var result: [ClosedRange<Double>] = []
        let prior = visible.startIndex > 0 ? frames[visible.startIndex - 1] : nil
        let following = visible.endIndex < frames.count ? frames[visible.endIndex] : nil
        if first.time > range.lowerBound,
           prior.map({ Self.isGap(from: $0.time, to: first.time) }) ?? true {
            result.append(range.lowerBound...first.time)
        }
        for (previous, next) in zip(visible, visible.dropFirst()) where Self.isGap(from: previous.time, to: next.time) {
            result.append(previous.time...next.time)
        }
        if last.time < range.upperBound,
           following.map({ Self.isGap(from: last.time, to: $0.time) }) ?? true {
            result.append(last.time...range.upperBound)
        }
        return result
    }

    func frame(at time: Double) -> Frame? {
        guard range.contains(time), !frames.isEmpty else { return nil }
        let index = index(atOrAfter: time)
        if index < frames.count, abs(frames[index].time - time) <= Self.timeTolerance {
            return frames[index]
        }
        guard index > 0, index < frames.count else { return nil }
        let previous = frames[index - 1]
        let next = frames[index]
        guard !Self.isGap(from: previous.time, to: next.time) else { return nil }
        return time - previous.time <= next.time - time ? previous : next
    }

    static func runRange(duration: Double, frames: [Frame]) -> ClosedRange<Double> {
        let end = max(duration.isFinite ? duration : 0, frames.last?.time ?? 0)
        return 0...max(0.001, end)
    }

    static func isGap(from start: Double, to end: Double) -> Bool {
        end - start > maximumSampleInterval + timeTolerance
    }

    private func index(atOrAfter time: Double) -> Int {
        var lower = 0
        var upper = frames.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if frames[middle].time < time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }
}
