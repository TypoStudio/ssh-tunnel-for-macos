import SwiftUI

@main
struct SSHTunnelApp: App {
    @State private var store = ConfigStore()
    @State private var status = TunnelStatus()
    @State private var processManager: SSHProcessManager
    @State private var pendingImport: SSHTunnelConfig?
    @State private var settings = AppSettings()
    @State private var traffic = TunnelTrafficMonitor()
    @Environment(\.openWindow) private var openWindow

    init() {
        let s = TunnelStatus()
        _status = State(initialValue: s)
        _processManager = State(initialValue: SSHProcessManager(status: s))
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(store: store, processManager: processManager, status: status, settings: settings)
                .onReceive(NotificationCenter.default.publisher(for: .openManagerWindow)) { _ in
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
        } label: {
            menuBarImage
                .onAppear {
                    // label onAppear fires once at app launch
                    if settings.notificationsEnabled {
                        NotificationService.requestAuthorization()
                    }
                    autoConnectOnLaunch()
                    if settings.openManagerOnLaunch {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            openWindow(id: "main")
                            NSApp.activate(ignoringOtherApps: true)
                        }
                    }
                    if settings.autoCheckForUpdates {
                        Task {
                            if let info = try? await UpdateService.checkForUpdate() {
                                NSApp.activate(ignoringOtherApps: true)
                                showUpdateAlert(info: info)
                            }
                        }
                    }
                }
        }
        .onChange(of: settings.showTunnelSpeed ? processManager.trafficSources : [:], initial: true) { _, sources in
            traffic.update(sources: sources)
        }

        Settings {
            SettingsView(settings: settings)
        }

        Window(String(localized: "SSH Tunnel Manager"), id: "main") {
            TunnelListView(store: store, processManager: processManager, status: status)
                .onOpenURL { url in
                    handleURL(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    traffic.update(sources: [:])
                    processManager.disconnectOnQuit(configs: store.configs)
                    processManager.removeAllAskPassScripts()
                }
                .sheet(item: $pendingImport) { config in
                    ImportConfirmView(config: config, store: store)
                }
                .frame(minWidth: 600, minHeight: 400)
        }
        .defaultSize(width: 750, height: 500)

        WindowGroup(String(localized: "Connection Log"), id: "log", for: UUID.self) { $configId in
            if let configId {
                LogView(configId: configId, processManager: processManager)
            }
        }
        .defaultSize(width: 550, height: 400)
    }

    private var menuBarImage: Image {
        let symbol = status.hasAnyConnection ? "light.beacon.max.fill" : "light.beacon.max"
        guard settings.showTunnelSpeed, status.hasAnyConnection, let speed = traffic.speed else {
            return Image(systemName: symbol)
        }

        // MenuBarExtra uses a single status item image. Keep its width stable as rates change.
        let upload = TunnelSpeed.format(speed.upload)
        let download = TunnelSpeed.format(speed.download)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        let image = NSImage(size: NSSize(width: 77, height: 22), flipped: false) { _ in
            for (arrow, value, y) in [("↑", upload, 11.0), ("↓", download, 0.0)] {
                let width = value.size(withAttributes: attributes).width
                value.draw(at: NSPoint(x: 44 - width, y: y), withAttributes: attributes)
                arrow.draw(at: NSPoint(x: 47, y: y), withAttributes: attributes)
            }
            icon?.draw(in: NSRect(x: 59, y: 2, width: 18, height: 18))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = String(localized: "Tunnel upload \(upload), download \(download)")
        return Image(nsImage: image)
    }

    private func autoConnectOnLaunch() {
        for config in store.configs where config.autoConnect && config.isConnectable {
            processManager.connect(config)
        }
    }

    private func handleURL(_ url: URL) {
        guard url.scheme == "sshtunnel" else { return }
        if let config = ShareService.decode(url.absoluteString) {
            pendingImport = config
        }
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let openManagerWindow = Notification.Name("openManagerWindow")
}

// MARK: - URL Import Confirmation

struct ImportConfirmView: View {
    let config: SSHTunnelConfig
    let store: ConfigStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text(String(localized: "Import Tunnel Configuration?"))
                .font(.headline)

            GroupBox {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent(String(localized: "Name"), value: config.name.isEmpty ? "-" : config.name)
                    LabeledContent(String(localized: "Host"), value: "\(config.username)@\(config.host):\(config.port)")
                    LabeledContent(String(localized: "Tunnels"), value: "\(config.tunnels.count) rule(s)")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Button(String(localized: "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(String(localized: "Import")) {
                    store.add(config)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 350)
    }
}
