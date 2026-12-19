import Foundation

/// Reads the Gemini API key from the app's Info.plist dictionary (SPEC section 6, CLAUDE.md secrets).
public enum SecretsLoader {
    private static let placeholders: Set<String> = ["YOUR_KEY_HERE", "$(GEMINI_API_KEY)"]

    public static func apiKey(from infoDictionary: [String: Any]) throws -> String {
        guard let raw = infoDictionary["GEMINI_API_KEY"] as? String else { throw GeminiError.missingKey }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty || placeholders.contains(key) { throw GeminiError.missingKey }
        return key
    }
}
