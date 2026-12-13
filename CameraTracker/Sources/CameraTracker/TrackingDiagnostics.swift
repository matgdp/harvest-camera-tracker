import AppKit
import SwiftUI

final class TrackingDiagnostics: ObservableObject {
    struct Entry: Identifiable {
        let id = UUID()
        let time = Date()
        let message: String

        var line: String { "\(time.formatted(date: .omitted, time: .standard))  \(message)" }
    }

    @Published private(set) var entries: [Entry] = []

    func record(_ message: String) {
        entries.append(Entry(message: message))
        if entries.count > 200 { entries.removeFirst() }
    }

    func clear() { entries.removeAll() }
}

struct TrackingDiagnosticsView: View {
    @ObservedObject var diagnostics: TrackingDiagnostics
    @ObservedObject var tracker: AutoTracker
    @AppStorage("cameraTrackingPreviewDelay") private var previewDelay = 0.45

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Estimated preview delay")
                Slider(value: $previewDelay, in: 0.1...1.5, step: 0.05)
                    .accessibilityLabel("Estimated preview delay")
                Text(previewDelay.formatted(.number.precision(.fractionLength(2))) + " s")
                    .monospacedDigit()
                    .frame(width: 58, alignment: .trailing)
            }
            Text("Delay from the camera to the preview. Position feedback uses this estimate to align camera motion with the video.")
                .foregroundStyle(.secondary)
            if diagnostics.entries.isEmpty {
                ContentUnavailableView("No Camera Events", systemImage: "waveform.path",
                                       description: Text("Connect a camera to see connection, camera feedback, and tracking events."))
            } else {
                List(diagnostics.entries.reversed()) { entry in
                    Text(entry.line).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
                .accessibilityLabel("Camera events, newest first")
            }
            HStack {
                Text("Last 200 events · Kept in memory").foregroundStyle(.secondary)
                Spacer()
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(diagnostics.entries.map(\.line).joined(separator: "\n"), forType: .string)
                }
                Button("Clear") { diagnostics.clear() }
            }
            .disabled(diagnostics.entries.isEmpty)
        }
        .padding(18)
        .frame(minWidth: 580, minHeight: 350)
        .onChange(of: previewDelay) { _, delay in tracker.setPreviewDelay(delay) }
    }
}
