// Adapted from Churchfront Video (Copyright 2026 Churchfront LLC) for the standalone Camera Tracker.
import CoreGraphics
import XCTest
@testable import CameraTracker

/// Telling people apart: which person in a new frame is the one being followed.
final class IdentityMatchTests: XCTestCase {
    func testUpperBodyContinuesMidGroundSubjectWhenForegroundOverlaps() {
        let previous = IdentityMatch.UpperBody(center: CGPoint(x: 0.50, y: 0.39), height: 0.06)
        let foreground = IdentityMatch.UpperBody(center: CGPoint(x: 0.51, y: 0.39), height: 0.14)
        let background = IdentityMatch.UpperBody(center: CGPoint(x: 0.50, y: 0.38), height: 0.025)
        let subject = IdentityMatch.UpperBody(center: CGPoint(x: 0.55, y: 0.38), height: 0.055)
        XCTAssertEqual(IdentityMatch.continuingUpperBody(previous: previous,
                                                        bodies: [foreground, background, subject], elapsed: 0.16), 2)
    }

    func testUpperBodyCannotResumeAmbiguousOrStaleMatch() {
        let previous = IdentityMatch.UpperBody(center: CGPoint(x: 0.50, y: 0.39), height: 0.06)
        let nearby = IdentityMatch.UpperBody(center: CGPoint(x: 0.54, y: 0.40), height: 0.05)
        XCTAssertNil(IdentityMatch.continuingUpperBody(previous: previous, bodies: [previous, nearby], elapsed: 0.16))
        XCTAssertNil(IdentityMatch.continuingUpperBody(previous: previous, bodies: [previous], elapsed: 0.8))
        XCTAssertNil(IdentityMatch.continuingUpperBody(previous: previous, bodies: [nil], elapsed: 0.16))
    }

    func testBriefRecoveryRequiresStrongAppearanceAndUnambiguousOverlap() {
        let previous = CGRect(x: 0.3, y: 0.3, width: 0.15, height: 0.4)
        let close = previous.offsetBy(dx: 0.02, dy: 0)
        let candidate = IdentityMatch.Candidate(position: 0.02, appearance: 0.2)
        let model = IdentityMatch.Model(own: nil, others: nil)
        XCTAssertEqual(IdentityMatch.briefRecovery([candidate], boxes: [close],
                                                   previous: previous, elapsed: 0.2, model: model), 0)
        XCTAssertNil(IdentityMatch.briefRecovery([candidate], boxes: [close],
                                                 previous: previous, elapsed: 0.5, model: model))
        let other = IdentityMatch.Candidate(position: 0.03, appearance: 0.5)
        XCTAssertNil(IdentityMatch.briefRecovery([candidate, other], boxes: [close, previous],
                                                 previous: previous, elapsed: 0.2, model: model))
    }

    typealias C = IdentityMatch.Candidate
    let learned = IdentityMatch.Model(own: 0.2, others: 0.9)

    /// Two people cross. The other person is now nearer to where the followed one was, but
    /// the followed one still looks like themselves: stay with them.
    func testCrossingKeepsThePersonWhoLooksRight() {
        let people = [C(position: 0.03, appearance: 0.9), C(position: 0.12, appearance: 0.2)]
        XCTAssertEqual(IdentityMatch.choose(people, reach: 0.4, gone: 0.1, model: learned), .take(1, sure: true))
    }

    /// Two people who look alike (a band in black): carry on by position while they're in
    /// sight, without learning from it, and don't guess after a gap.
    func testLookAlikesFallBackToPositionThenWait() {
        let people = [C(position: 0.05, appearance: 0.50), C(position: 0.2, appearance: 0.55)]
        XCTAssertEqual(IdentityMatch.choose(people, reach: 0.4, gone: 0.1, model: learned), .take(0, sure: false))
        XCTAssertEqual(IdentityMatch.choose(people, reach: 0.4, gone: 2, model: learned), .wait)
    }

    /// The followed person walked off and someone else is standing where they were.
    func testAStrangerInTheGapIsNotPickedUp() {
        XCTAssertEqual(IdentityMatch.choose([C(position: 0.05, appearance: 0.85)], reach: 0.5, gone: 3, model: learned), .wait)
    }

    func testTheRightPersonComingBackIsPickedUp() {
        XCTAssertEqual(IdentityMatch.choose([C(position: 0.3, appearance: 0.3)], reach: 0.5, gone: 3, model: learned), .take(0, sure: true))
    }

    /// Too small to tell apart, or nothing learned yet: the nearest person, as before.
    func testWithoutLooksItFollowsTheNearest() {
        let people = [C(position: 0.3, appearance: nil), C(position: 0.1, appearance: nil)]
        XCTAssertEqual(IdentityMatch.choose(people, reach: 0.4, gone: 0.1, model: .init()), .take(1, sure: false))
        XCTAssertEqual(IdentityMatch.choose([C(position: 0.1, appearance: 0.4)], reach: 0.4, gone: 3, model: .init()), .take(0, sure: false))
    }

    func testNobodyWithinReachWaits() {
        XCTAssertEqual(IdentityMatch.choose([C(position: 0.6, appearance: 0.1)], reach: 0.4, gone: 0.1, model: learned), .wait)
        XCTAssertEqual(IdentityMatch.choose([], reach: 0.4, gone: 0.1, model: learned), .wait)
    }

    /// Before the others' look is known the limit is generous; never tighter than the measured floor.
    func testLimit() {
        XCTAssertNil(IdentityMatch.Model().limit)
        XCTAssertEqual(IdentityMatch.Model(own: 0.1).limit!, 0.6, accuracy: 0.001)
        XCTAssertEqual(IdentityMatch.Model(own: 0.2, others: 0.9).limit!, 0.55, accuracy: 0.001)
    }

    func testSharpMoveCanMatchBeyondTheLocalSearchRadius() {
        let candidates = [C(position: 0.16, appearance: 0.45), C(position: 0.36, appearance: 0.29)]
        XCTAssertEqual(IdentityMatch.clearAppearanceMatch(candidates, model: learned), 1)
        XCTAssertNil(IdentityMatch.clearAppearanceMatch(
            candidates + [C(position: 0.32, appearance: 0.31)], model: learned
        ))
    }

    func testRecoveryFindsTheSameAppearanceAwayFromTheLastPosition() {
        var recovery = IdentityMatch.Recovery()
        let people = [C(position: 0.04, appearance: 0.8), C(position: 0.55, appearance: 0.30)]
        let centers = [CGPoint(x: 0.2, y: 0.25), CGPoint(x: 0.8, y: 0.25)]
        XCTAssertNil(recovery.observe(people, centers: centers, reach: 0.15, model: .init()))
        XCTAssertEqual(recovery.observe(people, centers: centers, reach: 0.15, model: .init()), 1)
    }

    func testAmbiguousRecoveryClearsThePreviousMatch() {
        var recovery = IdentityMatch.Recovery()
        let clear = [C(position: 0.55, appearance: 0.3)]
        let center = [CGPoint(x: 0.8, y: 0.25)]
        XCTAssertNil(recovery.observe(clear, centers: center, reach: 0.15, model: learned))
        let ambiguous = clear + [C(position: 0.35, appearance: 0.32)]
        XCTAssertNil(recovery.observe(ambiguous, centers: center + [CGPoint(x: 0.5, y: 0.25)],
                                      reach: 0.15, model: learned))
        XCTAssertNil(recovery.observe(clear, centers: center, reach: 0.15, model: learned))
        XCTAssertEqual(recovery.observe(clear, centers: center, reach: 0.15, model: learned), 0)
    }

    func testBodyContinuitySurvivesATurnButRejectsAnAmbiguousMatch() {
        let previous = CGRect(x: 0.30, y: 0.25, width: 0.20, height: 0.42)
        let turned = CGRect(x: 0.34, y: 0.26, width: 0.15, height: 0.40)
        let distant = turned.offsetBy(dx: 0.32, dy: 0)
        XCTAssertEqual(IdentityMatch.continuingBody(previous: previous, boxes: [distant, turned]), 1)
        XCTAssertNil(IdentityMatch.continuingBody(previous: previous, boxes: [turned, previous]))
        XCTAssertNil(IdentityMatch.continuingBody(previous: previous, boxes: [distant]))
    }

    func testTorsoSuppliesFramingWhenFaceIsHidden() throws {
        let shoulder = CGPoint(x: 0.42, y: 0.35)
        let hip = CGPoint(x: 0.44, y: 0.62)
        let point = try XCTUnwrap(TrackedPerson.framingEye(face: nil, shoulders: shoulder, hips: hip))
        XCTAssertEqual(point.x, 0.42, accuracy: 0.001)
        XCTAssertEqual(point.y, 0.25, accuracy: 0.001)
    }

    /// Following by name: the best fit, only if clearly better than the next person.
    func testFindingANamedPerson() {
        XCTAssertEqual(IdentityMatch.find([0.8, 0.3, 0.9]), 1)
        XCTAssertNil(IdentityMatch.find([0.5, 0.52]))
        XCTAssertEqual(IdentityMatch.find([nil]), 0)       // the only person in the shot
        XCTAssertNil(IdentityMatch.find([nil, nil]))
        XCTAssertNil(IdentityMatch.find([0.9, nil]))       // one unknown, one who looks wrong
        XCTAssertNil(IdentityMatch.find([]))
    }
}

final class AppearanceTests: XCTestCase {
    func picture() -> CGImage {
        let w = 640, h = 360
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Left: red and white stripes. Right: a blue block with a yellow circle.
        for i in 0..<10 {
            ctx.setFillColor(i % 2 == 0 ? CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 60 + i * 12, y: 60, width: 12, height: 240))
        }
        ctx.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 420, y: 60, width: 120, height: 240))
        ctx.setFillColor(CGColor(red: 1, green: 0.9, blue: 0.1, alpha: 1)); ctx.fillEllipse(in: CGRect(x: 440, y: 120, width: 80, height: 80))
        return ctx.makeImage()!
    }

    func testLooksCompare() throws {
        let img = picture()
        let left = CGRect(x: 60.0 / 640, y: 60.0 / 360, width: 120.0 / 640, height: 240.0 / 360)
        let right = CGRect(x: 420.0 / 640, y: 60.0 / 360, width: 120.0 / 640, height: 240.0 / 360)
        let a = try XCTUnwrap(Appearance.of(img, box: left))
        let nudged = try XCTUnwrap(Appearance.of(img, box: left.offsetBy(dx: 0.01, dy: 0.01)))
        let b = try XCTUnwrap(Appearance.of(img, box: right))
        let same = try XCTUnwrap(a.distance(to: nudged)), other = try XCTUnwrap(a.distance(to: b))
        XCTAssertLessThan(same, other * 0.8, "the same thing nudged should look far more alike than a different thing")
        XCTAssertNil(Appearance.of(img, box: CGRect(x: 0.5, y: 0.5, width: 0.01, height: 0.01)), "too small to tell")
    }

    func testNoPeopleInAnEmptyPicture() {
        XCTAssertTrue(AutoTracker.detect(picture()).isEmpty)
    }
}

final class TrackingMotionTests: XCTestCase {
    private func correct(_ motion: inout TrackingMotion, pan: Double, tilt: Double = 0, at time: TimeInterval) {
        motion.correct(panError: pan, tiltError: tilt, latestPanError: pan, latestTiltError: tilt, at: time)
    }

    func testExplicitReframeZoomsOutForFullAndInForWaist() throws {
        var full = ShotReframe(now: Date())
        XCTAssertLessThan(try XCTUnwrap(full.nextZoom(target: ShotSize.full.scale, measured: ShotSize.waist.scale)), 0)
        XCTAssertNil(full.nextZoom(target: ShotSize.full.scale, measured: ShotSize.full.scale))
        var waist = ShotReframe(now: Date())
        XCTAssertGreaterThan(try XCTUnwrap(waist.nextZoom(target: ShotSize.waist.scale, measured: ShotSize.full.scale)), 0)
        XCTAssertNil(waist.nextZoom(target: ShotSize.waist.scale, measured: 0.27), "An overshoot ends the explicit move.")
    }

    func testSmallMovementsAndBriefExcursionsHoldTheShot() {
        var motion = TrackingMotion()
        correct(&motion, pan: 0.10, tilt: -0.11, at: 0)
        correct(&motion, pan: 0.22, tilt: -0.16, at: 0.1)
        correct(&motion, pan: 0.105, tilt: -0.11, at: 0.3)
        correct(&motion, pan: 0.22, tilt: -0.16, at: 0.5)
        XCTAssertTrue(motion.isStopped)
    }

    func testSustainedMovementRampsAndBrakesOnTheLatestFrame() {
        var motion = TrackingMotion()
        correct(&motion, pan: 0.30, tilt: 0.30, at: 0)
        correct(&motion, pan: 0.30, tilt: 0.30, at: 0.4)
        XCTAssertEqual(motion.pan, (1.0 / 24).squareRoot(), accuracy: 0.001)
        correct(&motion, pan: 0.30, tilt: 0.30, at: 0.5)
        correct(&motion, pan: 0.30, tilt: 0.30, at: 0.6)
        XCTAssertEqual(motion.pan, (3.0 / 24).squareRoot(), accuracy: 0.001)
        XCTAssertEqual(motion.tilt, (2.0 / 20).squareRoot(), accuracy: 0.001)

        motion.correct(panError: 0.25, tiltError: 0.16, latestPanError: 0.05, latestTiltError: 0.06, at: 0.7)
        XCTAssertTrue(motion.isStopped)
    }

    func testOrdinaryPanBeginsAfterTwoConsistentObservations() {
        var motion = TrackingMotion()
        correct(&motion, pan: 0.15, at: 0)
        XCTAssertTrue(motion.isStopped)
        correct(&motion, pan: 0.15, at: 0.2)
        XCTAssertGreaterThan(motion.pan, 0)
        correct(&motion, pan: 0.04, at: 0.3)
        XCTAssertTrue(motion.isStopped)
    }

    func testFastTravelStartsCorrectionSoonerThanOrdinaryDrift() {
        var fast = TrackingMotion()
        var slow = TrackingMotion()
        for time in [0.0, 0.12] {
            fast.correct(panError: 0.10, tiltError: 0, latestPanError: 0.14, latestTiltError: 0,
                         panVelocity: 0.6, at: time)
            correct(&slow, pan: 0.14, at: time)
        }
        XCTAssertGreaterThan(fast.pan, 0)
        XCTAssertTrue(slow.isStopped)
        fast.correct(panError: 0.20, tiltError: 0, latestPanError: 0.03, latestTiltError: 0,
                     panVelocity: -0.6, at: 0.24)
        XCTAssertTrue(fast.isStopped)
    }

    func testSubjectNearEdgeRampsBeyondOrdinaryPanSpeed() {
        var motion = TrackingMotion()
        for frame in 0...7 {
            correct(&motion, pan: -0.44, at: Double(frame) * 0.1)
        }
        XCTAssertEqual(motion.pan, -(6.0 / 24).squareRoot(), accuracy: 0.001)
    }

    func testDirectionChangeWaitsForTheCameraToSettleBeforeReversing() {
        var motion = TrackingMotion()
        correct(&motion, pan: 0.25, at: 0)
        correct(&motion, pan: 0.25, at: 0.4)
        XCTAssertGreaterThan(motion.pan, 0)
        correct(&motion, pan: -0.25, at: 0.5)
        correct(&motion, pan: -0.25, at: 0.9)
        correct(&motion, pan: -0.25, at: 1.0)
        XCTAssertTrue(motion.isStopped)
        correct(&motion, pan: -0.25, at: 1.4)
        XCTAssertLessThan(motion.pan, 0)
    }

    func testUnconfirmedOrMismatchedSubjectDoesNotResumeAfterGap() {
        XCTAssertFalse(TrackingMotion.canKeepSubject(gap: 1, confirmedAppearance: false, distance: nil))
        XCTAssertFalse(TrackingMotion.canKeepSubject(gap: 0.2, confirmedAppearance: false, distance: 0.9))
        XCTAssertTrue(TrackingMotion.canKeepSubject(gap: 1, confirmedAppearance: true, distance: 0.25))
    }
}

final class SubjectMotionTests: XCTestCase {
    func testPredictionKeepsFastSubjectWithinMatchingRange() {
        let start = CGPoint(x: 0.30, y: 0.5)
        let recent = CGPoint(x: 0.42, y: 0.5)
        let next = CGPoint(x: 0.56, y: 0.5)
        var motion = SubjectMotion()
        motion.observe(recent, relativeTo: start, elapsed: 0.15)
        let predicted = motion.predict(from: recent, elapsed: 0.17)

        let model = IdentityMatch.Model(own: nil, others: nil)
        XCTAssertEqual(IdentityMatch.choose([.init(position: abs(next.x - recent.x), appearance: nil)],
                                            reach: 0.10, gone: 0.17, model: model), .wait)
        XCTAssertEqual(IdentityMatch.choose([.init(position: abs(next.x - predicted.x), appearance: nil)],
                                            reach: 0.10, gone: 0.17, model: model), .take(0, sure: false))
    }

    func testPredictionIsBoundedAndAdaptsToReversalAndStop() {
        let first = CGPoint(x: 0.20, y: 0.20)
        let second = CGPoint(x: 0.40, y: 0.40)
        var motion = SubjectMotion()
        motion.observe(second, relativeTo: first, elapsed: 0.10)
        let predicted = motion.predict(from: second, elapsed: 0.40)
        XCTAssertEqual(predicted.x, second.x + 0.16, accuracy: 0.001)
        XCTAssertEqual(predicted.y, second.y + 0.10, accuracy: 0.001)
        XCTAssertEqual(motion.predict(from: second, elapsed: 0.5), second)

        motion.observe(first, relativeTo: second, elapsed: 0.10)
        XCTAssertLessThan(motion.predict(from: first, elapsed: 0.12).x, first.x)
        motion.observe(first, relativeTo: first, elapsed: 0.10)
        XCTAssertEqual(motion.predict(from: first, elapsed: 0.12), first)
    }
}

final class CameraMotionFeedbackTests: XCTestCase {
    func testCompensationSurvivesALateReplyAndFadesWhenRepliesStop() {
        var compensation = SteeringCompensation()
        let point = CGPoint(x: 0.65, y: 0.5)
        compensation.update(CGPoint(x: -0.2, y: 0), at: 1)
        let corrected = compensation.apply(to: point)
        XCTAssertLessThan(corrected.x, point.x)

        compensation.update(nil, at: 1.15)
        XCTAssertEqual(compensation.apply(to: point), corrected)
        compensation.update(nil, at: 1.30)
        let fading = compensation.apply(to: point)
        XCTAssertGreaterThan(fading.x, corrected.x)
        XCTAssertLessThan(fading.x, point.x)

        for i in 1...6 { compensation.update(nil, at: 1.30 + Double(i) * 0.1) }
        XCTAssertEqual(compensation.apply(to: point), point)
        XCTAssertFalse(compensation.isAvailable)
    }

    func testMeasuredPanAndTiltMoveAStationarySubjectInTheOppositeImageDirections() throws {
        var feedback = CameraMotionFeedback()
        feedback.record(.init(time: 1, pan: 0, tilt: 0, horizontalFOV: 58))
        feedback.record(.init(time: 1.25, pan: 8, tilt: 4, horizontalFOV: 58))
        let projected = try XCTUnwrap(feedback.project(CGPoint(x: 0.5, y: 0.5), from: 1, to: 1.25))
        XCTAssertLessThan(projected.x, 0.5)
        XCTAssertGreaterThan(projected.y, 0.5)
        let reversed = try XCTUnwrap(feedback.project(projected, from: 1.25, to: 1))
        XCTAssertEqual(reversed.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(reversed.y, 0.5, accuracy: 0.001)
    }

    func testInterpolatesPoseAndRejectsStaleFeedback() throws {
        var feedback = CameraMotionFeedback()
        feedback.record(.init(time: 1, pan: 0, tilt: 0, horizontalFOV: 58))
        feedback.record(.init(time: 1.4, pan: 8, tilt: 0, horizontalFOV: 58))
        let point = CGPoint(x: 0.5, y: 0.5)
        let halfway = try XCTUnwrap(feedback.project(point, from: 1, to: 1.2))
        let full = try XCTUnwrap(feedback.project(point, from: 1, to: 1.4))
        XCTAssertGreaterThan(halfway.x, full.x)
        XCTAssertLessThan(halfway.x, point.x)
        XCTAssertNil(feedback.project(point, from: 0.8, to: 1.4))
        XCTAssertNil(feedback.project(point, from: 1, to: 2))
    }
}
