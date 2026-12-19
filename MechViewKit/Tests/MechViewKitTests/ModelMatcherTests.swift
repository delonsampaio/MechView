import Testing
@testable import MechViewKit

@Test func exactIgnoringCase() {
    #expect(ModelMatcher.match("x3", in: ["128I", "X3", "X5"]) == .exact("X3"))
    #expect(ModelMatcher.match("  328i  ", in: ["328I", "328I XDRIVE"]) == .exact("328I"))
}

@Test func alphanumericEqualityBridgesF150() {
    #expect(ModelMatcher.match("F-150", in: ["F150", "RANGER"]) == .exact("F150"))
    #expect(ModelMatcher.match("F150", in: ["F-150", "RANGER"]) == .exact("F-150"))
    #expect(ModelMatcher.match("Mach-E", in: ["MACH E"]) == .exact("MACH E"))
}

@Test func emptyModelIsNone() {
    #expect(ModelMatcher.match("", in: ["X3"]) == .none)
    #expect(ModelMatcher.match("   ", in: ["X3"]) == .none)
    #expect(ModelMatcher.match("-", in: ["X3"]) == .none)
}

@Test func mustangDoesNotAutoPickMachE() {
    #expect(ModelMatcher.match("Mustang", in: ["MUSTANG MACH-E", "F-150"]) == .candidates(["MUSTANG MACH-E"]))
    #expect(ModelMatcher.match("Mustang Mach-E", in: ["MUSTANG"]) == .candidates(["MUSTANG"]))
}

@Test func cx3DoesNotAutoPickCx30() {
    #expect(ModelMatcher.match("CX-3", in: ["CX-30", "MAZDA3"]) == .candidates(["CX-30"]))
    #expect(ModelMatcher.match("CX-30", in: ["CX-3", "MAZDA3"]) == .candidates(["CX-3"]))
}

@Test func candidatesAreSortedAndDeduplicated() {
    let catalog = ["328I XDRIVE", "328I GRAN TURISMO", "328I XDRIVE", "128I", "328I GRAN TURISMO"]
    #expect(ModelMatcher.match("328", in: catalog) == .candidates(["328I GRAN TURISMO", "328I XDRIVE"]))
    // Duplicated exact entries (the real catalog repeats 128I) still auto-pick.
    #expect(ModelMatcher.match("128i", in: ["128I", "128I", "135I"]) == .exact("128I"))
}

@Test func noneWhenNothingMatches() {
    #expect(ModelMatcher.match("X3", in: ["128I", "135I", "328I"]) == .none)
    #expect(ModelMatcher.match("X3", in: []) == .none)
}

@Test func emptyCatalogEntriesAreIgnored() {
    // An empty entry would otherwise be a prefix of everything.
    #expect(ModelMatcher.match("X3", in: ["", "  ", "-", "128I"]) == .none)
    #expect(ModelMatcher.match("X3", in: ["", "X3"]) == .exact("X3"))
}

@Test func catalogIsDeduplicatedIgnoringCaseKeepingFirstSpelling() {
    #expect(ModelMatcher.match("128", in: ["128i", "128I", "128I COUPE", "128i coupe"]) == .candidates(["128I COUPE", "128i"]))
    #expect(ModelMatcher.match("128 I", in: ["128i", "128I"]) == .exact("128i"))
    #expect(ModelMatcher.match("1", in: ["128I", "128i", "135I"]) == .candidates(["128I", "135I"]))
}
