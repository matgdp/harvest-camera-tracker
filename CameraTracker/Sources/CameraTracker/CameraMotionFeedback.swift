import Foundation

/// Camera pose and video receipt share the same monotonic clock. A calibrated delay
/// estimates when the picture was captured before we received it over RTSP.
struct CameraMotionFeedback {
    struct Pose {
        let time: TimeInterval
        let pan: Double
        let tilt: Double
        let horizontalFOV: Double
    }

    private var samples: [Pose] = []

    mutating func record(_ pose: Pose) {
        guard pose.horizontalFOV > 0, 180 > pose.horizontalFOV,
              pose.time > (samples.last?.time ?? -.infinity) else { return }
        samples.append(pose)
        samples.removeAll { pose.time - $0.time > 2 }
    }

    func project(_ point: CGPoint, from start: TimeInterval, to end: TimeInterval) -> CGPoint? {
        guard let old = pose(at: start), let new = pose(at: end) else { return nil }

        // Use the shortest pan difference across the camera's reporting wrap.
        let panChange = (new.pan - old.pan).remainder(dividingBy: 360)
        let tiltChange = new.tilt - old.tilt
        guard abs(panChange) < old.horizontalFOV / 2,
              abs(tiltChange) < old.horizontalFOV * 9 / 32 else { return nil }

        let oldWidth = tan(old.horizontalFOV * .pi / 360)
        let newWidth = tan(new.horizontalFOV * .pi / 360)
        let horizontal = atan((Double(point.x) - 0.5) * 2 * oldWidth) - panChange * .pi / 180
        let vertical = atan((Double(point.y) - 0.5) * 2 * oldWidth * 9 / 16) + tiltChange * .pi / 180
        return CGPoint(x: 0.5 + tan(horizontal) / (2 * newWidth),
                       y: 0.5 + tan(vertical) / (2 * newWidth * 9 / 16))
    }

    private func pose(at time: TimeInterval) -> Pose? {
        guard let oldest = samples.first, let newest = samples.last, time >= oldest.time else { return nil }
        if time >= newest.time { return time - newest.time <= 0.4 ? newest : nil }
        guard let index = samples.lastIndex(where: { $0.time <= time }) else { return nil }
        let a = samples[index], b = samples[index + 1]
        let interval = b.time - a.time
        guard interval <= 0.6 else { return nil }
        let fraction = (time - a.time) / interval
        return Pose(time: time, pan: a.pan + (b.pan - a.pan).remainder(dividingBy: 360) * fraction,
                    tilt: a.tilt + (b.tilt - a.tilt) * fraction,
                    horizontalFOV: a.horizontalFOV + (b.horizontalFOV - a.horizontalFOV) * fraction)
    }
}

/// Smooths the change in steering error when a camera position reply arrives late.
struct SteeringCompensation {
    private(set) var offset = CGPoint.zero
    private var lastSampleAt: TimeInterval?

    mutating func update(_ measuredOffset: CGPoint?, at time: TimeInterval) {
        if let measuredOffset {
            let weight = lastSampleAt == nil ? 0.35 : 0.55
            offset.x += (min(0.20, max(-0.20, measuredOffset.x)) - offset.x) * weight
            offset.y += (min(0.14, max(-0.14, measuredOffset.y)) - offset.y) * weight
            lastSampleAt = time
        } else if let lastSampleAt, time - lastSampleAt >= 0.24 {
            offset.x *= 0.5
            offset.y *= 0.5
            if abs(offset.x) + abs(offset.y) < 0.005 { self = SteeringCompensation() }
        }
    }

    var isAvailable: Bool { lastSampleAt != nil }

    func apply(to point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + offset.x, y: point.y + offset.y)
    }
}
