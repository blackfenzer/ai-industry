import AppKit
import FactoryCore
import SwiftUI
import UserNotifications

@main
struct AIIndustryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("AI Industry") {
            OverviewView(model: delegate.model)
                .frame(minWidth: 960, minHeight: 600)
                .preferredColorScheme(.dark)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { delegate.updater.check(userInitiated: true) }
            }
        }
    }
}

@MainActor
@Observable
final class AppModel {
    let store = FactoryStore()
    var serverError: String?
    private(set) var simulating = false
    @ObservationIgnored private var simulation: Task<Void, Never>?

    func toggleSimulator() {
        if let simulation {
            simulation.cancel()
            self.simulation = nil
            simulating = false
            return
        }
        simulating = true
        simulation = Task {
            for (delay, event) in Simulator.script() {
                try? await Task.sleep(for: .seconds(delay))
                if Task.isCancelled { return }
                store.ingest(event)
            }
            simulation = nil
            simulating = false
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()
    let updater = Updater()
    private var server: HookServer?
    /// Notifications and updates need a real .app bundle; `swift run` has none.
    private var bundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            exit(renderSnapshot(to: args[i + 1]) ? 0 : 1)
        }
        if args.contains("--bench") {
            print(benchmark())
            exit(0)
        }
        NSApp.setActivationPolicy(.regular)
        let store = model.store
        store.onChange = {
            NSApp.dockTile.badgeLabel = store.cloggedCount > 0 ? "\(store.cloggedCount)" : nil
        }
        store.onNotify = { [weak self] title, body, session in self?.notify(title, body, session) }

        if bundled {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
            updater.check(userInitiated: false)
        }

        Task {
            do {
                let server = try HookServer { event, host in
                    // JSON is already parsed on the server queue; resolve git here too, then hop to main.
                    let identity = store.resolver.identity(for: event.cwd)
                    Task { @MainActor in store.ingest(event, hostBundle: host, identity: identity) }
                }
                self.server = server
                _ = try await server.start()
            } catch {
                model.serverError = "Hook server on port \(HookServer.defaultPort) failed: \(error.localizedDescription)"
            }
        }
    }

    private func notify(_ title: String, _ body: String, _ session: String) {
        guard bundled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["session": session]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func jump(session: String) {
        Update.runningApp(model.store.hostBundle(session: session))?.activate()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let session = response.notification.request.content.userInfo["session"] as? String ?? ""
        await MainActor.run { jump(session: session) }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    static let floor = Color(hex: 0x14181A)
    static let panel = Color(hex: 0x1B2024)
    static let edge = Color(hex: 0x2E373D)
    static let belt = Color(hex: 0xF5C518)
    static let done = Color(hex: 0x38BDF8)
    static let alarm = Color(hex: 0xFF4D4F)
    static let ink = Color(hex: 0xF1F5F9)
    static let inkDim = Color(hex: 0x94A3B8)
    static let idleMark = Color(hex: 0x475569)
    static let gridMinor = Color(hex: 0x1C2226)
    static let gridMajor = Color(hex: 0x262F35)
    static let track = Color(hex: 0x232A2E)
    static let rail = Color(hex: 0x3A444A)
}

extension FacilityStatus {
    var color: Color {
        switch self {
        case .idle: .idleMark
        case .active: .belt
        case .clogged: .alarm
        case .complete: .done
        }
    }

    var label: String {
        switch self {
        case .idle: "IDLE"
        case .active: "ACTIVE"
        case .clogged: "CLOGGED"
        case .complete: "COMPLETE"
        }
    }
}

extension FactoryStatus {
    var color: Color {
        switch self {
        case .running: .belt
        case .clogged: .alarm
        case .idle: .done
        }
    }
}

/// `@State` resolves to a SwiftUI macro whose plugin ships only with full Xcode; the property wrapper
/// behind this alias is the same storage and builds with Command Line Tools too.
typealias ViewState<Value> = SwiftUI.State<Value>
