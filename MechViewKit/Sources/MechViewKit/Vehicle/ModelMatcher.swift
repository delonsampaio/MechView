import Foundation

/// Picks which of NHTSA's recall-catalog model names are worth asking `recallsByVehicle` about after the plain
/// vPIC name came back empty.
///
/// The catalog is NOT a reliable list of names `recallsByVehicle` accepts (a 2023 Tesla "Model Y" catalog
/// offered four look-alike names that all returned nothing, while "Model Y" itself had 17 recalls), so
/// nothing here is ever trusted on its own: every name it returns is still probed, and look-alikes are only
/// ever offered to the user, never auto-picked.
public enum ModelMatcher {
    public struct Plan: Equatable, Sendable {
        /// Catalog names equal to the vPIC name after alphanumeric folding ("F150" for "F-150") but spelled
        /// differently from it (case-insensitive equality is left out: that request was already sent).
        /// Tried automatically, in catalog order.
        public var sameName: [String]
        /// Prefix look-alikes in either direction ("Mustang" vs "Mustang Mach-E", "CX-3" vs "CX-30"), most
        /// similar first (smallest difference in folded length, then alphabetical). Probed, then offered
        /// only if they have recalls.
        public var lookAlikes: [String]

        public init(sameName: [String] = [], lookAlikes: [String] = []) {
            self.sameName = sameName
            self.lookAlikes = lookAlikes
        }
    }

    public static func plan(for vPICModel: String, in catalog: [String]) -> Plan {
        let model = vPICModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelKey = alphanumericKey(model)
        guard !modelKey.isEmpty else { return Plan() }

        // Trim, drop entries with nothing alphanumeric in them, de-duplicate ignoring case keeping the first spelling.
        var entries: [String] = []
        var seen = Set<String>()
        for raw in catalog {
            let entry = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !alphanumericKey(entry).isEmpty, seen.insert(entry.lowercased()).inserted else { continue }
            entries.append(entry)
        }

        let sameName = entries.filter {
            alphanumericKey($0) == modelKey && $0.caseInsensitiveCompare(model) != .orderedSame
        }
        var scored: [(name: String, distance: Int)] = []
        for entry in entries {
            let key = alphanumericKey(entry)
            guard key != modelKey, key.hasPrefix(modelKey) || modelKey.hasPrefix(key) else { continue }
            scored.append((entry, abs(key.count - modelKey.count)))
        }
        scored.sort { lhs, rhs in
            lhs.distance != rhs.distance ? lhs.distance < rhs.distance : lhs.name < rhs.name
        }
        let lookAlikes = scored.map(\.name)
        return Plan(sameName: sameName, lookAlikes: lookAlikes)
    }

    /// Lowercased ASCII letters and digits only: "F-150" and "f150" share the key "f150".
    static func alphanumericKey(_ text: String) -> String {
        String(text.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }
}
