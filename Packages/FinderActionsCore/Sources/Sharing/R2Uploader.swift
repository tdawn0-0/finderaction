import Foundation
import UniformTypeIdentifiers

public struct R2UploadedObject: Sendable, Equatable {
    public let key: String
    public let shareURL: String
    public let byteCount: Int64

    public init(key: String, shareURL: String, byteCount: Int64) {
        self.key = key
        self.shareURL = shareURL
        self.byteCount = byteCount
    }
}

public enum R2UploadError: LocalizedError, Equatable, Sendable {
    case invalidConfiguration(String)
    case missingFile(String)
    case notAFile(String)
    case fileTooLarge(Int64)
    case invalidEndpoint
    case network(String)
    case server(status: Int, detail: String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let message):
            return message
        case .missingFile(let name):
            return String(localized: "File not found: \(name)")
        case .notAFile(let name):
            return String(localized: "Not a file: \(name)")
        case .fileTooLarge(let bytes):
            return String(localized: "File is larger than the 5 GiB single-upload limit (\(bytes) bytes).")
        case .invalidEndpoint:
            return String(localized: "Could not build the R2 upload URL. Check the account ID and bucket name.")
        case .network(let message):
            return String(localized: "Network error: \(message)")
        case .server(let status, let detail):
            return String(localized: "R2 rejected the upload (HTTP \(status)): \(detail)")
        }
    }
}

/// Direct-to-R2 uploads through the S3-compatible API. Blocks the calling
/// thread while URLSession transfers the file, so callers must stay off the
/// main thread (ActionExecutor already does).
public struct R2Uploader: @unchecked Sendable {
    /// R2's S3 PutObject limit. Larger files would need multipart upload.
    public static let maximumSinglePutBytes: Int64 = 5 * 1024 * 1024 * 1024

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func upload(
        fileURL: URL,
        key: String,
        configuration: R2Configuration,
        now: Date = Date()
    ) throws -> R2UploadedObject {
        guard configuration.isEnabled else {
            throw R2UploadError.invalidConfiguration(String(localized: "Cloudflare R2 sharing is disabled."))
        }
        if let validationError = configuration.validationError {
            throw R2UploadError.invalidConfiguration(validationError)
        }

        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else {
            throw R2UploadError.missingFile(fileURL.lastPathComponent)
        }
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try fileManager.attributesOfItem(atPath: fileURL.path)
        } catch {
            throw R2UploadError.missingFile(fileURL.lastPathComponent)
        }
        guard (attributes[.type] as? FileAttributeType) != .typeDirectory else {
            throw R2UploadError.notAFile(fileURL.lastPathComponent)
        }
        let byteCount = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard byteCount <= Self.maximumSinglePutBytes else {
            throw R2UploadError.fileTooLarge(byteCount)
        }

        let payloadHash: String
        do {
            payloadHash = try R2Signer.payloadHash(forFileAt: fileURL)
        } catch {
            throw R2UploadError.missingFile(fileURL.lastPathComponent)
        }
        let contentType = Self.contentType(for: fileURL)
        guard let signed = R2Signer.signedPutRequest(
            configuration: configuration,
            key: key,
            payloadHash: payloadHash,
            contentType: contentType,
            date: now
        ) else {
            throw R2UploadError.invalidEndpoint
        }

        var request = URLRequest(url: signed.url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 3600
        for (name, value) in signed.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let semaphore = DispatchSemaphore(value: 0)
        let outcome = UploadOutcomeBox()
        let task = session.uploadTask(with: request, fromFile: fileURL) { data, response, error in
            defer { semaphore.signal() }
            if let error {
                outcome.store(.failure(.network(error.localizedDescription)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                outcome.store(.failure(.network(String(localized: "The server did not return an HTTP response."))))
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                let detail = Self.errorDetail(from: data, status: http.statusCode)
                outcome.store(.failure(.server(status: http.statusCode, detail: detail)))
                return
            }
            guard let shareURL = R2ShareLink.make(baseURL: configuration.publicBaseURL, key: key) else {
                outcome.store(.failure(.invalidConfiguration(String(localized: "The custom domain could not build a share link."))))
                return
            }
            outcome.store(.success(R2UploadedObject(
                key: key,
                shareURL: shareURL,
                byteCount: byteCount
            )))
        }
        task.resume()

        if semaphore.wait(timeout: .now() + 3660) == .timedOut {
            task.cancel()
            throw R2UploadError.network(String(localized: "Upload timed out."))
        }
        guard let result = outcome.take() else {
            throw R2UploadError.network(String(localized: "Upload ended without a result."))
        }
        return try result.get()
    }

    private static func contentType(for url: URL) -> String {
        let ext = url.pathExtension
        guard !ext.isEmpty,
              let type = UTType(filenameExtension: ext),
              let mime = type.preferredMIMEType else {
            return "application/octet-stream"
        }
        return mime
    }

    private static func errorDetail(from data: Data?, status: Int) -> String {
        guard let data, !data.isEmpty,
              let text = String(data: data, encoding: .utf8) else {
            return "HTTP \(status)"
        }
        let code = value(of: "Code", in: text)
        let message = value(of: "Message", in: text)
        if let code, let message { return "\(code): \(message)" }
        if let code { return code }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "HTTP \(status)" : String(trimmed.prefix(400))
    }

    private static func value(of tag: String, in text: String) -> String? {
        guard let start = text.range(of: "<\(tag)>"),
              let end = text.range(of: "</\(tag)>", range: start.upperBound..<text.endIndex) else {
            return nil
        }
        return String(text[start.upperBound..<end.lowerBound])
    }
}

/// URLSession's completion handler runs on a background queue.
private final class UploadOutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<R2UploadedObject, R2UploadError>?

    func store(_ value: Result<R2UploadedObject, R2UploadError>) {
        lock.lock()
        defer { lock.unlock() }
        result = value
    }

    func take() -> Result<R2UploadedObject, R2UploadError>? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}
