import SwiftUI
import Foundation
import AppKit

// MARK: - App Identity

let appName    = "MicCameraGuard"
let appVersion = "1.0.0"
let appTagline = "Monitor microphone and camera access in real-time — all from your menu bar."
let githubRepo = "BogdanAlinTudorache/MicCameraGuard"

// MARK: - Color Extension

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var n: UInt64 = 0; Scanner(string: s).scanHexInt64(&n)
        self.init(
            red:   Double((n >> 16) & 0xFF) / 255,
            green: Double((n >> 8)  & 0xFF) / 255,
            blue:  Double( n        & 0xFF) / 255
        )
    }
}

// MARK: - Cursor Extension

extension View {
    func cursor(_ cursor: NSCursor) -> some View {
        self.onHover { inside in
            if inside { cursor.push() } else { NSCursor.pop() }
        }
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

enum ViewMode: String, CaseIterable {
    case monitor  = "Monitor"
    case history  = "History"
    case settings = "Settings"

    var icon: String {
        switch self {
        case .monitor:  return "checkmark.shield.fill"
        case .history:  return "clock"
        case .settings: return "gearshape"
        }
    }
}

enum AppTheme: String, CaseIterable {
    case system = "System"
    case light  = "Light"
    case dark   = "Dark"
}

enum ColorPreset: String, CaseIterable {
    case `default`  = "Default"
    case tokyoNight = "Tokyo Night"
}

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
    @Published var updateStatus: String = ""
    @Published var isCheckingUpdate: Bool = false

    @AppStorage("showNotifications") var showNotifications: Bool   = true
    @AppStorage("pollInterval")      var pollInterval:      Int    = 2
    @AppStorage("appTheme")          var appTheme:          String = "system"
    @AppStorage("colorPreset")       var colorPreset:       String = "default"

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

        for app in micApps where !activeMicApps.contains(app) {
            addEvent(app, type: .microphone, active: true)
        }
        for app in activeMicApps where !micApps.contains(app) {
            addEvent(app, type: .microphone, active: false)
        }
        for app in cameraApps where !activeCameraApps.contains(app) {
            addEvent(app, type: .camera, active: true)
        }
        for app in activeCameraApps where !cameraApps.contains(app) {
            addEvent(app, type: .camera, active: false)
        }

        activeMicApps = micApps
        activeCameraApps = cameraApps
    }

    private func addEvent(_ app: String, type: AccessEvent.AccessType, active: Bool) {
        let event = AccessEvent(appName: app, accessType: type, timestamp: Date(), isActive: active)
        recentEvents.insert(event, at: 0)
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

    // MARK: Updates

    func checkForUpdates() {
        isCheckingUpdate = true; updateStatus = ""
        guard let url = URL(string: "https://api.github.com/repos/\(githubRepo)/releases/latest") else {
            isCheckingUpdate = false; updateStatus = "Invalid URL"; return
        }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            DispatchQueue.main.async {
                self.isCheckingUpdate = false
                guard let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag  = json["tag_name"] as? String else {
                    self.updateStatus = "Could not check for updates"; return
                }
                let latest = tag.trimmingCharacters(in: .init(charactersIn: "v"))
                self.updateStatus = latest == appVersion
                    ? "✓ v\(appVersion) — up to date"
                    : "↑ v\(latest) available — download at GitHub"
            }
        }.resume()
    }

    deinit { pollTimer?.invalidate() }
}

// MARK: - Shared Toolbar

private func makeToolbar(monitor: PrivacyMonitor) -> some View {
    HStack(spacing: 12) {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.shield.fill")
                .font(.title3).foregroundStyle(.blue)
            Text(appName)
                .font(.title3).fontWeight(.semibold)
        }
        Spacer()
        ForEach(ViewMode.allCases, id: \.self) { mode in
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { monitor.currentView = mode }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: mode.icon)
                    Text(mode.rawValue)
                }
                .font(.callout)
                .foregroundStyle(monitor.currentView == mode ? .primary : .secondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(monitor.currentView == mode ? Color.accentColor.opacity(0.15) : Color.clear)
                .cornerRadius(6)
            }
            .buttonStyle(.plain)
        }
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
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
            makeToolbar(monitor: monitor)
            Divider()

            // Status card
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: statusIcon)
                        .font(.title2).foregroundStyle(statusColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusText).font(.callout).fontWeight(.medium)
                        Text(statusDetail).font(.caption2).foregroundStyle(.secondary)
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
                    if !monitor.activeCameraApps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "video.fill").foregroundStyle(.red).font(.caption)
                                Text("CAMERA ACCESS")
                                    .font(.caption2).fontWeight(.semibold).foregroundStyle(.secondary)
                                Spacer()
                                Button("Settings ↗") { monitor.openCameraSettings() }
                                    .font(.caption2).foregroundStyle(.red).buttonStyle(.plain)
                                    .cursor(.pointingHand)
                            }
                            ForEach(monitor.activeCameraApps, id: \.self) { app in
                                Text(app).font(.callout).padding(.vertical, 4)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        Divider()
                    }

                    if !monitor.activeMicApps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "mic.fill").foregroundStyle(.orange).font(.caption)
                                Text("MICROPHONE ACCESS")
                                    .font(.caption2).fontWeight(.semibold).foregroundStyle(.secondary)
                                Spacer()
                                Button("Settings ↗") { monitor.openMicSettings() }
                                    .font(.caption2).foregroundStyle(.orange).buttonStyle(.plain)
                                    .cursor(.pointingHand)
                            }
                            ForEach(monitor.activeMicApps, id: \.self) { app in
                                Text(app).font(.callout).padding(.vertical, 4)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        Divider()
                    }

                    if monitor.activeCameraApps.isEmpty && monitor.activeMicApps.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.title2).foregroundStyle(.green)
                            Text("All Clear").font(.callout).fontWeight(.medium)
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
                Text("Polling every \(monitor.pollInterval)s")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain).font(.caption2).foregroundStyle(.tertiary)
                    .cursor(.pointingHand)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
    }

    private var statusText: String {
        if !monitor.activeCameraApps.isEmpty { return "Camera Active" }
        if !monitor.activeMicApps.isEmpty    { return "Microphone Active" }
        return "Privacy Protected"
    }

    private var statusDetail: String {
        if !monitor.activeCameraApps.isEmpty { return "\(monitor.activeCameraApps.count) app using camera" }
        if !monitor.activeMicApps.isEmpty    { return "\(monitor.activeMicApps.count) app using mic" }
        return "No access detected"
    }
}

// MARK: - History View

struct AccessHistoryView: View {
    @ObservedObject var monitor: PrivacyMonitor

    var body: some View {
        VStack(spacing: 0) {
            makeToolbar(monitor: monitor)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if monitor.recentEvents.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "tray").font(.system(size: 28)).foregroundStyle(.tertiary)
                            Text("No access events yet").font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    } else {
                        ForEach(monitor.recentEvents.prefix(50)) { event in
                            HStack(spacing: 10) {
                                Image(systemName: event.accessType == .camera ? "video.fill" : "mic.fill")
                                    .foregroundStyle(event.accessType == .camera ? .red : .orange)
                                    .font(.caption)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(event.appName).font(.callout)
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
            makeToolbar(monitor: monitor)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {

                    // 1 — Monitoring
                    settingSection("Monitoring") {
                        VStack(alignment: .leading, spacing: 16) {
                            Toggle(isOn: $monitor.showNotifications) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Show Notifications").font(.callout).fontWeight(.medium)
                                    Text("Alert when a new app begins accessing hardware").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.switch)

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Poll Interval").font(.callout).fontWeight(.medium)
                                Picker("", selection: $monitor.pollInterval) {
                                    Text("1s").tag(1)
                                    Text("2s").tag(2)
                                    Text("5s").tag(5)
                                    Text("10s").tag(10)
                                }
                                .pickerStyle(.segmented).labelsHidden()
                            }
                        }
                    }

                    // 2 — Appearance
                    settingSection("Appearance") {
                        VStack(alignment: .leading, spacing: 16) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Theme").font(.callout).fontWeight(.medium)
                                Picker("", selection: $monitor.appTheme) {
                                    ForEach(AppTheme.allCases, id: \.rawValue) {
                                        Text($0.rawValue).tag($0.rawValue.lowercased())
                                    }
                                }
                                .pickerStyle(.segmented).labelsHidden()
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Color Preset").font(.callout).fontWeight(.medium)
                                Picker("", selection: $monitor.colorPreset) {
                                    ForEach(ColorPreset.allCases, id: \.rawValue) {
                                        Text($0.rawValue).tag($0.rawValue)
                                    }
                                }
                                .pickerStyle(.segmented).labelsHidden()
                            }
                        }
                    }

                    // 3 — Updates
                    settingSection("Updates") {
                        VStack(alignment: .leading, spacing: 8) {
                            Button(monitor.isCheckingUpdate ? "Checking…" : "Check for Updates") {
                                monitor.checkForUpdates()
                            }
                            .disabled(monitor.isCheckingUpdate)
                            if !monitor.updateStatus.isEmpty {
                                Text(monitor.updateStatus)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }

                    // 4 — About
                    settingSection("About") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("\(appName) v\(appVersion)").font(.callout).fontWeight(.medium)
                                Spacer()
                                Link("Changelog ↗",
                                     destination: URL(string: "https://github.com/\(githubRepo)/commits/main/")!)
                                    .font(.caption)
                            }
                            Text(appTagline)
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("All data stored locally. Nothing leaves your Mac.")
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(20)
            }

            Divider()
            HStack {
                Spacer()
                Button("Quit \(appName)") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.bordered).controlSize(.small).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func settingSection<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.caption).fontWeight(.bold)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            content()
                .padding(16)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(10)
        }
    }
}

// MARK: - Content View

struct ContentView: View {
    @ObservedObject var monitor: PrivacyMonitor
    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        Group {
            switch monitor.currentView {
            case .monitor:  PrivacyMonitorView(monitor: monitor)
            case .history:  AccessHistoryView(monitor: monitor)
            case .settings: SettingsView(monitor: monitor)
            }
        }
        .background(themedBackground)
        .onAppear  { applyTheme() }
        .onChange(of: monitor.appTheme)    { _ in applyTheme() }
        .onChange(of: monitor.colorPreset) { _ in applyTheme() }
    }

    private var themedBackground: Color {
        guard monitor.colorPreset == ColorPreset.tokyoNight.rawValue else { return .clear }
        return colorScheme == .dark ? Color(hex: "24283b") : Color(hex: "e6e7ed")
    }

    private func applyTheme() {
        let t = AppTheme(rawValue: monitor.appTheme.capitalized) ?? .system
        NSApp.appearance = t == .light ? NSAppearance(named: .aqua)
                         : t == .dark  ? NSAppearance(named: .darkAqua)
                         : nil
    }
}

// MARK: - App Entry

@main
struct MicCameraGuardApp: App {
    @StateObject private var monitor = PrivacyMonitor()

    var body: some Scene {
        MenuBarExtra {
            ContentView(monitor: monitor)
                .frame(width: 400, height: 480)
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
