import Foundation

// Adapted from Churchfront Video (Copyright 2026 Churchfront LLC) for the standalone Camera Tracker.
struct FramingRule: Codable, Hashable {
    var eyeLine: Double?
    var scale: Double?
}

/// Low VISCA speed steps for following someone without chasing small movements.
struct TrackingMotion {
    static let observationLifetime: TimeInterval = 0.6

    private var panStep = 0
    private var tiltStep = 0

    // Convert speed steps to the normalized inputs expected by the VISCA controller.
    var pan: Double { Self.normalized(panStep, maximum: 24) }
    var tilt: Double { Self.normalized(tiltStep, maximum: 20) }
    var isStopped: Bool { panStep == 0 && tiltStep == 0 }

    mutating func correct(panError: Double, tiltError: Double) {
        panStep = Self.nextStep(panStep, error: panError, start: 0.12, stop: 0.08, limit: 5)
        tiltStep = Self.nextStep(tiltStep, error: tiltError, start: 0.09, stop: 0.06, limit: 3)
    }

    static func canKeepSubject(gap: TimeInterval, confirmedAppearance: Bool, distance: Double?) -> Bool {
        if let distance, distance > 0.7 { return false }
        return confirmedAppearance || gap < 0.65
    }

    private static func nextStep(_ previous: Int, error: Double, start: Double, stop: Double, limit: Int) -> Int {
        let magnitude = abs(error)
        let direction = error < 0 ? -1 : 1
        let threshold = previous == 0 ? start : stop
        guard magnitude >= threshold, previous * direction >= 0 else { return 0 }

        let target = min(limit, 1 + Int(min(magnitude - threshold, 1) / 0.05))
        let current = abs(previous)
        return direction * max(current - 1, min(current + 1, target))
    }

    private static func normalized(_ step: Int, maximum: Double) -> Double {
        let speed = (Double(abs(step)) / maximum).squareRoot()
        return step < 0 ? -speed : speed
    }
}
