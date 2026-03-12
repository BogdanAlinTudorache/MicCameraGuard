import SwiftUI
import Foundation

// MARK: - Color Extension

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var n: UInt64 = 0; Scanner(string: s).scanHexInt64(&n)
        self.init(red: Double((n >> 16) & 0xFF)/255, green: Double((n >> 8) & 0xFF)/255, blue: Double(n & 0xFF)/255)
    }
}

// MARK: - Models

struct AccessEvent: Codable, Identifiable {
    var id: UUID = UUID()
    let appName: String
    let accessType: AccessType
    let timestamp: Date
    var isActive: Bool

    enum AccessType: String, Codable { case microphone, camera }
}

enum ViewMode { case monitor, history, settings }
enum AppTheme: String, CaseIterable { case system, light, dark }

// MARK: - Storage

final class PrivacyStorage {
    static let shared = PrivacyStorage()
    private init() {}

    private var storagePath: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MicCameraGuard")
    }
    private var eventsFile: URL { storagePath.appendingPathComponent("events.json") }

    func load() -> [AccessEvent] {
        try? FileManager.default.createDirectory(at: storagePath, withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: eventsFile.path),
              let data = try? Data(contentsOf: eventsFile),
              let events = try? JSONDecoder().decode([AccessEvent].self, from: data)
        else { return [] }
        return events.sorted { $0.timestamp > $1.timestamp }
    }

    func save(_ events: [AccessEvent]) {
        try? FileManager.default.createDirectory(at: storagePath, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(events) else { return }
        try? data.write(to: eventsFile, options: .atomic)
    }
}

// MARK: - Privacy Monitor

final class PrivacyMonitor: NSObject, ObservableObject {
    @Published var activeMicApps: [String] = []
    @Published var activeCameraApps: [String] = []
    @Published var recentEvents: [AccessEvent] = []
    @Published var currentView: ViewMode = .monitor

    @AppStorage("showNotifications") var showNotifications: Bool = true
    @AppStorage("pollInterval") var pollInterval: Int = 2
    @AppStorage("appTheme") var appTheme: String = "system"

    private var pollTimer: Timer?

    override init() {
        super.init()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.startMonitoring()
        }
    }

    func startMonitoring() {
        recentEvents = PrivacyStorage.shared.load()
        checkPrivacy()

        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: Double(pollInterval), repeats: true) { [weak self] _ in
            self?.checkPrivacy()
        }
    }

    private func checkPrivacy() {
        let micApps = detectMicAccess()
        let cameraApps = detectCameraAccess()

        // Log new events
        let now = Date()
        for app in micApps {
            if !activeMicApps.contains(app) {
                addEvent(app, type: .microphone, active: true)
            }
        }
        for app in activeMicApps {
            if !micApps.contains(app) {
                addEvent(app, type: .microphone, active: false)
            }
        }

        for app in cameraApps {
            if !activeCameraApps.contains(app) {
                addEvent(app, type: .camera, active: true)
            }
        }
        for app in activeCameraApps {
            if !cameraApps.contains(app) {
                addEvent(app, type: .camera, active: false)
            }
        }

        activeMicApps = micApps
        activeCameraApps = cameraApps
    }

    private func addEvent(_ app: String, type: AccessEvent.AccessType, active: Bool) {
        let event = AccessEvent(appName: app, accessType: type, timestamp: Date(), isActive: active)
        recentEvents.insert(event, at: 0)
        // Keep last 100 events
        recentEvents = Array(recentEvents.prefix(100))
        PrivacyStorage.shared.save(recentEvents)
    }

    private func detectMicAccess() -> [String] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-c", "coreaudiod"]

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()

        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            task.waitUntilExit()

            // Parse for apps using audio input
            var apps: Set<String> = []
            for line in output.components(separatedBy: "\n") {
                if line.contains("REG") && (line.contains("coreaudio") || line.contains("recording")) {
                    let components = line.split(separator: " ", omittingEmptySubsequences: true)
                    if let first = components.first {
                        let appName = String(first).trimmingCharacters(in: .whitespaces)
                        if !appName.isEmpty && !appName.hasPrefix("//") { apps.insert(appName) }
                    }
                }
            }
            return Array(apps).sorted()
        } catch {
            return []
        }
    }

    private func detectCameraAccess() -> [String] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        task.arguments = ["show", "--predicate", "process == \"cmio_unit_source\" OR subsystem == \"com.apple.cmio\"", "--last", "10s"]

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()

        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            task.waitUntilExit()

            var apps: Set<String> = []
            for line in output.components(separatedBy: "\n") {
                // Parse log for app names accessing camera
                if line.contains("[") && line.contains("]") {
                    let parts = line.components(separatedBy: "[")
                    for part in parts {
                        let name = part.components(separatedBy: "]").first ?? ""
                        if !name.isEmpty && !name.contains(" ") && name.count < 50 {
                            apps.insert(name.trimmingCharacters(in: .whitespaces))
                        }
                    }
                }
            }
            return Array(apps).filter { !$0.isEmpty && !$0.hasPrefix("com.apple") }.sorted()
        } catch {
            return []
        }
    }

    func openMicSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    func openCameraSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
    }

    deinit {
        pollTimer?.invalidate()
    }
}

// MARK: - Monitor View

struct PrivacyMonitorView: View {
    @ObservedObject var monitor: PrivacyMonitor

    private var statusColor: Color {
        if !monitor.activeCameraApps.isEmpty { return .red }
        if !monitor.activeMicApps.isEmpty { return .orange }
        return .green
    }

    private var statusIcon: String {
        if !monitor.activeCameraApps.isEmpty { return "video.fill" }
        if !monitor.activeMicApps.isEmpty { return "mic.fill" }
        return "checkmark.shield.fill"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("MicCameraGuard")
                    .font(.headline)
                Spacer()
                Button { withAnimation { monitor.currentView = .history } } label: {
                    Image(systemName: "clock.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Button { withAnimation { monitor.currentView = .settings } } label: {
                    Image(systemName: "gearshape").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)

            Divider()

            // Status card
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: statusIcon)
                        .font(.title2)
                        .foregroundStyle(statusColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusText)
                            .font(.callout).fontWeight(.medium)
                        Text(statusDetail)
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(statusColor.opacity(0.08))
                .cornerRadius(8)
            }
            .padding(14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Camera apps
                    if !monitor.activeCameraApps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "video.fill").foregroundStyle(.red).font(.caption)
                                Text("CAMERA ACCESS").font(.caption2).fontWeight(.semibold).foregroundStyle(.secondary)
                                Spacer()
                                Button("Settings") { monitor.openCameraSettings() }
                                    .font(.caption2).foregroundStyle(.red)
                                    .buttonStyle(.plain)
                            }
                            ForEach(monitor.activeCameraApps, id: \.self) { app in
                                Text(app).font(.callout).padding(.vertical, 4)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        Divider()
                    }

                    // Microphone apps
                    if !monitor.activeMicApps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "mic.fill").foregroundStyle(.orange).font(.caption)
                                Text("MICROPHONE ACCESS").font(.caption2).fontWeight(.semibold).foregroundStyle(.secondary)
                                Spacer()
                                Button("Settings") { monitor.openMicSettings() }
                                    .font(.caption2).foregroundStyle(.orange)
                                    .buttonStyle(.plain)
                            }
                            ForEach(monitor.activeMicApps, id: \.self) { app in
                                Text(app).font(.callout).padding(.vertical, 4)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        Divider()
                    }

                    // All clear
                    if monitor.activeCameraApps.isEmpty && monitor.activeMicApps.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.title2).foregroundStyle(.green)
                            Text("All Clear")
                                .font(.callout).fontWeight(.medium)
                            Text("No apps are accessing your camera or microphone.")
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    }
                }
            }

            Divider()

            HStack {
                Text("Last updated: \(formattedTime(Date()))")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: 360, height: 420)
    }

    private var statusText: String {
        if !monitor.activeCameraApps.isEmpty {
            return "Camera Active"
        } else if !monitor.activeMicApps.isEmpty {
            return "Microphone Active"
        } else {
            return "Privacy Protected"
        }
    }

    private var statusDetail: String {
        if !monitor.activeCameraApps.isEmpty {
            return "\(monitor.activeCameraApps.count) app using camera"
        } else if !monitor.activeMicApps.isEmpty {
            return "\(monitor.activeMicApps.count) app using mic"
        } else {
            return "No access detected"
        }
    }

    private func formattedTime(_ date: Date) -> String {
        let f = DateFormatter(); f.timeStyle = .short
        return f.string(from: date)
    }
}

// MARK: - History View

struct AccessHistoryView: View {
    @ObservedObject var monitor: PrivacyMonitor

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { withAnimation { monitor.currentView = .monitor } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.callout)
                        Text("Back").font(.callout)
                    }.foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                Spacer()
                Text("History (24h)").font(.headline)
                Spacer()
                Text("Back").font(.callout).opacity(0)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if monitor.recentEvents.isEmpty {
                        Text("No access events").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else {
                        ForEach(monitor.recentEvents.prefix(50)) { event in
                            HStack(spacing: 10) {
                                Image(systemName: event.accessType == .camera ? "video.fill" : "mic.fill")
                                    .foregroundStyle(event.accessType == .camera ? .red : .orange)
                                    .font(.caption)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(event.appName)
                                        .font(.callout)
                                    Text(timeAgo(event.timestamp))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(event.isActive ? "Started" : "Stopped")
                                    .font(.caption2)
                                    .foregroundStyle(event.isActive ? .red : .gray)
                            }
                            .padding(.vertical, 8)
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 14)
            }

            Divider()

            HStack {
                Text("\(monitor.recentEvents.count) total events")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: 360, height: 420)
    }

    private func timeAgo(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = Int(seconds / 3600)
        if hours < 24 { return "\(hours)h ago" }
        return "\(Int(seconds / 86400))d ago"
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @ObservedObject var monitor: PrivacyMonitor

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { withAnimation { monitor.currentView = .monitor } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.callout)
                        Text("Back").font(.callout)
                    }.foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                Spacer()
                Text("Settings").font(.headline)
                Spacer()
                Text("Back").font(.callout).opacity(0)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    section("MONITORING") {
                        Toggle("Show notifications", isOn: $monitor.showNotifications).font(.callout)
                        Picker("Poll interval", selection: $monitor.pollInterval) {
                            Text("1s").tag(1)
                            Text("2s").tag(2)
                            Text("5s").tag(5)
                            Text("10s").tag(10)
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }

                    section("APPEARANCE") {
                        Picker("Theme", selection: $monitor.appTheme) {
                            ForEach(AppTheme.allCases, id: \.rawValue) {
                                Text($0.rawValue.capitalized).tag($0.rawValue)
                            }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }

                    section("ABOUT") {
                        Text("MicCameraGuard v1.0").font(.callout)
                        Text("Monitor microphone and camera access in real-time.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }

            Divider()

            HStack {
                Spacer()
                Button("Quit MicCameraGuard") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 10)
        }
        .frame(width: 360, height: 420)
    }

    @ViewBuilder
    private func section<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.caption2).fontWeight(.semibold).foregroundStyle(.secondary)
            content()
        }
    }
}

// MARK: - Content View

struct ContentView: View {
    @ObservedObject var monitor: PrivacyMonitor

    var body: some View {
        Group {
            switch monitor.currentView {
            case .monitor: PrivacyMonitorView(monitor: monitor)
            case .history: AccessHistoryView(monitor: monitor)
            case .settings: SettingsView(monitor: monitor)
            }
        }
        .onAppear { applyTheme() }
        .onChange(of: monitor.appTheme) { _ in applyTheme() }
    }

    private func applyTheme() {
        switch monitor.appTheme {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":  NSApp.appearance = NSAppearance(named: .darkAqua)
        default:      NSApp.appearance = nil
        }
    }
}

// MARK: - App Entry

@main
struct MicCameraGuardApp: App {
    @StateObject private var monitor = PrivacyMonitor()

    var body: some Scene {
        MenuBarExtra {
            ContentView(monitor: monitor)
        } label: {
            HStack(spacing: 4) {
                if !monitor.activeCameraApps.isEmpty {
                    Image(systemName: "video.fill").foregroundStyle(.red)
                }
                if !monitor.activeMicApps.isEmpty {
                    Image(systemName: "mic.fill").foregroundStyle(.orange)
                }
                if monitor.activeCameraApps.isEmpty && monitor.activeMicApps.isEmpty {
                    Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
