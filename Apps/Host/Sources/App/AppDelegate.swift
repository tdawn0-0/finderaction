import AppKit
import FinderActionsCore
import UserNotifications

/// Always-resident process lifecycle: native status menu, IPC, execution, and CLI dump.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    // Explicit arguments avoid a Swift 6.1 stored-property default-argument lowering crash.
    let appState = HostRuntimeState(store: .makeDefault(), logStore: nil, preferences: .live)

    private var ipcServer: IPCServer?
    private var statusMenuController: StatusMenuController?
    private var settingsLauncher: SettingsHelperLauncher?
    private var serviceProvider: FinderServiceProvider?

    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--dump-actions") {
            dumpActionsAndExit()
            return
        }

        appState.bootstrap()
        UNUserNotificationCenter.current().delegate = self

        let settingsLauncher = SettingsHelperLauncher()
        self.settingsLauncher = settingsLauncher
        statusMenuController = StatusMenuController(
            appState: appState,
            openSettings: { [weak settingsLauncher] in
                settingsLauncher?.open(.settings)
            }
        )

        startIPC()
        publishSnapshot()
        startServices()

        DistributedNotificationCenter.default().post(
            name: Notification.Name(IPCConstants.hostReadyNotification),
            object: nil
        )

        if appState.needsOnboarding {
            settingsLauncher.open(.onboarding)
        }
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        settingsLauncher?.open(.settings)
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionID = response.notification.request.content.userInfo["actionID"] as? String
        Task { @MainActor [weak self] in
            guard let self else { return }
            WorkflowFeedback.requestNavigation(destination: "logs", actionID: actionID, preferences: self.appState.preferences)
            self.settingsLauncher?.open(.settings)
        }
        completionHandler()
    }

    private func dumpActionsAndExit() {
        appState.bootstrap()
        let manifest = appState.effectiveManifest
        let ids = manifest.actions.map(\.id)
        let enabled = manifest.actions.filter(\.enabled).map(\.id)
        print("LOADED_ACTIONS=\(ids.joined(separator: ","))")
        print("ENABLED_ACTIONS=\(enabled.joined(separator: ","))")
        print("MANIFEST_PATH=\(appState.store.fileURL.path)")
        print("ACTION_COUNT=\(ids.count)")
        fflush(stdout)
        exit(0)
    }

    private func startIPC() {
        let server = IPCServer(appState: appState, confirmMove: { await MoveHereConfirmer.ask($0) })
        server.onSnapshotNeeded = { [weak self] in
            self?.publishSnapshot()
        }
        server.onConfigurationChanged = { [weak self] in
            self?.appState.reloadConfiguration()
            self?.publishSnapshot()
        }
        server.start()
        ipcServer = server
    }

    private func startServices() {
        let provider = FinderServiceProvider(
            snapshot: { [appState] in SnapshotBuilder.build(from: appState.effectiveManifest, hostRunning: true) },
            run: { [weak self] request in
                guard let json = try? JSONCoding.encodeToString(request) else { return }
                self?.ipcServer?.processJSON(json)
            }
        )
        serviceProvider = provider
        NSApp.servicesProvider = provider
        NSUpdateDynamicServices()
    }

    private func publishSnapshot() {
        let snapshot = SnapshotBuilder.build(
            from: appState.effectiveManifest,
            hostRunning: true
        )
        SnapshotPublisher.publish(snapshot)
    }
}

/// Host-side prompt shown before Move Here moves files. Execute requests arrive as
/// unauthenticated distributed notifications (ADR 0001), so the user confirms here.
@MainActor
enum MoveHereConfirmer {
    private static let listedItemLimit = 5

    static func ask(_ request: MoveHereConfirmation) async -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        let destinationName = (request.destination as NSString).lastPathComponent
        alert.messageText = String.localizedStringWithFormat(
            NSLocalizedString("Move %lld item(s) to “%@”?", comment: "Move Here confirmation title"),
            Int64(request.sources.count), destinationName)

        var lines = request.sources.prefix(listedItemLimit).map { path in
            let source = path as NSString
            return "\(source.lastPathComponent) — \(source.deletingLastPathComponent)"
        }
        let rest = request.sources.count - listedItemLimit
        if rest > 0 {
            lines.append(String.localizedStringWithFormat(
                NSLocalizedString("and %lld more", comment: "Move Here confirmation: remaining item count"), Int64(rest)))
        }
        lines.append("")
        lines.append(String.localizedStringWithFormat(
            NSLocalizedString("Destination: %@", comment: "Move Here confirmation: destination folder"), request.destination))
        alert.informativeText = lines.joined(separator: "\n")

        alert.addButton(withTitle: String(localized: "Move"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
