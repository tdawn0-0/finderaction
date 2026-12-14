import Foundation

// MARK: - Built-in identifier

public enum R2BuiltinID: String, Sendable, Equatable, CaseIterable {
    case upload = "r2-upload"
}

// MARK: - Generated action

/// Generated, never persisted: the upload action appears only while sharing is
/// enabled and completely configured.
public enum R2Actions {
    public static let actionId = "builtin.r2-upload"

    public static func isR2Action(_ actionId: String) -> Bool {
        actionId == Self.actionId
    }

    public static func stripGenerated(from manifest: ActionManifest) -> ActionManifest {
        var result = manifest
        result.actions.removeAll { action in
            action.id == Self.actionId || action.builtinId == R2BuiltinID.upload.rawValue
        }
        return result
    }

    public static func compose(
        baseManifest: ActionManifest,
        configuration: R2Configuration
    ) -> ActionManifest {
        var result = stripGenerated(from: baseManifest)
        guard configuration.isReady else { return result }

        result.actions.append(ActionDefinition(
            id: actionId,
            name: String(localized: "Upload to Cloudflare R2", comment: "Finder menu: upload selected files to R2"),
            subtitle: String(localized: "Copy Share Link", comment: "Finder menu: upload action subtitle"),
            type: .builtin,
            enabled: true,
            sortIndex: 5,
            icon: ActionIcon(sfSymbol: "arrow.up.circle"),
            showWhen: .filesOnly,
            builtinId: R2BuiltinID.upload.rawValue,
            allowedMenuKinds: [.contextualMenuForItems]
        ))
        return result
    }
}

// MARK: - Object keys

public enum R2ObjectKey {
    private static let forbiddenCharacters = CharacterSet(charactersIn: "/\\?%#*:|<>\"\n\r\t")

    /// Builds `prefix/yyyy/MM/dd/<short-id>-<filename>`. The short random ID
    /// avoids overwriting an earlier upload with the same name.
    public static func make(
        fileName: String,
        prefix: String,
        date: Date = Date(),
        uniqueID: String = UUID().uuidString
    ) -> String {
        let identifier = uniqueID
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        let token = identifier.isEmpty ? "object" : String(identifier.prefix(8))
        let safeName = sanitizeFileName(fileName)
        let pieces = [
            normalizedPrefix(prefix),
            datePath(date),
            "\(token)-\(safeName)",
        ].filter { !$0.isEmpty }
        return pieces.joined(separator: "/")
    }

    /// Prefix components are sanitized independently so `/` remains the only
    /// path separator.
    public static func normalizedPrefix(_ rawValue: String) -> String {
        rawValue
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { sanitizeComponent(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    public static func sanitizeFileName(_ rawValue: String) -> String {
        let name = (rawValue as NSString).lastPathComponent
        let sanitized = sanitizeComponent(name)
        return sanitized.isEmpty ? "file" : sanitized
    }

    private static func sanitizeComponent(_ rawValue: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var result = ""
        var previousWasDash = false
        for scalar in trimmed.unicodeScalars {
            let isForbidden = forbiddenCharacters.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
                || scalar == " "
            if isForbidden {
                if !previousWasDash {
                    result.append("-")
                    previousWasDash = true
                }
            } else {
                result.unicodeScalars.append(scalar)
                previousWasDash = scalar == "-"
            }
        }

        let cleaned = result.trimmingCharacters(in: CharacterSet(charactersIn: "-. "))
        return String(cleaned.prefix(160))
    }

    private static func datePath(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d/%02d/%02d",
            components.year ?? 1970,
            components.month ?? 1,
            components.day ?? 1
        )
    }
}

// MARK: - Share links

public enum R2ShareLink {
    /// Appends the key to the configured public base URL. The bucket must be
    /// publicly readable through that domain (R2 custom domain or r2.dev).
    public static func make(baseURL: String, key: String) -> String? {
        guard let base = R2Configuration.normalizedBaseURL(from: baseURL) else { return nil }
        let encodedKey = key
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { encodePathComponent(String($0)) }
            .joined(separator: "/")
        var baseString = base.absoluteString
        while baseString.hasSuffix("/") { baseString.removeLast() }
        return baseString + "/" + encodedKey
    }

    /// RFC 3986 percent-encoding with the unreserved set, matching the S3
    /// canonical URI rules used by the signer.
    public static func encodePathComponent(_ value: String) -> String {
        var result = ""
        for byte in value.utf8 {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
                result.unicodeScalars.append(UnicodeScalar(byte))
            default:
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }
}
