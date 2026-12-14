import Foundation

/// User-provided Cloudflare R2 credentials and link settings. The S3 API is
/// used for uploads; the public custom domain is only used to build share links.
public struct R2Configuration: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var accountID: String
    public var accessKeyID: String
    public var secretAccessKey: String
    public var bucket: String
    /// Public bucket URL, e.g. `https://files.example.com`. `r2.dev` URLs work too.
    public var publicBaseURL: String
    /// Optional slash-separated prefix placed before the date path.
    public var keyPrefix: String

    public init(
        isEnabled: Bool = false,
        accountID: String = "",
        accessKeyID: String = "",
        secretAccessKey: String = "",
        bucket: String = "",
        publicBaseURL: String = "",
        keyPrefix: String = "shared"
    ) {
        self.isEnabled = isEnabled
        self.accountID = accountID
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        self.bucket = bucket
        self.publicBaseURL = publicBaseURL
        self.keyPrefix = keyPrefix
    }

    public static let empty = R2Configuration()

    private enum CodingKeys: String, CodingKey {
        case isEnabled, accountID, accessKeyID, secretAccessKey, bucket, publicBaseURL, keyPrefix
    }

    /// Tolerant decoding keeps a future field addition from discarding the
    /// stored credentials.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        accountID = try container.decodeIfPresent(String.self, forKey: .accountID) ?? ""
        accessKeyID = try container.decodeIfPresent(String.self, forKey: .accessKeyID) ?? ""
        secretAccessKey = try container.decodeIfPresent(String.self, forKey: .secretAccessKey) ?? ""
        bucket = try container.decodeIfPresent(String.self, forKey: .bucket) ?? ""
        publicBaseURL = try container.decodeIfPresent(String.self, forKey: .publicBaseURL) ?? ""
        keyPrefix = try container.decodeIfPresent(String.self, forKey: .keyPrefix) ?? "shared"
    }

    public var isReady: Bool {
        isEnabled && validationError == nil
    }

    /// Validation only applies to an enabled setup: a user may keep a draft
    /// configuration with empty fields while the Finder action stays hidden.
    public var validationError: String? {
        guard isEnabled else { return nil }
        if normalizedAccountID.isEmpty { return "Enter a Cloudflare account ID." }
        if normalizedAccountID.contains("/") { return "Enter an account ID without a path." }
        if normalizedAccessKeyID.isEmpty { return "Enter an R2 access key ID." }
        if secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter an R2 secret access key."
        }
        if normalizedBucket.isEmpty { return "Enter an R2 bucket name." }
        if normalizedBucket.contains("/") { return "Enter a bucket name without a path." }
        if publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a public custom domain, such as https://files.example.com."
        }
        if normalizedBaseURL == nil {
            return "Enter a valid custom domain URL, such as https://files.example.com."
        }
        return nil
    }

    public var normalizedAccountID: String {
        accountID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var normalizedAccessKeyID: String {
        accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var normalizedBucket: String {
        bucket.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var normalizedSecretAccessKey: String {
        secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Accepts a bare host and assumes HTTPS. Query/fragment are discarded
    /// because they cannot participate in an object key.
    public var normalizedBaseURL: URL? {
        Self.normalizedBaseURL(from: publicBaseURL)
    }

    public static func normalizedBaseURL(from rawValue: String) -> URL? {
        var text = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil else {
            return nil
        }
        components.scheme = scheme
        components.query = nil
        components.fragment = nil
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        return components.url
    }

    /// Trims fields and stores the custom domain with its scheme so the
    /// Settings text field and copied links stay canonical.
    public func normalized() -> R2Configuration {
        var result = self
        result.accountID = normalizedAccountID
        result.accessKeyID = normalizedAccessKeyID
        result.secretAccessKey = normalizedSecretAccessKey
        result.bucket = normalizedBucket
        result.publicBaseURL = normalizedBaseURL?.absoluteString ?? publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        result.keyPrefix = R2ObjectKey.normalizedPrefix(keyPrefix)
        return result
    }
}

/// Persists credentials in Application Support next to the manifest, readable
/// by the Host and Settings helper. The file is owner-only.
public struct R2ConfigurationStore: Sendable {
    public static let fileName = "r2.json"
    public let fileURL: URL

    public init(directory: URL) {
        self.fileURL = directory.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> R2Configuration? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(R2Configuration.self, from: data)
    }

    public func save(_ configuration: R2Configuration) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(configuration)
        try data.write(to: fileURL, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    public func remove() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }
}
