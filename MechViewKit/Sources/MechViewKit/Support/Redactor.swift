import Foundation

/// Masks credentials before anything is logged.
public enum Redactor {
    public static let mask = "***"
    private static let secretHeaders: Set<String> = ["x-goog-api-key", "authorization", "proxy-authorization"]
    private static let secretQueryNames: Set<String> = ["key", "api_key", "api-key", "apikey"]

    /// Masks secret header values (name match is case-insensitive); names are kept as given.
    public static func redact(headers: [String: String]) -> [String: String] {
        headers.reduce(into: [:]) { result, pair in
            result[pair.key] = secretHeaders.contains(pair.key.lowercased()) ? mask : pair.value
        }
    }

    /// Masks the value of any `key=` or `api_key=` query item (name matched case-insensitively); everything else is left as is.
    public static func redact(url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              items.contains(where: { secretQueryNames.contains($0.name.lowercased()) }) else { return url }
        components.queryItems = items.map {
            secretQueryNames.contains($0.name.lowercased()) ? URLQueryItem(name: $0.name, value: mask) : $0
        }
        return components.url ?? url
    }

    /// Masks API keys in free text such as an HTTP error body: `key=` and `api_key=` values, Google API key
    /// literals (`AIza...`), `x-goog-api-key` values and bearer tokens.
    public static func redact(text: String) -> String {
        var result = text
        for (pattern, template) in textPatterns {
            result = result.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return result
    }

    /// `redact(text:)`, plus every occurrence of the given secrets themselves (the loaded API key),
    /// whatever shape they have. Empty and whitespace-only secrets are ignored.
    public static func redact(text: String, secrets: [String]) -> String {
        var result = text
        for secret in secrets.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !secret.isEmpty {
            result = result.replacingOccurrences(of: secret, with: mask)
        }
        return redact(text: result)
    }

    private static let textPatterns: [(String, String)] = [
        ("(?i)(x-goog-api-key\"?\\s*[:=]\\s*\"?)[^\"\\s,}&]+", "$1\(mask)"),
        ("(?i)\\b(key=)[^&\\s\"']+", "$1\(mask)"),
        ("(?i)(api[_-]?key\"?\\s*[=:]\\s*\"?)[^&\\s\"',}]+", "$1\(mask)"),
        ("(?i)(bearer\\s+)[A-Za-z0-9._~+/=-]+", "$1\(mask)"),
        ("AIza[0-9A-Za-z_-]{10,}", mask),
    ]
}
