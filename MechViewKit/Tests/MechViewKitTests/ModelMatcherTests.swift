import Testing
@testable import MechViewKit

private func plan(_ model: String, _ catalog: [String]) -> ModelMatcher.Plan {
    ModelMatcher.plan(for: model, in: catalog)
}

@Test func caseInsensitiveEqualNameIsNotTriedAgain() {
    // NHTSA is case-insensitive, so "X3" was already asked for as "x3".
    #expect(plan("x3", ["128I", "X3", "X5"]) == ModelMatcher.Plan())
    #expect(plan("  328i  ", ["328I"]) == ModelMatcher.Plan())
}

@Test func alphanumericEqualityIsASameName() {
    #expect(plan("F-150", ["F150", "RANGER"]) == .init(sameName: ["F150"]))
    #expect(plan("F150", ["F-150", "RANGER"]) == .init(sameName: ["F-150"]))
    #expect(plan("Mach-E", ["MACH E"]) == .init(sameName: ["MACH E"]))
    // Several fold-equal spellings are all tried, in catalog order; a case-equal one is skipped.
    #expect(plan("F-150", ["F 150", "f-150", "F150"]) == .init(sameName: ["F 150", "F150"]))
}

@Test func emptyModelHasNothingToTry() {
    #expect(plan("", ["X3"]) == ModelMatcher.Plan())
    #expect(plan("   ", ["X3"]) == ModelMatcher.Plan())
    #expect(plan("-", ["X3"]) == ModelMatcher.Plan())
}

@Test func mustangMachEIsOnlyALookAlike() {
    #expect(plan("Mustang", ["MUSTANG MACH-E", "F-150"]) == .init(lookAlikes: ["MUSTANG MACH-E"]))
    #expect(plan("Mustang Mach-E", ["MUSTANG"]) == .init(lookAlikes: ["MUSTANG"]))
}

@Test func cx3AndCx30AreOnlyLookAlikes() {
    #expect(plan("CX-3", ["CX-30", "MAZDA3"]) == .init(lookAlikes: ["CX-30"]))
    #expect(plan("CX-30", ["CX-3", "MAZDA3"]) == .init(lookAlikes: ["CX-3"]))
}

@Test func lookAlikesAreDeduplicatedAndMostSimilarFirst() {
    let catalog = ["328I XDRIVE", "328I GRAN TURISMO", "328I XDRIVE", "128I", "328I GRAN TURISMO", "328I"]
    #expect(plan("328", catalog) == .init(lookAlikes: ["328I", "328I XDRIVE", "328I GRAN TURISMO"]))
}

@Test func realTeslaCatalogGivesFourModelYLookAlikes() {
    let catalog = [
        "MODEL 3", "MODEL 3", "MODEL Y (All Variants)", "MODEL S (ALL VARIANTS)", "MODEL X (ALL VARIANTS)",
        "MODEL S (ALL VARIANTS) LATER RELEASE", "MODEL X (ALL VARIANTS) LATER RELEASE",
        "MODEL Y (ALL VARIANTS) LATER RELEASE", "MODEL Y RWD EARLY RELEASE", "MODEL Y RWD LATER RELEASE",
    ]
    #expect(plan("Model Y", catalog) == .init(lookAlikes: [
        "MODEL Y (All Variants)", "MODEL Y RWD EARLY RELEASE", "MODEL Y RWD LATER RELEASE",
        "MODEL Y (ALL VARIANTS) LATER RELEASE",
    ]))
}

@Test func nothingWhenNothingMatches() {
    #expect(plan("X3", ["128I", "135I", "328I"]) == ModelMatcher.Plan())
    #expect(plan("X3", []) == ModelMatcher.Plan())
}

@Test func emptyCatalogEntriesAreIgnored() {
    // An empty entry would otherwise be a prefix of everything.
    #expect(plan("X3", ["", "  ", "-", "128I"]) == ModelMatcher.Plan())
}

@Test func catalogIsDeduplicatedIgnoringCaseKeepingFirstSpelling() {
    #expect(plan("128", ["128i", "128I", "128I COUPE", "128i coupe"]) == .init(lookAlikes: ["128i", "128I COUPE"]))
    #expect(plan("128 I", ["128i", "128I"]) == .init(sameName: ["128i"]))
    #expect(plan("1", ["128I", "128i", "135I"]) == .init(lookAlikes: ["128I", "135I"]))
}
