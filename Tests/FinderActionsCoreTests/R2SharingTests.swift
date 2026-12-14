import Foundation
import Testing
@testable import FinderActionsCore

@Suite("R2 configuration")
struct R2ConfigurationTests {
    @Test func disabledDraftMayBeIncomplete() {
        let configuration = R2Configuration()
        #expect(configuration.validationError == nil)
        #expect(!configuration.isReady)
    }

    @Test func enabledSetupRequiresEveryField() {
        var configuration = R2Configuration(isEnabled: true)
        #expect(configuration.validationError == "Enter a Cloudflare account ID.")
        configuration.accountID = "0123456789abcdef0123456789abcdef"
        #expect(configuration.validationError == "Enter an R2 access key ID.")
        configuration.accessKeyID = "access"
        #expect(configuration.validationError == "Enter an R2 secret access key.")
        configuration.secretAccessKey = "secret"
        #expect(configuration.validationError == "Enter an R2 bucket name.")
        configuration.bucket = "share"
        #expect(configuration.validationError?.contains("custom domain") == true)
        configuration.publicBaseURL = "files.example.com"
        #expect(configuration.validationError == nil)
        #expect(configuration.isReady)
    }

    @Test func customDomainNormalization() throws {
        let url = try #require(R2Configuration.normalizedBaseURL(from: " files.example.com/assets/ "))
        #expect(url.absoluteString == "https://files.example.com/assets")
        #expect(R2Configuration.normalizedBaseURL(from: "ftp://files.example.com") == nil)
        #expect(R2Configuration.normalizedBaseURL(from: "https:///nohost") == nil)
        #expect(R2Configuration.normalizedBaseURL(from: "https://user:pass@files.example.com") == nil)

        let configuration = R2Configuration(
            isEnabled: true,
            accountID: " account ",
            accessKeyID: " key ",
            secretAccessKey: " secret ",
            bucket: " bucket ",
            publicBaseURL: " files.example.com/ ",
            keyPrefix: " /team//uploads/ "
        ).normalized()
        #expect(configuration.accountID == "account")
        #expect(configuration.publicBaseURL == "https://files.example.com")
        #expect(configuration.keyPrefix == "team/uploads")
        #expect(configuration.isReady)
    }

    @Test func storeRoundTripsWithOwnerOnlyPermissions() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("r2-config-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = R2ConfigurationStore(directory: directory)
        #expect(try store.load() == nil)

        let configuration = R2Configuration(
            isEnabled: true,
            accountID: "0123456789abcdef0123456789abcdef",
            accessKeyID: "access",
            secretAccessKey: "secret",
            bucket: "share",
            publicBaseURL: "https://files.example.com",
            keyPrefix: "shared"
        )
        try store.save(configuration)
        #expect(try store.load() == configuration)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        try store.remove()
        #expect(try store.load() == nil)
    }

    private func readyConfiguration() -> R2Configuration {
        R2Configuration(
            isEnabled: true,
            accountID: "0123456789abcdef0123456789abcdef",
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            bucket: "share",
            publicBaseURL: "https://files.example.com",
            keyPrefix: "shared"
        )
    }

    @Test func generatedActionOnlyAppearsWhenReady() throws {
        var configuration = readyConfiguration()
        var manifest = R2Actions.compose(baseManifest: DefaultActions.manifest(), configuration: configuration)
        let action = try #require(manifest.actions.first { $0.id == R2Actions.actionId })
        #expect(action.type == .builtin)
        #expect(action.builtinId == R2BuiltinID.upload.rawValue)
        #expect(action.showWhen == .filesOnly)
        #expect(action.allowedMenuKinds == [.contextualMenuForItems])
        #expect(R2Actions.stripGenerated(from: manifest).actions.count == DefaultActions.manifest().actions.count)
        #expect(!OpenWithActions.baseManifest(from: manifest).actions.contains { $0.id == R2Actions.actionId })

        configuration.isEnabled = false
        manifest = R2Actions.compose(baseManifest: manifest, configuration: configuration)
        #expect(!manifest.actions.contains { $0.id == R2Actions.actionId })

        configuration.isEnabled = true
        configuration.bucket = ""
        manifest = R2Actions.compose(baseManifest: manifest, configuration: configuration)
        #expect(!manifest.actions.contains { $0.id == R2Actions.actionId })
    }

    @Test func generatedActionFiltersToSelectedFiles() {
        let manifest = R2Actions.compose(
            baseManifest: ActionManifest(),
            configuration: readyConfiguration()
        )
        let snapshot = SnapshotBuilder.build(from: manifest)
        func visible(paths: [String], directories: [Bool], kind: MenuKind) -> Bool {
            let filtered = SnapshotBuilder.filter(
                snapshot,
                context: SelectionContext(paths: paths, isDirectory: directories, menuKind: kind)
            )
            return filtered.items.contains { $0.actionId == R2Actions.actionId }
        }
        #expect(visible(paths: ["/a.txt"], directories: [false], kind: .contextualMenuForItems))
        #expect(!visible(paths: ["/a.txt"], directories: [false], kind: .contextualMenuForContainer))
        #expect(!visible(paths: ["/folder"], directories: [true], kind: .contextualMenuForItems))
        #expect(!visible(paths: [], directories: [], kind: .contextualMenuForItems))
    }

    @Test func authoringAcceptsR2Builtin() {
        let action = ActionDefinition(id: "x", name: "X", type: .builtin, builtinId: R2BuiltinID.upload.rawValue)
        #expect(ActionAuthoring.validationError(action) == nil)
        var unsupported = action
        unsupported.builtinId = "not-r2"
        #expect(ActionAuthoring.validationError(unsupported) != nil)
    }
}

@Suite("R2 object keys and links")
struct R2ObjectKeyTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_797_251_696) // 2026-12-14T12:34:56Z

    @Test func keyUsesPrefixDateAndCollisionToken() {
        let key = R2ObjectKey.make(
            fileName: "My Photo 1.png",
            prefix: "/team//uploads/",
            date: fixedDate,
            uniqueID: "ABCDEF12-3456-7890-ABCD-EF1234567890"
        )
        #expect(key == "team/uploads/2026/12/14/abcdef12-My-Photo-1.png")
    }

    @Test func keyFiltersPathSeparatorsAndReservedCharacters() {
        #expect(R2ObjectKey.make(
            fileName: "../../etc/a:b?c#d.png",
            prefix: "",
            date: fixedDate,
            uniqueID: "12345678"
        ) == "2026/12/14/12345678-a-b-c-d.png")
        #expect(R2ObjectKey.make(fileName: "  ", prefix: "", date: fixedDate, uniqueID: "12345678")
            == "2026/12/14/12345678-file")
    }

    @Test func shareLinkUsesCustomDomain() {
        #expect(R2ShareLink.make(
            baseURL: "files.example.com/base/",
            key: "shared/my photo 中文.png"
        ) == "https://files.example.com/base/shared/my%20photo%20%E4%B8%AD%E6%96%87.png")
        #expect(R2ShareLink.make(baseURL: "", key: "a.txt") == nil)
    }

    @Test func pathEncodingMatchesS3CanonicalRules() {
        #expect(R2ShareLink.encodePathComponent("a b/c+&.png") == "a%20b%2Fc%2B%26.png")
    }
}

@Suite("R2 signer")
struct R2SignerTests {
    private func configuration() -> R2Configuration {
        R2Configuration(
            isEnabled: true,
            accountID: "0123456789abcdef0123456789abcdef",
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            bucket: "share",
            publicBaseURL: "https://files.example.com"
        )
    }

    @Test func signingMatchesKnownVector() throws {
        let signed = try #require(R2Signer.signedPutRequest(
            configuration: configuration(),
            key: "shared/2026/12/14/abc123-my photo.png",
            payloadHash: "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
            contentType: "image/png",
            date: Date(timeIntervalSince1970: 1_797_251_696)
        ))
        #expect(signed.url.absoluteString
            == "https://0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com/share/shared/2026/12/14/abc123-my%20photo.png")
        #expect(signed.headers["x-amz-date"] == "20261214T123456Z")
        #expect(signed.headers["x-amz-content-sha256"]
            == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        #expect(signed.headers["Authorization"]
            == "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20261214/auto/s3/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature=2123bb200aaf5c8857d8867fe0f80bed84e61861cb5ce98318a755d2f76dfdfe")
    }

    @Test func payloadHashStreamsFileContents() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("r2-hash-\(UUID().uuidString)")
        try Data("hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try R2Signer.payloadHash(forFileAt: url)
            == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
    }
}

@Suite("R2 uploader", .serialized)
struct R2UploaderTests {
    private func readyConfiguration() -> R2Configuration {
        R2Configuration(
            isEnabled: true,
            accountID: "0123456789abcdef0123456789abcdef",
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            bucket: "share",
            publicBaseURL: "https://files.example.com",
            keyPrefix: "shared"
        )
    }

    private func makeFile(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("r2-upload-\(UUID().uuidString).txt")
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func makeUploader() -> R2Uploader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [R2MockURLProtocol.self]
        return R2Uploader(session: URLSession(configuration: configuration))
    }

    @Test func uploadsAndBuildsCustomDomainLink() throws {
        defer { R2MockURLProtocol.handler = nil }
        let file = try makeFile("hello")
        defer { try? FileManager.default.removeItem(at: file) }
        R2MockURLProtocol.handler = { request in
            #expect(request.httpMethod == "PUT")
            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("AWS4-HMAC-SHA256") == true)
            #expect(request.value(forHTTPHeaderField: "x-amz-content-sha256")
                == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
            let response = HTTPURLResponse(
                url: try #require(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data())
        }

        let object = try makeUploader().upload(
            fileURL: file,
            key: "shared/2026/12/14/abc123-file.txt",
            configuration: readyConfiguration()
        )
        #expect(object.key == "shared/2026/12/14/abc123-file.txt")
        #expect(object.shareURL == "https://files.example.com/shared/2026/12/14/abc123-file.txt")
        #expect(object.byteCount == 5)
    }

    @Test func serverErrorIncludesR2CodeAndMessage() throws {
        defer { R2MockURLProtocol.handler = nil }
        let file = try makeFile("hello")
        defer { try? FileManager.default.removeItem(at: file) }
        R2MockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: try #require(request.url),
                statusCode: 403,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            let body = Data("<Error><Code>AccessDenied</Code><Message>Invalid token</Message></Error>".utf8)
            return (response, body)
        }

        do {
            _ = try makeUploader().upload(
                fileURL: file,
                key: "shared/file.txt",
                configuration: readyConfiguration()
            )
            Issue.record("Expected upload to fail")
        } catch let error as R2UploadError {
            #expect(error == .server(status: 403, detail: "AccessDenied: Invalid token"))
        }
    }

    @Test func disabledConfigurationIsRejectedBeforeNetwork() throws {
        defer { R2MockURLProtocol.handler = nil }
        let file = try makeFile("hello")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: R2UploadError.self) {
            _ = try makeUploader().upload(
                fileURL: file,
                key: "shared/file.txt",
                configuration: R2Configuration()
            )
        }
    }
}

private final class R2MockURLProtocol: URLProtocol, @unchecked Sendable {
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
