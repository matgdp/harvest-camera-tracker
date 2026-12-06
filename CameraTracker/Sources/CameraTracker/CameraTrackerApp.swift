import AppKit
import Combine
import CameraControl
import SwiftUI

final class CameraSession {
    static let shared = CameraSession()
    static let controlWindowTitle = "Camera Tracker"
    let ptz = PTZController(load: false)
    let feed = RTSPFeed()
    lazy var tracker = AutoTracker(ptz: ptz)

    private enum Arrow: UInt16 {
        case left = 123, right = 124, down = 125, up = 126
    }

    private var heldArrows: Set<Arrow> = []
    var manualMovementEnabled = false {
        didSet { if !manualMovementEnabled { stopManualMotion() } }
    }

    func handleArrow(_ event: NSEvent) -> NSEvent? {
        guard let arrow = Arrow(rawValue: event.keyCode) else { return event }
        if event.type == .keyUp {
            guard heldArrows.remove(arrow) != nil else { return event }
            updateKeyboardDrive()
            return nil
        }
        guard manualMovementEnabled, let window = event.window, window.isKeyWindow,
              window.title == Self.controlWindowTitle,
              window.sheetParent == nil, window.attachedSheet == nil,
              !(window.firstResponder is NSTextView),
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            return event
        }
        if !event.isARepeat, heldArrows.insert(arrow).inserted { updateKeyboardDrive() }
        return nil
    }

    private func updateKeyboardDrive() {
        guard let id = ptz.current?.id else { return }
        let x = (heldArrows.contains(.right) ? 0.35 : 0) - (heldArrows.contains(.left) ? 0.35 : 0)
        let y = (heldArrows.contains(.up) ? 0.35 : 0) - (heldArrows.contains(.down) ? 0.35 : 0)
        if x == 0 && y == 0 {
            ptz.stopDrive(camera: id)
        } else {
            ptz.drive(x: x, y: y, camera: id)
        }
    }

    func stopManualMotion() {
        heldArrows.removeAll()
        ptz.stopAllManual()
    }

    func stopMotion() {
        tracker.stopAll()
        stopManualMotion()
    }

    func disconnect() {
        stopMotion()
        feed.stop()
        ptz.cameras = []
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var arrowMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        arrowMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            CameraSession.shared.handleArrow(event)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let arrowMonitor { NSEvent.removeMonitor(arrowMonitor) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        CameraSession.shared.stopMotion()
        CameraSession.shared.feed.stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationDidResignActive(_ notification: Notification) {
        CameraSession.shared.stopManualMotion()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct CameraTrackerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window(CameraSession.controlWindowTitle, id: "tracker") {
            TrackerView(session: .shared)
                .frame(minWidth: 680, minHeight: 550)
        }
        .defaultSize(width: 840, height: 660)

        Window("Tracking Diagnostics", id: "tracking-diagnostics") {
            let tracker = CameraSession.shared.tracker
            TrackingDiagnosticsView(diagnostics: tracker.diagnostics, tracker: tracker)
        }
        .defaultSize(width: 660, height: 440)
    }
}

struct TrackerView: View {
    @Environment(\.openWindow) private var openWindow
    let session: CameraSession
    @ObservedObject var ptz: PTZController
    @ObservedObject var feed: RTSPFeed
    @ObservedObject var tracker: AutoTracker
    @AppStorage("savedCameras") private var cameraData = Data()
    @AppStorage("selectedCameraID") private var selectedCameraID = ""
    @State private var editingCamera: CameraProfile?
    @State private var reorderingCameras = false
    @State private var connectedProfileID: UUID?
    @State private var shot = ShotSize.waist
    @State private var autoZoom = false
    @AppStorage("cameraTrackerPTZEnabled") private var ptzEnabled = true
    @State private var message: String?

    init(session: CameraSession) {
        self.session = session
        ptz = session.ptz
        feed = session.feed
        tracker = session.tracker
    }

    private var savedCameras: [CameraProfile] {
        (try? JSONDecoder().decode([CameraProfile].self, from: cameraData)) ?? []
    }

    private var selectedCamera: CameraProfile? {
        savedCameras.first { $0.id.uuidString == selectedCameraID }
    }

    private var camera: PTZCamera? { ptz.current }
    private var tracking: AutoTracker.Session? { camera.flatMap { tracker.sessions[$0.id] } }
    private var answering: Bool { camera.map { ptz.online.contains($0.id) } ?? false }

    private var canMoveCamera: Bool { ptzEnabled && answering && feed.live }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(savedCameras) { profile in
                            let selected = profile.id.uuidString == selectedCameraID
                            Button {
                                selectedCameraID = profile.id.uuidString
                                if connectedProfileID != profile.id { connect(profile) }
                            } label: {
                                Label(profile.name,
                                      systemImage: connectedProfileID == profile.id ? "video.fill" : "video")
                                    .lineLimit(1)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(selected ? Color.accentColor : Color.secondary)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .help("Connect to \(profile.name) (\(profile.host))")
                        }
                        if savedCameras.isEmpty {
                            Text("Add a camera to get started").foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(height: 32)
                Button("Add Camera…") { editingCamera = CameraProfile() }
                Button("Reorder…") { reorderingCameras = true }.disabled(savedCameras.count < 2)
                Button("Edit…") { editingCamera = selectedCamera }.disabled(selectedCamera == nil)
                Button("Disconnect", action: disconnect).disabled(connectedProfileID == nil)
                Button {
                    openWindow(id: "tracking-diagnostics")
                } label: {
                    Label("Diagnostics", systemImage: "waveform.path")
                        .labelStyle(.iconOnly)
                }
                .help("Open Tracking Diagnostics")
            }
            HStack(spacing: 20) {
                Label(answering ? "VISCA TCP connected" : camera == nil ? "VISCA disconnected" : "Waiting for VISCA TCP",
                      systemImage: answering ? "checkmark.circle" : "circle")
                Text(feed.status)
                if !feed.live && !feed.connecting, let selectedCamera,
                   connectedProfileID == selectedCamera.id, let url = selectedCamera.streamURL {
                    Button("Retry Video") { feed.start(url: url) }
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            GeometryReader { proxy in
                let width = min(proxy.size.width, proxy.size.height * 16 / 9)
                let height = width * 9 / 16
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(.black)
                    if let image = feed.image {
                        Image(decorative: image, scale: 1).resizable()
                    } else {
                        Text("Camera preview").foregroundStyle(.white.opacity(0.7))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if tracking?.phase == .following, let box = tracking?.target?.box {
                        Rectangle().stroke(.green, lineWidth: 2)
                            .frame(width: box.width * width, height: box.height * height)
                            .offset(x: box.minX * width, y: box.minY * height)
                    }
                }
                .frame(width: width, height: height)
                .clipped()
                .contentShape(Rectangle())
                .help("Click a person to follow them")
                .onTapGesture(coordinateSpace: .local) { point in
                    guard width > 0, height > 0 else { return }
                    follow(at: CGPoint(x: point.x / width, y: point.y / height))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Button("Start Tracking") { follow(at: nil) }.keyboardShortcut(.defaultAction)
                    .disabled(camera == nil || !feed.live)
                Button("Stop") { session.stopMotion(); message = nil }
                    .keyboardShortcut(.escape, modifiers: [])
                    .disabled(!canMoveCamera && tracking == nil)
                Picker("Framing", selection: $shot) {
                    ForEach(ShotSize.allCases) { size in Text(size.name).tag(size) }
                }
                .frame(width: 165)
                .onChange(of: shot) { _, size in
                    if let camera { tracker.setSize(camera.id, size) }
                }
                Toggle("Auto zoom", isOn: $autoZoom)
                    .disabled(!ptzEnabled)
                    .onChange(of: autoZoom) { _, value in tracker.autoZoom = value }
                Spacer()
            }
            HStack {
                Toggle("Move camera", isOn: $ptzEnabled)
                    .help("Turn off to test tracking without sending pan, tilt, or zoom commands.")
                Spacer()
                Text(message ?? trackingStatus).font(.callout).foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text("Manual").foregroundStyle(.secondary)
                        .help("Hold an arrow key to pan or tilt. Release to stop.")
                    move("Left", "arrow.left", -0.35, 0)
                    move("Up", "arrow.up", 0, 0.35)
                    move("Down", "arrow.down", 0, -0.35)
                    move("Right", "arrow.right", 0.35, 0)
                    zoom("Zoom out", "minus.magnifyingglass", -0.3)
                    zoom("Zoom in", "plus.magnifyingglass", 0.3)
                }
                .disabled(!canMoveCamera)
                Spacer()
                Button(tracking?.reference == nil ? "Capture reference" : "Update reference") {
                    guard let camera else { return }
                    if !tracker.captureReference(camera.id) {
                        message = "Wait for a clear view of the person."
                    } else {
                        message = nil
                    }
                }
                .disabled(tracking?.phase != .following || tracking?.target?.appearance == nil)
                .help("Keep the selected person’s current appearance for this tracking session")
            }
            .id(camera?.id)
        }
        .padding(20)
        .onAppear {
            migrateLegacyCamera()
            tracker.ptzEnabled = canMoveCamera
            session.manualMovementEnabled = canMoveCamera
        }
        .sheet(item: $editingCamera) { profile in
            CameraProfileEditor(
                profile: profile,
                existing: savedCameras.contains { $0.id == profile.id },
                save: saveCamera,
                remove: removeCamera
            )
        }
        .sheet(isPresented: $reorderingCameras) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Camera order").font(.headline)
                Text("Top to bottom matches the buttons from left to right.")
                    .foregroundStyle(.secondary)
                List {
                    ForEach(savedCameras) { profile in
                        HStack {
                            Text(profile.name)
                            Spacer()
                            Button("Move up", systemImage: "arrow.up") {
                                moveCamera(profile, by: -1)
                            }
                            .labelStyle(.iconOnly)
                            .disabled(savedCameras.first?.id == profile.id)
                            .accessibilityLabel("Move \(profile.name) up")
                            Button("Move down", systemImage: "arrow.down") {
                                moveCamera(profile, by: 1)
                            }
                            .labelStyle(.iconOnly)
                            .disabled(savedCameras.last?.id == profile.id)
                            .accessibilityLabel("Move \(profile.name) down")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    Spacer()
                    Button("Done") { reorderingCameras = false }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 380, height: 300)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            session.stopManualMotion()
        }
        .onChange(of: canMoveCamera) { _, enabled in
            tracker.ptzEnabled = enabled
            session.manualMovementEnabled = enabled
        }
    }

    private var trackingStatus: String {
        switch tracking?.phase {
        case .starting: return "Looking for a person"
        case .following:
            if tracking?.reference != nil { return "Tracking · Reference captured" }
            return tracking?.gallery.isEmpty == false ? "Tracking · Auto reference ready" : "Tracking"
        case .searching: return "Looking for the selected person. Camera is holding."
        case nil: return "Tracking off"
        }
    }

    private func migrateLegacyCamera() {
        guard cameraData.isEmpty else {
            if selectedCamera == nil { selectedCameraID = savedCameras.first?.id.uuidString ?? "" }
            return
        }
        let defaults = UserDefaults.standard
        var profile = CameraProfile()
        profile.name = "Camera 1"
        profile.host = defaults.string(forKey: "cameraHost") ?? ""
        profile.viscaPort = defaults.string(forKey: "viscaPort") ?? "5678"
        profile.rtspPort = defaults.string(forKey: "rtspPort") ?? "554"
        profile.path = defaults.string(forKey: "rtspPath") ?? "/2"
        if let profile = profile.validated {
            saveCamera(profile)
        } else if profile.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            persist([])
        } else {
            editingCamera = profile
        }
    }

    private func persist(_ profiles: [CameraProfile]) {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        cameraData = data
    }

    private func moveCamera(_ profile: CameraProfile, by offset: Int) {
        var profiles = savedCameras
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }),
              profiles.indices.contains(index + offset) else { return }
        profiles.swapAt(index, index + offset)
        persist(profiles)
    }

    private func saveCamera(_ profile: CameraProfile) {
        var profiles = savedCameras
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        persist(profiles)
        selectedCameraID = profile.id.uuidString
        if camera != nil { connect(profile) }
    }

    private func removeCamera(_ profile: CameraProfile) {
        let profiles = savedCameras.filter { $0.id != profile.id }
        if connectedProfileID == profile.id { disconnect() }
        persist(profiles)
        if selectedCameraID == profile.id.uuidString {
            selectedCameraID = profiles.first?.id.uuidString ?? ""
        }
    }

    private func connect(_ profile: CameraProfile) {
        guard let url = profile.streamURL, let port = UInt16(profile.viscaPort) else { return }
        disconnect()
        connectedProfileID = profile.id
        var camera = PTZCamera()
        camera.host = profile.host
        camera.proto = .rawTCP
        camera.port = port
        ptz.cameras = [camera]
        ptz.selected = camera.id
        feed.start(url: url)
    }

    private func disconnect() {
        session.disconnect()
        connectedProfileID = nil
        message = nil
    }

    private func follow(at point: CGPoint?) {
        guard let camera, feed.live else { return }
        tracker.start(camera, frames: feed.frames.eraseToAnyPublisher(), at: point, size: shot) { result in
            message = result
        }
        message = nil
    }

    private func move(_ title: String, _ icon: String, _ x: Double, _ y: Double) -> some View {
        let id = camera?.id
        return HoldControl(title: title, icon: icon) {
            if canMoveCamera, let id { ptz.drive(x: x, y: y, camera: id) }
        } stop: {
            if let id { ptz.stopDrive(camera: id) }
        }
    }

    private func zoom(_ title: String, _ icon: String, _ speed: Double) -> some View {
        let id = camera?.id
        return HoldControl(title: title, icon: icon) {
            if canMoveCamera, let id { ptz.zoom(speed, camera: id) }
        } stop: {
            if let id { ptz.zoom(0, camera: id) }
        }
    }
}

private struct HoldControl: View {
    let title: String
    let icon: String
    let start: () -> Void
    let stop: () -> Void
    @GestureState private var held = false

    var body: some View {
        Image(systemName: icon)
            .frame(width: 38, height: 30)
            .background(held ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, value, _ in value = true })
            .onChange(of: held) { _, down in if down { start() } else { stop() } }
            .help("Hold to \(title.lowercased())")
            .accessibilityLabel(title)
    }
}
