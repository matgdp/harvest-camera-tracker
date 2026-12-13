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

/// Estimates the subject's movement in frame widths and heights per second.
struct SubjectMotion {
    private(set) var horizontalSpeed = 0.0
    private var verticalSpeed = 0.0

    mutating func observe(_ point: CGPoint, relativeTo previous: CGPoint, elapsed: TimeInterval) {
        guard (0.035...0.45).contains(elapsed) else {
            self = SubjectMotion()
            return
        }
        horizontalSpeed = Self.updateSpeed(horizontalSpeed, with: (point.x - previous.x) / elapsed)
        verticalSpeed = Self.updateSpeed(verticalSpeed, with: (point.y - previous.y) / elapsed)
    }

    func predict(from point: CGPoint, elapsed: TimeInterval) -> CGPoint {
        guard (0...0.45).contains(elapsed) else { return point }
        func offset(_ speed: Double, limit: Double) -> Double {
            min(limit, max(-limit, speed * min(elapsed, 0.25)))
        }
        return CGPoint(x: point.x + offset(horizontalSpeed, limit: 0.16),
                       y: point.y + offset(verticalSpeed, limit: 0.10))
    }

    private static func updateSpeed(_ previous: Double, with measured: Double) -> Double {
        guard abs(measured) >= 0.12 else { return 0 }
        let bounded = min(1.25, max(-1.25, measured))
        let weight = previous * bounded <= 0 ? 1.0 : 0.55
        return previous + (bounded - previous) * weight
    }
}

/// Ramp VISCA speed in steps and brake when the subject returns near center.
struct TrackingMotion {
    static let observationLifetime: TimeInterval = 0.6

    private var panAxis = Axis()
    private var tiltAxis = Axis()

    // Convert speed steps to the normalized inputs expected by the VISCA controller.
    var pan: Double { Self.normalized(panAxis.step, maximum: 24) }
    var tilt: Double { Self.normalized(tiltAxis.step, maximum: 20) }
    var isStopped: Bool { panAxis.step == 0 && tiltAxis.step == 0 }

    mutating func correct(panError: Double, tiltError: Double, latestPanError: Double, latestTiltError: Double,
                          panVelocity: Double = 0,
                          at time: TimeInterval) {
        let fastTravel = abs(panVelocity) >= 0.24 && panVelocity * latestPanError > 0
        let nearEdge = abs(latestPanError) >= 0.33 && abs(panError) >= 0.24
        let urgent = fastTravel || nearEdge
        panAxis.correct(error: panError, latest: latestPanError, start: urgent ? 0.07 : 0.11,
                        stop: 0.06, limit: urgent ? 6 : 3, confirmAfter: urgent ? 0.08 : 0.19,
                        stepWidth: urgent ? 0.055 : 0.09, speedBias: fastTravel ? 0.045 : 0, at: time)
        tiltAxis.correct(error: tiltError, latest: latestTiltError, start: 0.14, stop: 0.09,
                         limit: 2, confirmAfter: 0.24, stepWidth: 0.09, speedBias: 0, at: time)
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
                              confirmAfter: TimeInterval, stepWidth: Double, speedBias: Double, at time: TimeInterval) {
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
                guard let outsideSince, time - outsideSince >= confirmAfter else { return }
                self.outsideSince = nil
            }

            let target = min(limit, 1 + Int(min(magnitude - stop + speedBias, 1) / stepWidth))
            step = direction * min(abs(step) + 1, target)
        }
    }

    private static func normalized(_ step: Int, maximum: Double) -> Double {
        let speed = (Double(abs(step)) / maximum).squareRoot()
        return step < 0 ? -speed : speed
    }
}
