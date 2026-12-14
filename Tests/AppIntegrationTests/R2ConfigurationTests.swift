import Testing
import Foundation
import FinderActionsCore

@Suite("R2 configuration workflow") @MainActor
struct R2ConfigurationWorkflowTests {
    private func fixture() throws -> (URL, ManifestStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("r2-\(UUID().uuidString)")
        let store = ManifestStore(
            fileURL: root.appendingPathComponent("manifest.json"),
            actionsDirectoryURL: root.appendingPathComponent("Actions")
        )
        try store.ensureDirectories()
        return (root, store)
    }

    private func configuration() -> R2Configuration {
        R2Configuration(
            isEnabled: true,
            accountID: "0123456789abcdef0123456789abcdef",
            accessKeyID: "access",
            secretAccessKey: "secret",
            bucket: "share",
            publicBaseURL: "files.example.com",
            keyPrefix: "shared"
        )
    }

    @Test func appSaveComposesActionAndHostReloadsIt() throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(store: store, preferences: .memory())
        state.reloadManifest()
        #expect(!state.effectiveManifest.actions.contains { $0.id == R2Actions.actionId })

        let result = state.saveR2Configuration(configuration())
        #expect(result == .saved)
        #expect(state.r2Configuration.publicBaseURL == "https://files.example.com")
        #expect(state.effectiveManifest.actions.contains { $0.id == R2Actions.actionId })
        #expect(try R2ConfigurationStore(directory: root).load() == state.r2Configuration)

        let host = HostRuntimeState(store: store, preferences: .memory())
        host.bootstrap()
        #expect(host.r2Configuration == state.r2Configuration)
        #expect(host.effectiveManifest.actions.contains { $0.id == R2Actions.actionId })
    }

    @Test func incompleteEnabledSetupIsSavedButStaysHidden() throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(store: store, preferences: .memory())
        state.reloadManifest()

        var incomplete = configuration()
        incomplete.secretAccessKey = ""
        let result = state.saveR2Configuration(incomplete)
        #expect(result == .needsAttention("Enter an R2 secret access key."))
        #expect(state.r2Configuration.isEnabled)
        #expect(try R2ConfigurationStore(directory: root).load() == state.r2Configuration)
        #expect(!state.effectiveManifest.actions.contains { $0.id == R2Actions.actionId })

        let host = HostRuntimeState(store: store, preferences: .memory())
        host.bootstrap()
        #expect(!host.effectiveManifest.actions.contains { $0.id == R2Actions.actionId })
    }

    @Test func disabledSetupHidesActionWithoutDiscardingCredentials() throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(store: store, preferences: .memory())
        state.reloadManifest()

        var disabled = configuration()
        disabled.isEnabled = false
        #expect(state.saveR2Configuration(disabled) == .saved)
        #expect(!state.effectiveManifest.actions.contains { $0.id == R2Actions.actionId })
        #expect(try R2ConfigurationStore(directory: root).load()?.secretAccessKey == "secret")
    }

    @Test func executorUploadsAndCopiesShareLink() throws {
        let (root, store) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let r2Store = R2ConfigurationStore(directory: root)
        try r2Store.save(configuration())

        let file = root.appendingPathComponent("hello.txt")
        try Data("hello".utf8).write(to: file)

        let clipboard = R2ClipboardBox()
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [R2AppMockURLProtocol.self]
        let executor = ActionExecutor(
            store: store,
            writePasteboardText: { clipboard.set($0) },
            r2ConfigurationStore: r2Store,
            r2Uploader: R2Uploader(session: URLSession(configuration: sessionConfiguration))
        )
        R2AppMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: try #require(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data())
        }
        defer { R2AppMockURLProtocol.handler = nil }

        let action = try #require(
            R2Actions.compose(baseManifest: ActionManifest(), configuration: configuration())
                .actions.first { $0.id == R2Actions.actionId }
        )
        let result = executor.execute(action: action, paths: [file.path], containerPath: root.path)
        #expect(result.success)
        #expect(result.summary == String.localizedStringWithFormat(
            NSLocalizedString("Uploaded %lld file(s) and copied link", comment: ""), Int64(1)))
        let link = try #require(clipboard.value)
        #expect(link.hasPrefix("https://files.example.com/shared/"))
        #expect(link.hasSuffix("-hello.txt"))
    }
}

private final class R2ClipboardBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    func set(_ value: String) {
        lock.lock()
        defer { lock.unlock() }
        stored = value
    }

    var value: String? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private final class R2AppMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
