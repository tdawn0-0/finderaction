import Testing
import Foundation
import FinderActionsCore

private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

@Suite("Move Here confirmation") @MainActor
struct MoveHereConfirmationTests {
    private struct Fixture {
        let root: URL, store: ManifestStore, host: HostRuntimeState, server: IPCServer
        let asked: Box<[MoveHereConfirmation]>
    }

    private func fixture(
        prefs: PreferencesStore = .memory(["notificationsEnabled": false]),
        answer: @escaping @MainActor (MoveHereConfirmation, HostRuntimeState) -> Bool
    ) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("movehere-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ManifestStore(fileURL: root.appendingPathComponent("config/manifest.json"), actionsDirectoryURL: root.appendingPathComponent("config/Actions"))
        let host = HostRuntimeState(store: store, preferences: prefs, writePasteboardURLs: { _ in })
        host.bootstrap()
        let asked = Box<[MoveHereConfirmation]>([])
        let server = IPCServer(appState: host, confirmMove: { [host] request in
            asked.withLock { $0.append(request) }
            return answer(request, host)
        })
        return Fixture(root: root, store: store, host: host, server: server, asked: asked)
    }

    private func send(_ f: Fixture, _ id: String, _ paths: [String], container: String, kind: MenuKind) async throws {
        let before = f.host.logStore.recent().count
        f.server.processJSON(try JSONCoding.encodeToString(ExecuteRequest(actionId: id, paths: paths, containerPath: container, menuKind: kind)))
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while f.host.logStore.recent().count == before && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func touch(_ url: URL, _ text: String = "x") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Creates src/a.txt and dst/, then cuts a.txt. Returns (file, dst).
    private func cutOneFile(_ f: Fixture) async throws -> (String, URL) {
        let src = f.root.appendingPathComponent("src"), dst = f.root.appendingPathComponent("dst")
        try touch(src.appendingPathComponent("a.txt"))
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
        let file = src.appendingPathComponent("a.txt").path
        try await send(f, CutActions.cutActionId, [file], container: src.path, kind: .contextualMenuForItems)
        return (file, dst)
    }

    @Test func declinedMoveLeavesFilesAndQueue() async throws {
        let f = try fixture { _, _ in false }; defer { try? FileManager.default.removeItem(at: f.root) }
        let (file, dst) = try await cutOneFile(f)
        try await send(f, CutActions.moveHereActionId, [dst.path], container: dst.path, kind: .contextualMenuForContainer)

        #expect(FileManager.default.fileExists(atPath: file))
        #expect(f.host.cutBuffer.items == [file])
        let log = try #require(f.host.logStore.recent().first)
        #expect(!log.success)
        #expect(log.summary == String(localized: "Move Here cancelled"))
        #expect(f.asked.withLock { $0 } == [MoveHereConfirmation(sources: [file], destination: dst.path)])
    }

    @Test func approvedMoveMovesFiles() async throws {
        let f = try fixture { _, _ in true }; defer { try? FileManager.default.removeItem(at: f.root) }
        let (file, dst) = try await cutOneFile(f)
        try await send(f, CutActions.moveHereActionId, [dst.path], container: dst.path, kind: .contextualMenuForContainer)

        #expect(FileManager.default.fileExists(atPath: dst.appendingPathComponent("a.txt").path))
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(f.host.cutBuffer.isEmpty)
        #expect(f.host.logStore.recent().first?.success == true)
        #expect(f.asked.withLock { $0.count } == 1)
    }

    @Test func cutAndClearNeverPrompt() async throws {
        let f = try fixture { _, _ in false }; defer { try? FileManager.default.removeItem(at: f.root) }
        let (file, _) = try await cutOneFile(f)
        #expect(f.host.cutBuffer.items == [file])
        try await send(f, CutActions.clearActionId, [f.root.path], container: f.root.path, kind: .contextualMenuForContainer)

        #expect(f.host.cutBuffer.isEmpty)
        #expect(f.asked.withLock { $0.isEmpty })
    }

    @Test func disabledPreferenceSkipsPrompt() async throws {
        let prefs = PreferencesStore.memory(["notificationsEnabled": false])
        let f = try fixture(prefs: prefs) { _, _ in false }; defer { try? FileManager.default.removeItem(at: f.root) }
        // First-launch bootstrap seeds defaults, so turn the prompt off afterwards.
        SharedConfiguration.saveConfirmMoveHere(false, preferences: prefs)
        f.host.reloadConfiguration()
        #expect(!f.host.confirmMoveHere)
        let (file, dst) = try await cutOneFile(f)
        try await send(f, CutActions.moveHereActionId, [dst.path], container: dst.path, kind: .contextualMenuForContainer)

        #expect(FileManager.default.fileExists(atPath: dst.appendingPathComponent("a.txt").path))
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(f.asked.withLock { $0.isEmpty })
    }

    @Test func queueChangedDuringPromptCancels() async throws {
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("movehere-other-\(UUID().uuidString).txt").resolvingSymlinksInPath()
        try Data("y".utf8).write(to: other); defer { try? FileManager.default.removeItem(at: other) }
        let f = try fixture { _, host in
            host.cutBuffer.set([other.path])
            return true
        }
        defer { try? FileManager.default.removeItem(at: f.root) }
        let (file, dst) = try await cutOneFile(f)
        try await send(f, CutActions.moveHereActionId, [dst.path], container: dst.path, kind: .contextualMenuForContainer)

        #expect(FileManager.default.fileExists(atPath: file))
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dst.path).isEmpty)
        #expect(f.host.logStore.recent().first?.summary == String(localized: "Move Here cancelled"))
    }

    @Test func resetRestoresConfirmation() throws {
        let prefs = PreferencesStore.memory(["notificationsEnabled": false])
        let f = try fixture(prefs: prefs) { _, _ in true }; defer { try? FileManager.default.removeItem(at: f.root) }
        SharedConfiguration.saveConfirmMoveHere(false, preferences: prefs)
        #expect(!SharedConfiguration.loadConfirmMoveHere(preferences: prefs))
        try SharedConfiguration.resetToDefaults(store: f.store, preferences: prefs)
        #expect(SharedConfiguration.loadConfirmMoveHere(preferences: prefs))
    }

    @Test func settingsTogglePersistsToHost() throws {
        let prefs = PreferencesStore.memory(["notificationsEnabled": false])
        let f = try fixture(prefs: prefs) { _, _ in true }; defer { try? FileManager.default.removeItem(at: f.root) }
        #expect(f.host.confirmMoveHere)

        let app = AppState(store: f.store, preferences: prefs); app.bootstrap()
        #expect(app.confirmMoveHereEnabled)
        app.confirmMoveHereEnabled = false; app.persistSettings()
        f.host.reloadConfiguration()
        #expect(!f.host.confirmMoveHere)

        let reopened = AppState(store: f.store, preferences: prefs); reopened.reloadManifest()
        #expect(!reopened.confirmMoveHereEnabled)
    }
}
