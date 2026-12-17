import Foundation

/// Device-local preview. No relative values or turn decisions are derived
/// here. A missing central clock fit or the other link cannot poison this pose.
struct SoloTracker {
    private var orientation = Attitude()
    private var epoch: UUID?
    private var revision: UInt32?
    private var previous: UInt32?

    mutating func update(_ batch: SkiBatch, mount: Mount?, adaptive: Bool) -> Pose? {
        guard let mount, batch.packet.calibrationBits & 7 == 7 else {
            self = SoloTracker()
            return nil
        }
        if batch.epoch.id != epoch || batch.calibration?.revision != revision ||
            previous.map({ $0 &+ 1 != batch.packet.firstSequence }) == true {
            orientation = Attitude()
        }
        epoch = batch.epoch.id
        revision = batch.calibration?.revision
        var latest: Pose?
        for s in batch.samples {
            previous = s.sequence
            guard let a = s.acceleration, let g = s.angularVelocity,
                  !s.quality.saturated, s.quality.errors & 1 == 0 else {
                orientation = Attitude()
                latest = nil
                continue
            }
            latest = orientation.update(time:Double(s.extendedDeviceMicroseconds)*1e-6,
                                        a:mount.rotate(a.vector),g:mount.rotate(g.vector),adaptive:adaptive)
        }
        return latest
    }
}
