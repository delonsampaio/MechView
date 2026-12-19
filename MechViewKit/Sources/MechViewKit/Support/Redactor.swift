import Foundation

/// Masks credentials before anything is logged.
public enum Redactor {
    public static let mask = "***"
    private static let secretHeaders: Set<String> = ["x-goog-api-key", "authorization", "proxy-authorization"]

    /// Masks secret header values (name match is case-insensitive); names are kept as given.
    public static func redact(headers: [String: String]) -> [String: String] {
        headers.reduce(into: [:]) { result, pair in
            result[pair.key] = secretHeaders.contains(pair.key.lowercased()) ? mask : pair.value
        }
    }

    /// Masks the value of any `key=` query item; everything else is left as is.
    public static func redact(url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              items.contains(where: { $0.name == "key" }) else { return url }
        components.queryItems = items.map { $0.name == "key" ? URLQueryItem(name: "key", value: mask) : $0 }
        return components.url ?? url
    }
}
