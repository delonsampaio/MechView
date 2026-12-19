import Foundation

/// Bridges a vPIC model name to NHTSA's recall-catalog model names. Only exact (case-insensitive) or
/// alphanumeric-only equality is auto-picked; prefix look-alikes ("Mustang" vs "Mustang Mach-E",
/// "CX-3" vs "CX-30") are only ever offered as candidates for the user to choose.
public enum ModelMatcher {
    public enum Match: Equatable, Sendable {
        case exact(String)
        case candidates([String])
        case none
    }

    public static func match(_ vPICModel: String, in catalog: [String]) -> Match {
        let model = vPICModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelKey = alphanumericKey(model)
        guard !modelKey.isEmpty else { return .none }

        // Trim, drop entries with nothing alphanumeric in them, de-duplicate ignoring case keeping the first spelling.
        var entries: [String] = []
        var seen = Set<String>()
        for raw in catalog {
            let entry = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !alphanumericKey(entry).isEmpty, seen.insert(entry.lowercased()).inserted else { continue }
            entries.append(entry)
        }

        if let exact = entries.first(where: { $0.caseInsensitiveCompare(model) == .orderedSame }) {
            return .exact(exact)
        }

        let sameKey = entries.filter { alphanumericKey($0) == modelKey }
        if sameKey.count == 1 { return .exact(sameKey[0]) }
        if sameKey.count > 1 { return .candidates(sameKey.sorted()) }

        let candidates = entries.filter {
            let key = alphanumericKey($0)
            return key.hasPrefix(modelKey) || modelKey.hasPrefix(key)
        }
        return candidates.isEmpty ? .none : .candidates(candidates.sorted())
    }

    /// Lowercased ASCII letters and digits only: "F-150" and "f150" share the key "f150".
    static func alphanumericKey(_ text: String) -> String {
        String(text.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }
}
