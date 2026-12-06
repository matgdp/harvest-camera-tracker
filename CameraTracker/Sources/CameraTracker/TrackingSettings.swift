import Foundation

// Adapted from Churchfront Video (Copyright 2026 Churchfront LLC) for the standalone Camera Tracker.
struct FramingRule: Codable, Hashable {
    var eyeLine: Double?
    var scale: Double?
}

/// A deliberate shot change approaches the selected size once and stops at the target.
struct ShotReframe {
    let expires: Date
    private var direction: Double?

    init(now: Date) {
        expires = now.addingTimeInterval(12)
    }

    mutating func nextZoom(target: Double, measured: Double) -> Double? {
        guard target > 0, measured > 0 else { return nil }
        let error = log(target / measured)
        guard abs(error) > 0.12 else { return nil }
        let sign = error > 0 ? 1.0 : -1.0
        guard direction == nil || direction == sign else { return nil }
        direction = sign
        return sign * min(0.36, max(0.21, abs(error) * 0.40))
    }
}

/// Low VISCA speed steps for following someone without chasing small movements.
struct TrackingMotion {
    static let observationLifetime: TimeInterval = 0.6

    private var panAxis = Axis()
    private var tiltAxis = Axis()

    // Convert speed steps to the normalized inputs expected by the VISCA controller.
    var pan: Double { Self.normalized(panAxis.step, maximum: 24) }
    var tilt: Double { Self.normalized(tiltAxis.step, maximum: 20) }
    var isStopped: Bool { panAxis.step == 0 && tiltAxis.step == 0 }

    mutating func correct(panError: Double, tiltError: Double, latestPanError: Double, latestTiltError: Double,
                          at time: TimeInterval) {
        panAxis.correct(error: panError, latest: latestPanError, start: 0.17, stop: 0.11, limit: 3, at: time)
        tiltAxis.correct(error: tiltError, latest: latestTiltError, start: 0.14, stop: 0.09, limit: 2, at: time)
    }

    static func canKeepSubject(gap: TimeInterval, confirmedAppearance: Bool, distance: Double?) -> Bool {
        if let distance, distance > 0.7 { return false }
        return confirmedAppearance || gap < 0.65
    }

    private struct Axis {
        var step = 0
        private var outsideSince: TimeInterval?
        private var outsideDirection = 0
        private var settledAfter: TimeInterval = 0

        mutating func correct(error: Double, latest: Double, start: Double, stop: Double, limit: Int,
                              at time: TimeInterval) {
            let direction = error < 0 ? -1 : 1
            // Brake on the closer measurement even while the smoothed position catches up.
            let magnitude = min(abs(error), latest * Double(direction))

            if step != 0 {
                guard magnitude >= stop, step * direction > 0 else {
                    step = 0
                    settledAfter = time + 0.5
                    return
                }
            } else {
                guard time >= settledAfter, magnitude >= start else {
                    outsideSince = nil
                    return
                }
                if outsideSince == nil || direction != outsideDirection {
                    outsideSince = time
                    outsideDirection = direction
                    return
                }
                guard let outsideSince, time - outsideSince >= 0.3 else { return }
                self.outsideSince = nil
            }

            let target = min(limit, 1 + Int(min(magnitude - stop, 1) / 0.09))
            step = direction * min(abs(step) + 1, target)
        }
    }

    private static func normalized(_ step: Int, maximum: Double) -> Double {
        let speed = (Double(abs(step)) / maximum).squareRoot()
        return step < 0 ? -speed : speed
    }
}
