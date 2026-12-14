import Foundation
import CryptoKit

/// A signed S3 PutObject request ready for `URLSession`.
public struct R2SignedPut: Sendable, Equatable {
    public let url: URL
    public let headers: [String: String]

    public init(url: URL, headers: [String: String]) {
        self.url = url
        self.headers = headers
    }
}

/// AWS Signature Version 4 for the Cloudflare R2 S3 API. R2 uses region
/// `auto` and path-style bucket URLs (`/<bucket>/<key>`).
public enum R2Signer {
    public static let region = "auto"
    public static let service = "s3"

    public static func signedPutRequest(
        configuration: R2Configuration,
        key: String,
        payloadHash: String,
        contentType: String,
        date: Date = Date()
    ) -> R2SignedPut? {
        let accountID = configuration.normalizedAccountID
        let bucket = configuration.normalizedBucket
        let accessKey = configuration.normalizedAccessKeyID
        let secretKey = configuration.normalizedSecretAccessKey
        guard !accountID.isEmpty, !bucket.isEmpty, !accessKey.isEmpty, !secretKey.isEmpty else {
            return nil
        }

        let host = "\(accountID).r2.cloudflarestorage.com"
        let encodedBucket = R2ShareLink.encodePathComponent(bucket)
        let encodedKey = key
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { R2ShareLink.encodePathComponent(String($0)) }
            .joined(separator: "/")
        let canonicalURI = "/\(encodedBucket)/\(encodedKey)"
        guard let url = URL(string: "https://\(host)\(canonicalURI)") else { return nil }

        let mime = sanitizedHeaderValue(contentType, fallback: "application/octet-stream")
        let (amzDate, dateStamp) = timestamp(for: date)
        let signedHeaders = "content-type;host;x-amz-content-sha256;x-amz-date"
        let canonicalHeaders = """
        content-type:\(mime)
        host:\(host)
        x-amz-content-sha256:\(payloadHash)
        x-amz-date:\(amzDate)

        """
        let canonicalRequest = [
            "PUT",
            canonicalURI,
            "",
            canonicalHeaders,
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")

        let scope = "\(dateStamp)/\(region)/\(service)/aws4_request"
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            scope,
            sha256Hex(Data(canonicalRequest.utf8)),
        ].joined(separator: "\n")

        let signingKey = signatureKey(
            secretKey: secretKey,
            dateStamp: dateStamp,
            region: region,
            service: service
        )
        let signature = hmacHex(key: signingKey, string: stringToSign)
        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), "
            + "SignedHeaders=\(signedHeaders), Signature=\(signature)"

        return R2SignedPut(url: url, headers: [
            "Authorization": authorization,
            "Content-Type": mime,
            "x-amz-content-sha256": payloadHash,
            "x-amz-date": amzDate,
        ])
    }

    /// Streams the file through SHA-256 so large uploads do not need to be
    /// loaded into memory before signing.
    public static func payloadHash(forFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }

    public static func sha256Hex(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    public static func hmacHex(key: Data, string: String) -> String {
        hex(HMAC<SHA256>.authenticationCode(for: Data(string.utf8), using: SymmetricKey(data: key)))
    }

    public static func timestamp(for date: Date) -> (amzDate: String, dateStamp: String) {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = formatter.string(from: date)
        formatter.dateFormat = "yyyyMMdd"
        return (amzDate, formatter.string(from: date))
    }

    private static func signatureKey(
        secretKey: String,
        dateStamp: String,
        region: String,
        service: String
    ) -> Data {
        let initial = Data(("AWS4" + secretKey).utf8)
        let dateKey = hmac(key: initial, string: dateStamp)
        let regionKey = hmac(key: dateKey, string: region)
        let serviceKey = hmac(key: regionKey, string: service)
        return hmac(key: serviceKey, string: "aws4_request")
    }

    private static func hmac(key: Data, string: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(string.utf8), using: SymmetricKey(data: key)))
    }

    private static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func sanitizedHeaderValue(_ value: String, fallback: String) -> String {
        let cleaned = value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? fallback : cleaned
    }
}
