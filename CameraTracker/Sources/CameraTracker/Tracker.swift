// Adapted from Churchfront Video (Copyright 2026 Churchfront LLC) for the standalone Camera Tracker.
import Foundation
import Combine
import Vision
import CameraControl

/// The three follow shots a broadcast camera operator works with, and how each is framed.
///
/// Framing follows standard broadcast practice:
/// - Eyes sit on or near the upper third line, with modest headroom (more room above the
///   head on wide shots, less on close ones), never the head in the middle of the frame.
/// - Frame edges cut between joints, not at them: a shoulders-up shot ends at mid-chest,
///   a waist-up shot just below the waist, a full-length shot leaves a little room under
///   the feet. Never at the neck, elbows, knees or ankles.
/// - Lead room (looking or walking room): a person facing or moving to one side gets more
///   space on that side, so they aren't walking into the edge of the frame.
/// - The camera doesn't chase every small move. It lets the person move a little inside the
///   frame, eases into and out of each move, and settles rather than hunting.
/// - Shot size stays consistent as people walk nearer or farther, with slow zooms.
///
/// Sizes are measured by the head: the drop from the eyes to the shoulders as a share of the
/// frame height. That stays visible in every shot size, and grows as the shot gets tighter.
enum ShotSize: String, CaseIterable, Identifiable {
    case shoulders, waist, full
    var id: String { rawValue }

    var name: String {
        switch self {
        case .shoulders: return "Shoulders up"
        case .waist: return "Waist up"
        case .full: return "Full length"
        }
    }
    var short: String {
        switch self { case .shoulders: return "Close"; case .waist: return "Waist"; case .full: return "Full" }
    }

    /// The built-in framing rule for this size.
    var standard: FramingRule {
        switch self {
        case .shoulders: return FramingRule(eyeLine: 0.29, scale: 0.36)
        case .waist: return FramingRule(eyeLine: 0.29, scale: 0.21)
        case .full: return FramingRule(eyeLine: 0.12, scale: 0.097)
        }
    }

    /// Where the eyes sit, down from the top of the frame (0 to 1).
    var eyeLine: Double { standard.eyeLine ?? 0.3 }
    /// Eyes to shoulders as a share of frame height, the standard for this size.
    var scale: Double { standard.scale ?? 0.2 }
    /// The size a framing is closest to, from its head scale and what's in shot.
    static func classify(scale: Double?, anklesInShot: Bool, hipsInShot: Bool) -> ShotSize? {
        if let s = scale {
            if s < 0.145 { return .full }      // between the full and waist standards
            if s < 0.275 { return anklesInShot ? .full : .waist }
            return hipsInShot ? .waist : .shoulders
        }
        if anklesInShot { return .full }
        return hipsInShot ? .waist : nil
    }
}

/// One person found in a frame. Coordinates are normalized with the origin top left.
struct TrackedPerson {
    var box: CGRect
    /// Between the eyes (or the nose, or the ears).
    var eye: CGPoint
    var shoulderCenterX: CGFloat? = nil
    var upperBody: IdentityMatch.UpperBody?
    var appearanceBox: CGRect?
    var steeringPoint: CGPoint { CGPoint(x: shoulderCenterX ?? eye.x, y: eye.y) }

    static func framingEye(face: CGPoint?, shoulders: CGPoint?, hips: CGPoint?) -> CGPoint? {
        if let face { return face }
        guard let shoulders else { return nil }
        let drop = hips.map { min(0.20, max(0.025, ($0.y - shoulders.y) / 2.7)) } ?? 0.05
        return CGPoint(x: shoulders.x, y: max(0, shoulders.y - drop))
    }
    /// Eyes to shoulders, as a share of frame height. Nil when the body landmarks aren't clear.
    var scale: Double?
    var hipsInShot = false
    var anklesInShot = false
    /// -1 facing left in the picture, 1 facing right, 0 toward the camera or unclear.
    var facing = 0
    /// What they look like, for telling people apart. Nil when they're too small to tell.
    var appearance: Appearance?

    var size: ShotSize? { ShotSize.classify(scale: scale, anklesInShot: anklesInShot, hipsInShot: hipsInShot) }
}

/// Auto tracking: a camera follows one person around the stage.
///
/// It watches the camera preview, finds people and their
/// body landmarks in each frame with Apple's Vision framework, keeps hold of the one it was
/// told to follow, works out whether the shot is shoulders up, waist up or full length, and
/// pans, tilts and optionally zooms to frame them the way a broadcast operator would (see
/// ShotSize). Any manual move of that camera (joystick, shot, preset, home) ends tracking at
/// once. Manual zoom also stops tracking.
final class AutoTracker: ObservableObject {

    enum Phase: String { case starting, following, searching }

    struct Session {
        let camera: UUID
        let token = UUID()
        var phase: Phase = .starting
        var target: TrackedPerson?
        /// The shot it's framing to, and the head scale to hold (the standard for the size,
        /// or whatever the volunteer zoomed to).
        var size: ShotSize = .waist
        var holdScale: Double?
        /// What the person asked for; nil means work it out from the shot when tracking starts.
        var asked: ShotSize?
        var pick: CGPoint?
        var framingPoint: CGPoint?
        var lastFrameAt: TimeInterval?
        var subjectMotion = SubjectMotion()
        var lastDriveAt: TimeInterval?
        var positionFeedback = CameraMotionFeedback()
        var positionReadPending = false
        var usingPositionFeedback: Bool?
        var feedbackChangedAt: TimeInterval?
        var steeringCompensation = SteeringCompensation()
        var lastSeen = Date()
        var started = Date()
        var readyAfter = Date.distantPast
        var motion = TrackingMotion()
        var recovery = IdentityMatch.Recovery()
        var shotReframe: ShotReframe?
        var zoomWrongSince: Date?
        var zoomReadyAfter = Date.distantPast

        var reference: Appearance?
        var gallery: [Appearance] = []
        var anchors = 1
        var galleryAt = Date.distantPast
        /// How much their own look varies, and how different the people near them look.
        var ownLook: Double?, otherLook: Double?
        /// Since when they've been the only person around (then it's safe to learn their look).
        var aloneSince: Date?
    }

    @Published private(set) var sessions: [UUID: Session] = [:]

    private var feeds: [UUID: AnyCancellable] = [:]
    private var busy = false
    private var waiters: [UUID: [(String?) -> Void]] = [:]
    private var timer: Timer?
    private let vision = DispatchQueue(label: "camera-tracker.vision", qos: .userInitiated)

    let diagnostics = TrackingDiagnostics()
    private let ptz: PTZController
    private var previewDelay = 0.45
    var autoZoom = false
    var ptzEnabled = false {
        didSet {
            guard oldValue != ptzEnabled, !sessions.isEmpty else { return }
            diagnostics.record(ptzEnabled ? "Camera movement available." : "Camera movement paused.")
            guard !ptzEnabled else { return }
            for id in Array(sessions.keys) {
                ptz.cancelTrackingMotion(camera: id)
                sessions[id]?.motion = TrackingMotion()
                sessions[id]?.subjectMotion = SubjectMotion()
                sessions[id]?.readyAfter = .distantPast
                sessions[id]?.zoomWrongSince = nil
                sessions[id]?.shotReframe = nil
                sessions[id]?.positionFeedback = CameraMotionFeedback()
                sessions[id]?.usingPositionFeedback = nil
                sessions[id]?.feedbackChangedAt = nil
                sessions[id]?.steeringCompensation = SteeringCompensation()
            }
        }
    }

    init(ptz: PTZController) {
        self.ptz = ptz
        if let saved = UserDefaults.standard.object(forKey: "cameraTrackingPreviewDelay") as? Double {
            previewDelay = min(1.5, max(0.1, saved))
        }
        attach()
    }

    func setPreviewDelay(_ delay: TimeInterval) {
        previewDelay = min(1.5, max(0.1, delay))
        diagnostics.record(String(format: "Preview delay estimate: %.2f s.", previewDelay))
    }

    /// Hooks the tracker to the camera controls. Called once at launch.
    func attach() {
        ptz.onManualMove = { [weak self] id in self?.stop(id) }
        ptz.onManualZoom = { [weak self] id in self?.stop(id) }
    }


    /// Start following someone on a camera. `point` (0 to 1, top left) picks the person
    /// nearest it; without one, the person nearest the middle. `size` frames them as that
    /// shot; without one, as whichever shot the camera is closest to now. `done` gets nil
    /// once someone is found, or the reason no one was.
    func start(_ camera: PTZCamera, frames: AnyPublisher<CGImage, Never>,
               at point: CGPoint? = nil, size: ShotSize? = nil, done: ((String?) -> Void)? = nil) {
        stop(camera.id)
        var s = Session(camera: camera.id)
        s.pick = point
        s.asked = size
        if let a = s.asked { s.size = a }
        sessions[camera.id] = s
        if let done { waiters[camera.id, default: []].append(done) }
        diagnostics.record("Tracking started. Waiting for a subject.")
        feeds[camera.id] = frames.sink { [weak self] img in self?.frame(img, camera.id) }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        }
    }

    /// Reframe a tracking camera as a different shot size.
    func setSize(_ id: UUID, _ size: ShotSize) {
        guard var s = sessions[id] else { return }
        s.asked = size
        s.size = size
        s.holdScale = size.scale
        // Give a deliberate shot change its own short zoom sequence.
        ptz.cancelTrackingMotion(camera: id)
        s.motion = TrackingMotion()
        s.shotReframe = ptzEnabled ? ShotReframe(now: Date()) : nil
        s.zoomWrongSince = nil
        s.zoomReadyAfter = .distantPast
        sessions[id] = s
    }

    /// Pin the appearance extracted from the latest confirmed frame for this tracking session.
    func captureReference(_ id: UUID) -> Bool {
        guard var session = sessions[id], session.phase == .following,
              Date().timeIntervalSince(session.lastSeen) < TrackingMotion.observationLifetime,
              let appearance = session.target?.appearance else { return false }
        session.reference = appearance
        sessions[id] = session
        return true
    }

    func stop(_ id: UUID) {
        guard sessions.removeValue(forKey: id) != nil else { return }
        feeds[id] = nil
        diagnostics.record("Tracking ended.")
        ptz.cancelTrackingMotion(camera: id)
        finish(id, "Tracking was stopped.")
        if sessions.isEmpty { timer?.invalidate(); timer = nil }
    }

    func stopAll() { for id in sessions.keys { stop(id) } }

    // MARK: Frames

    private func frame(_ img: CGImage, _ id: UUID) {
        guard let session = sessions[id], Date() >= session.readyAfter, !busy else { return }
        let token = session.token, readyAfter = session.readyAfter
        let frameAt = ProcessInfo.processInfo.systemUptime
        let motionDeadline = DispatchTime.now() + TrackingMotion.observationLifetime
        busy = true
        vision.async { [weak self] in
            let people = Self.detect(img)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard let current = self.sessions[id], current.token == token,
                      current.readyAfter == readyAfter,
                      DispatchTime.now() < motionDeadline else { return }
                self.update(id, people, frameAt: frameAt, motionDeadline: motionDeadline)
            }
        }
    }

    /// People in a frame, with their landmarks where Vision can see them.
    static func detect(_ img: CGImage) -> [TrackedPerson] {
        let pose = VNDetectHumanBodyPoseRequest()
        let rects = VNDetectHumanRectanglesRequest()
        rects.upperBodyOnly = true
        do { try VNImageRequestHandler(cgImage: img).perform([pose, rects]) } catch { return [] }

        var found: [TrackedPerson] = []
        for o in pose.results ?? [] {
            guard let pts = try? o.recognizedPoints(.all) else { continue }
            func at(_ j: VNHumanBodyPoseObservation.JointName, _ min: Float = 0.3) -> CGPoint? {
                guard let p = pts[j], p.confidence >= min else { return nil }
                return CGPoint(x: p.location.x, y: 1 - p.location.y)
            }
            func mid(_ a: CGPoint?, _ b: CGPoint?) -> CGPoint? {
                switch (a, b) {
                case let (a?, b?): return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                default: return a ?? b
                }
            }
            let eyes = mid(at(.leftEye), at(.rightEye))
            let ears = mid(at(.leftEar), at(.rightEar))
            let face = eyes ?? at(.nose) ?? ears
            let ls = at(.leftShoulder), rs = at(.rightShoulder)
            let neck = at(.neck)
            let shoulders = mid(ls, rs) ?? neck
            let hip = mid(at(.leftHip), at(.rightHip)) ?? at(.root)
            // When the face turns away, keep the pose and estimate headroom from the torso.
            guard let eye = TrackedPerson.framingEye(face: face, shoulders: shoulders, hips: hip) else { continue }
            let all = pts.values.filter { $0.confidence >= 0.3 }.map { CGPoint(x: $0.location.x, y: 1 - $0.location.y) }
            guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(), let maxY = all.map(\.y).max() else { continue }
            // Shot size in one unit (the eyes-to-shoulders drop), measured from the longest span in
            // view, since a small span is only a few pixels on a wide shot: eyes to ankles (about
            // 7.8 times eyes to shoulders on a standing adult), eyes to hips (about 3.7 times;
            // both measured on the stage cameras with Vision's own joints),
            // else eyes to shoulders. Taking the larger of the long spans keeps someone sitting
            // down (whose eyes-to-ankles is shorter) from looking far away.
            let ankle = mid(at(.leftAnkle), at(.rightAnkle))
            var long: [Double] = []
            if let a = ankle, a.y - eye.y > 0.05 { long.append(Double(a.y - eye.y) / 7.8) }
            if let h = hip, h.y - eye.y > 0.03 { long.append(Double(h.y - eye.y) / 3.7) }
            let short = shoulders.map { Double($0.y - eye.y) }.flatMap { $0 > 0.01 ? $0 : nil }
            let scale: Double? = face == nil ? nil : (long.max() ?? short)
            // Top of the head is about half the eyes-to-shoulders drop above the eyes.
            let top = eye.y - CGFloat(scale ?? 0.05) * 0.6
            var p = TrackedPerson(box: CGRect(x: minX, y: top, width: max(0.02, maxX - minX), height: max(0.02, maxY - top)),
                                  eye: eye, scale: scale)
            if let ls, let rs {
                p.shoulderCenterX = (ls.x + rs.x) / 2
            } else if let neck {
                p.shoulderCenterX = neck.x
            }
            // The head and shoulders still provide a stable anchor behind a lectern or greenery.
            if let face, let shoulders, let ls, let rs, shoulders.y - face.y > 0.018 {
                let span = shoulders.y - face.y
                p.upperBody = .init(center: shoulders, height: span)
                let width = max(span * 1.2, abs(ls.x - rs.x) * 0.85)
                let top = face.y - span * 0.55
                p.appearanceBox = CGRect(x: shoulders.x - width / 2, y: top,
                                         width: width, height: shoulders.y + span * 0.30 - top)
            }
            p.hipsInShot = at(.root) != nil || at(.leftHip) != nil || at(.rightHip) != nil
            p.anklesInShot = at(.leftAnkle) != nil || at(.rightAnkle) != nil
            // Facing: the nose sits off the line between the shoulders on the side they face.
            if let nose = at(.nose), let l = ls, let r = rs {
                let w = abs(l.x - r.x)
                let off = (nose.x - (l.x + r.x) / 2) / max(w, 0.01)
                if w > 0.02, abs(off) > 0.3 { p.facing = off > 0 ? 1 : -1 }
            } else if at(.leftEar) != nil, at(.rightEar) == nil, let n = at(.nose), let e = at(.leftEar) {
                p.facing = n.x > e.x ? 1 : -1  // profile: only one ear shows
            } else if at(.rightEar) != nil, at(.leftEar) == nil, let n = at(.nose), let e = at(.rightEar) {
                p.facing = n.x > e.x ? 1 : -1
            }
            found.append(p)
        }
        // People too small or turned away for landmarks still show as a body: follow them by
        // their outline (no shot size or zoom from these).
        for r in rects.results ?? [] where r.confidence > 0.3 {
            let b = r.boundingBox
            let box = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
            if found.contains(where: { $0.box.intersects(box) && box.contains($0.steeringPoint) }) { continue }
            found.append(TrackedPerson(box: box, eye: CGPoint(x: box.midX, y: box.minY + box.height * 0.12)))
        }
        // What each person looks like (the biggest few in the shot), to tell them apart.
        let biggest = found.indices.sorted { found[$0].box.width * found[$0].box.height > found[$1].box.width * found[$1].box.height }
        for i in biggest.prefix(6) {
            let person = found[i]
            found[i].appearance = person.appearanceBox.flatMap { Appearance.of(img, box: $0) }
                ?? Appearance.of(img, box: person.box)
        }
        return found
    }

    private func update(_ id: UUID, _ people: [TrackedPerson], frameAt: TimeInterval, motionDeadline: DispatchTime) {
        guard var s = sessions[id] else { return }
        let now = Date()

        if s.target == nil {
            let p = s.pick ?? CGPoint(x: 0.5, y: 0.5)
            let eligible = s.pick == nil ? people : people.filter { $0.box.insetBy(dx: -0.035, dy: -0.035).contains(p) }
            let pick = eligible.min { dist($0.box.center, p) < dist($1.box.center, p) }
            if let pick {
                s.target = pick
                s.framingPoint = pick.steeringPoint
                s.lastFrameAt = frameAt
                diagnostics.record("Subject acquired.")
                // Frame as asked; otherwise keep the shot the volunteer set up: its size class for
                // headroom and lead room, and its exact size to hold (no zoom at the start).
                s.size = s.asked ?? pick.size ?? .waist
                s.holdScale = s.asked != nil ? s.size.scale : pick.scale
                s.lastSeen = now
                s.phase = .following
                if s.gallery.isEmpty, let look = pick.appearance { s.gallery = [look]; s.anchors = 1; s.galleryAt = now }
                sessions[id] = s
                finish(id, nil)
                return
            }
            sessions[id] = s
            if now.timeIntervalSince(s.started) > 4 {
                finish(id, "No person found. Tracking stopped.")
                stop(id)
            }
            return
        }

        // Keep hold of the same person: by where they were and by what they look like.
        let last = s.target!
        let gone = max(0, now.timeIntervalSince(max(s.lastSeen, s.readyAfter)))
        let reach = min(0.22, max(0.10, last.box.width * 0.65))
        let model = IdentityMatch.Model(own: s.ownLook, others: s.otherLook)
        var appearances = s.gallery
        if let reference = s.reference { appearances.append(reference) }
        let lastImageTime = s.lastFrameAt.map { $0 - previewDelay }
        let imageTime = frameAt - previewDelay
        let elapsed = s.lastFrameAt.map { frameAt - $0 } ?? 0
        let compensatedCenter = lastImageTime.flatMap {
            s.positionFeedback.project(last.box.center, from: $0, to: imageTime)
        }
        let projectedCenter = compensatedCenter ?? last.box.center
        // The frame may have been captured while the camera was still moving. Learn velocity
        // from those frames only when we can remove the measured camera motion.
        let recentDrive = s.lastDriveAt.map { imageTime < $0 + 0.25 } ?? false
        let canEstimateMotion = !ptzEnabled || compensatedCenter != nil || !recentDrive
        if !canEstimateMotion { s.subjectMotion = SubjectMotion() }
        let expectedCenter = s.subjectMotion.predict(from: projectedCenter, elapsed: elapsed)
        let projectedBox = last.box.offsetBy(dx: projectedCenter.x - last.box.midX,
                                              dy: projectedCenter.y - last.box.midY)
        let priorBox = projectedBox.offsetBy(dx: expectedCenter.x - projectedCenter.x,
                                             dy: expectedCenter.y - projectedCenter.y)
        let shift = CGPoint(x: expectedCenter.x - last.box.midX, y: expectedCenter.y - last.box.midY)
        let expectedUpperBody = last.upperBody.map {
            IdentityMatch.UpperBody(center: CGPoint(x: $0.center.x + shift.x, y: $0.center.y + shift.y),
                                    height: $0.height)
        }
        let bodies = people.map(\.upperBody)
        let upperBodyMatch = expectedUpperBody.flatMap {
            IdentityMatch.continuingUpperBody(previous: $0, bodies: bodies, elapsed: elapsed)
        }
        let candidates = people.map { p in
            let position: Double
            if let expectedUpperBody, let body = p.upperBody {
                position = dist(body.center, expectedUpperBody.center)
            } else {
                position = dist(p.box.center, expectedCenter)
            }
            return IdentityMatch.Candidate(position: position, appearance: p.appearance?.distance(to: appearances))
        }
        // After a gap, use appearance across the whole frame, with the camera stationary.
        if s.phase == .searching || gone >= TrackingMotion.observationLifetime {
            if s.phase != .searching {
                ptz.cancelTrackingMotion(camera: id)
                diagnostics.record("Tracking image gap. Holding the shot.")
            }
            s.steeringCompensation = SteeringCompensation()
            let briefMatch = IdentityMatch.briefRecovery(candidates, boxes: people.map(\.box),
                                                         previous: projectedBox, elapsed: elapsed, model: model)
            if let i = upperBodyMatch ?? briefMatch ?? s.recovery.observe(candidates, centers: people.map { $0.box.center },
                                                        reach: reach, model: model) {
                s.recovery = IdentityMatch.Recovery()
                s.target = people[i]
                s.framingPoint = people[i].steeringPoint
                s.lastFrameAt = frameAt
                diagnostics.record(i == upperBodyMatch ? "Subject reacquired using head and shoulders."
                                                       : "Subject reacquired by appearance.")
                s.lastSeen = now
                s.phase = .following
                s.motion = TrackingMotion()
                steer(&s, people[i], now: now, imageTime: imageTime, motionDeadline: motionDeadline)
            } else {
                s.phase = .searching
                s.motion = TrackingMotion()
            }
            s.subjectMotion = SubjectMotion()
            s.zoomWrongSince = nil
            s.aloneSince = nil
            sessions[id] = s
            return
        }

        var choice = IdentityMatch.choose(candidates, reach: reach, gone: gone, model: model)
        if choice == .wait, expectedCenter != projectedCenter {
            var lastPositionCandidates = candidates
            for i in people.indices {
                lastPositionCandidates[i].position = dist(people[i].box.center, projectedCenter)
            }
            choice = IdentityMatch.choose(lastPositionCandidates, reach: reach, gone: gone, model: model)
        }
        if case let .take(i, sure) = choice,
           !TrackingMotion.canKeepSubject(gap: gone, confirmedAppearance: sure, distance: candidates[i].appearance) {
            choice = .wait
        }
        if let i = upperBodyMatch {
            // A full-body crop can change abruptly when foliage hides the lower body.
            if choice != .take(i, sure: true) { choice = .take(i, sure: false) }
        } else if let i = IdentityMatch.clearAppearanceMatch(candidates, model: model) {
            choice = .take(i, sure: true)
        }
        if choice == .wait, s.phase == .following, gone < TrackingMotion.observationLifetime,
           let i = IdentityMatch.continuingBody(previous: priorBox, boxes: people.map(\.box))
                ?? IdentityMatch.continuingBody(previous: projectedBox, boxes: people.map(\.box)) {
            choice = .take(i, sure: false)
        }
        if case let .take(i, sure) = choice {
            let next = people[i]
            learn(&s, next, candidates, i, sure: sure, reach: reach, gone: gone, now: now)
            if canEstimateMotion {
                if let previous = last.upperBody, let measured = next.upperBody {
                    let center = CGPoint(x: previous.center.x + projectedCenter.x - last.box.midX,
                                         y: previous.center.y + projectedCenter.y - last.box.midY)
                    s.subjectMotion.observe(measured.center, relativeTo: center, elapsed: elapsed)
                } else {
                    s.subjectMotion.observe(next.box.center, relativeTo: projectedCenter, elapsed: elapsed)
                }
            }
            s.target = next
            s.lastSeen = now
            s.phase = .following
            let point = next.steeringPoint
            let smoothed = s.framingPoint ?? point
            let previous = lastImageTime.flatMap {
                s.positionFeedback.project(smoothed, from: $0, to: imageTime)
            } ?? smoothed
            s.lastFrameAt = frameAt
            let panWeight = abs(s.subjectMotion.horizontalSpeed) >= 0.24 ? 0.85 : 0.65
            s.framingPoint = CGPoint(x: previous.x + (point.x - previous.x) * panWeight,
                                     y: previous.y + (point.y - previous.y) * 0.60)
            steer(&s, next, now: now, imageTime: imageTime, motionDeadline: motionDeadline)
        } else {
            diagnostics.record(people.isEmpty ? "Subject not visible. Holding the shot."
                                              : "Subject match uncertain. Holding the shot.")
            ptz.cancelTrackingMotion(camera: id)
            s.motion = TrackingMotion()
            s.subjectMotion = SubjectMotion()
            s.zoomWrongSince = nil
            s.aloneSince = nil
            s.phase = .searching
        }
        sessions[id] = s
    }

    /// Learns what the followed person looks like, only from frames where it's certain who
    /// they are: their look confirmed it, or they've been the only person around for a second.
    /// Two people crossing never teaches it the wrong one.
    private func learn(_ s: inout Session, _ next: TrackedPerson, _ candidates: [IdentityMatch.Candidate], _ i: Int,
                       sure: Bool, reach: Double, gone: Double, now: Date) {
        let alone = candidates.filter { $0.position < reach * 1.5 }.count == 1
        if !alone { s.aloneSince = nil } else if s.aloneSince == nil { s.aloneSince = now }
        let settled = gone < 0.7 && (s.aloneSince.map { now.timeIntervalSince($0) > 1 } ?? false)
        guard sure || settled, let look = next.appearance else { return }
        if let d = candidates[i].appearance { s.ownLook = s.ownLook.map { $0 + (d - $0) * 0.2 } ?? d }
        if sure {
            for (j, c) in candidates.enumerated() where j != i && c.position < reach * 1.5 {
                if let d = c.appearance { s.otherLook = s.otherLook.map { $0 + (d - $0) * 0.2 } ?? d }
            }
        }
        guard now.timeIntervalSince(s.galleryAt) >= 3 else { return }
        s.galleryAt = now
        if s.gallery.count >= 6, s.gallery.count > s.anchors { s.gallery.remove(at: s.anchors) }
        if s.gallery.count < 6 { s.gallery.append(look) }
    }

    private func steer(_ s: inout Session, _ person: TrackedPerson, now: Date, imageTime: TimeInterval, motionDeadline: DispatchTime) {
        guard ptzEnabled, let observed = s.framingPoint else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let previewPoint = person.steeringPoint
        let measuredOffset = s.positionFeedback.project(previewPoint, from: imageTime, to: uptime).map {
            CGPoint(x: $0.x - previewPoint.x, y: $0.y - previewPoint.y)
        }
        s.steeringCompensation.update(measuredOffset, at: uptime)
        let usingFeedback = s.steeringCompensation.isAvailable
        if s.usingPositionFeedback == usingFeedback {
            s.feedbackChangedAt = nil
        } else {
            let changedAt = s.feedbackChangedAt ?? uptime
            s.feedbackChangedAt = changedAt
            if s.usingPositionFeedback == nil || uptime - changedAt >= 0.8 {
                s.usingPositionFeedback = usingFeedback
                s.feedbackChangedAt = nil
                diagnostics.record(usingFeedback ? "Position feedback aligned to preview."
                                                 : "Position feedback unavailable. Using preview alone.")
            }
        }
        let point = s.steeringCompensation.apply(to: observed)
        let latest = s.steeringCompensation.apply(to: previewPoint)
        if var reframe = s.shotReframe {
            if now >= reframe.expires {
                s.shotReframe = nil
            } else if let target = s.holdScale, let measured = person.scale {
                let zoom = reframe.nextZoom(target: target, measured: measured)
                // Center before tightening so the subject stays in the shot. Widening can go first.
                let safeToTighten = abs(latest.x - 0.5) < 0.18 && abs(s.size.eyeLine - latest.y) < 0.15
                if let zoom, zoom < 0 || safeToTighten {
                    s.shotReframe = reframe
                    s.motion = TrackingMotion()
                    s.subjectMotion = SubjectMotion()
                    s.readyAfter = now.addingTimeInterval(1.0)
                    s.zoomReadyAfter = now.addingTimeInterval(2)
                    ptz.trackDrive(pan: 0, tilt: 0, until: motionDeadline, camera: s.camera)
                    diagnostics.record(zoom > 0 ? "Shot framing: zooming in." : "Shot framing: zooming out.")
                    ptz.trackPulse(zoom: zoom, duration: 0.45, camera: s.camera)
                    return
                }
                if zoom == nil { s.shotReframe = nil }
            }
        }
        let wasStopped = s.motion.isStopped
        s.motion.correct(panError: point.x - 0.5, tiltError: s.size.eyeLine - point.y,
                         latestPanError: latest.x - 0.5, latestTiltError: s.size.eyeLine - latest.y,
                         panVelocity: s.subjectMotion.horizontalSpeed, at: uptime)
        if !s.motion.isStopped { s.lastDriveAt = uptime }
        if wasStopped != s.motion.isStopped {
            diagnostics.record(s.motion.isStopped ? "Pan and tilt settled." : "Pan or tilt correction started.")
        }
        ptz.trackDrive(pan: s.motion.pan, tilt: s.motion.tilt, until: motionDeadline, camera: s.camera)

        guard s.shotReframe == nil, s.motion.isStopped, autoZoom, now >= s.zoomReadyAfter,
              let target = s.holdScale, let measured = person.scale, target > 0, measured > 0,
              abs(log(target / measured)) > 0.3 else {
            s.zoomWrongSince = nil
            return
        }
        let since = s.zoomWrongSince ?? now
        s.zoomWrongSince = since
        guard now.timeIntervalSince(since) >= 1.5 else { return }
        s.zoomWrongSince = nil
        s.zoomReadyAfter = now.addingTimeInterval(3)
        s.readyAfter = now.addingTimeInterval(1.2)
        s.subjectMotion = SubjectMotion()
        ptz.trackPulse(zoom: target > measured ? 0.15 : -0.15, duration: 0.15, camera: s.camera)
    }

    private func tick() {
        let now = Date()
        let expired = sessions.values.filter { $0.target == nil && now.timeIntervalSince($0.started) > 4 }
        for s in expired {
            diagnostics.record("No subject acquired before timeout.")
            finish(s.camera, "No person found. Tracking stopped.")
            stop(s.camera)
        }
        for (id, var session) in sessions where session.phase == .following
            && now.timeIntervalSince(max(session.lastSeen, session.readyAfter)) >= TrackingMotion.observationLifetime {
            ptz.cancelTrackingMotion(camera: id)
            diagnostics.record("Video or detection paused. Holding the shot.")
            session.phase = .searching
            session.motion = TrackingMotion()
            session.subjectMotion = SubjectMotion()
            session.zoomWrongSince = nil
            session.aloneSince = nil
            sessions[id] = session
        }
        if ptzEnabled {
            for id in Array(sessions.keys) { pollPosition(id) }
        }
    }

    private func pollPosition(_ id: UUID) {
        guard var session = sessions[id], !session.positionReadPending else { return }
        session.positionReadPending = true
        sessions[id] = session
        let token = session.token
        let sent = ProcessInfo.processInfo.systemUptime
        ptz.readTrackingPosition(camera: id) { [weak self] position in
            guard let self, var current = self.sessions[id], current.token == token else { return }
            current.positionReadPending = false
            let received = ProcessInfo.processInfo.systemUptime
            if self.ptzEnabled, let position, received - sent <= 0.5 {
                current.positionFeedback.record(.init(time: (sent + received) / 2,
                                                      pan: Double(position.pan) / 100,
                                                      tilt: Double(position.tilt) / 100,
                                                      horizontalFOV: Double(position.zoom) / 100))
            }
            self.sessions[id] = current
        }
    }

    private func finish(_ id: UUID, _ why: String?) {
        guard let w = waiters.removeValue(forKey: id) else { return }
        for f in w { f(why) }
    }

    private func dist(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

