import Testing
import Foundation
@testable import MechViewKit

private func json(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func parts(_ root: [String: Any]) throws -> [[String: Any]] {
    let contents = try #require(root["contents"] as? [[String: Any]])
    return try #require(contents[0]["parts"] as? [[String: Any]])
}

private func genConfig(_ root: [String: Any]) throws -> [String: Any] {
    try #require(root["generationConfig"] as? [String: Any])
}

private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])

private func pass1(_ config: GeminiRunConfig = GeminiRunConfig()) throws -> [String: Any] {
    try json(PromptBuilder.pass1Body(config: config, fileURI: "https://example.test/files/abc", mimeType: "video/mp4"))
}

private func pass2(_ config: GeminiRunConfig = GeminiRunConfig()) throws -> [String: Any] {
    try json(PromptBuilder.pass2Body(config: config, component: "Front Left Brake Pads", visualTargetHint: "inner pad against the rotor", jpeg: jpeg))
}

@Suite struct PromptBuilderTests {
    @Test func pass1PartOrderIsVideoThenText() throws {
        let p = try parts(try pass1())
        #expect(p.count == 2)
        let fileData = try #require(p[0]["fileData"] as? [String: Any])
        #expect(fileData["fileUri"] as? String == "https://example.test/files/abc")
        #expect(fileData["mimeType"] as? String == "video/mp4")
        let meta = try #require(p[0]["videoMetadata"] as? [String: Any])
        #expect(meta["fps"] as? Double == 1.0)
        #expect((p[1]["text"] as? String)?.isEmpty == false)
    }

    @Test func pass1FpsIsConfigurable() throws {
        var c = GeminiRunConfig(); c.fps = 2.5
        let meta = try #require(try parts(try pass1(c))[0]["videoMetadata"] as? [String: Any])
        #expect(meta["fps"] as? Double == 2.5)
    }

    @Test func pass2PartOrderIsTextThenImage() throws {
        #expect(PromptBuilder.pass2TextFirst == true)
        let p = try parts(try pass2())
        #expect(p.count == 2)
        let text = try #require(p[0]["text"] as? String)
        #expect(text.contains("Front Left Brake Pads"))
        #expect(text.contains("inner pad against the rotor"))
        #expect(text.contains("[ymin, xmin, ymax, xmax]"))
        #expect(text.contains("0-1000"))
        #expect(text.contains("found=false"))
        let inline = try #require(p[1]["inlineData"] as? [String: Any])
        #expect(inline["mimeType"] as? String == "image/jpeg")
        #expect(inline["data"] as? String == jpeg.base64EncodedString())
    }

    @Test func fpsOutOfRangeRejected() {
        for bad in [0.0, -1.0, 24.5, .nan, .infinity] {
            var c = GeminiRunConfig(); c.fps = bad
            #expect(throws: GeminiRunConfig.ValidationError.self) { try c.validate() }
            #expect(throws: GeminiRunConfig.ValidationError.self) {
                _ = try PromptBuilder.pass1Body(config: c, fileURI: "u", mimeType: "video/mp4")
            }
        }
        var ok = GeminiRunConfig(); ok.fps = 24
        #expect(throws: Never.self) { try ok.validate() }
    }

    @Test func pass2ConcurrencyMustBePositive() {
        var c = GeminiRunConfig(); c.pass2Concurrency = 0
        #expect(throws: GeminiRunConfig.ValidationError.self) { try c.validate() }
    }

    @Test func modelFamilyDetection() {
        #expect(ModelFamily(modelID: "gemini-4-hydrogen") == .gemini4)
        #expect(ModelFamily(modelID: "models/gemini-4-neon") == .gemini4)
        #expect(ModelFamily(modelID: "gemini-3.5-flash-lite") == .gemini3)
        #expect(ModelFamily(modelID: "gemini-2.5-flash") == .gemini25)
        #expect(ModelFamily(modelID: "something-else") == .unknown)
    }

    @Test func thinkingValidityFollowsModelFamily() throws {
        func cfg(_ model: String, _ t: ThinkingConfig) -> GeminiRunConfig {
            var c = GeminiRunConfig(); c.modelID = model; c.pass1Thinking = t; c.pass2Thinking = .unset
            return c
        }
        // Gemini 4
        for l in [ThinkingLevel.low, .medium, .high, .xhigh] {
            #expect(throws: Never.self) { try cfg("gemini-4-hydrogen", .level(l)).validate() }
        }
        #expect(throws: GeminiRunConfig.ValidationError.self) { try cfg("gemini-4-hydrogen", .budget(1024)).validate() }
        #expect(throws: GeminiRunConfig.ValidationError.self) { try cfg("gemini-4-hydrogen", .level(.minimal)).validate() }
        // Gemini 3.x
        for l in [ThinkingLevel.minimal, .low, .medium, .high] {
            #expect(throws: Never.self) { try cfg("gemini-3.5-flash-lite", .level(l)).validate() }
        }
        #expect(throws: GeminiRunConfig.ValidationError.self) { try cfg("gemini-3.5-flash-lite", .level(.xhigh)).validate() }
        #expect(throws: GeminiRunConfig.ValidationError.self) { try cfg("gemini-3.5-flash-lite", .budget(1024)).validate() }
        // Gemini 2.5
        #expect(throws: Never.self) { try cfg("gemini-2.5-flash", .budget(1024)).validate() }
        for l in [ThinkingLevel.minimal, .low, .medium, .high, .xhigh] {
            #expect(throws: GeminiRunConfig.ValidationError.self) { try cfg("gemini-2.5-flash", .level(l)).validate() }
        }
        // unset always valid; pass 2 is checked too
        for m in ["gemini-4-hydrogen", "gemini-3.5-flash-lite", "gemini-2.5-flash", "other"] {
            #expect(throws: Never.self) { try cfg(m, .unset).validate() }
        }
        var c = GeminiRunConfig(); c.pass2Thinking = .level(.minimal)
        #expect(throws: GeminiRunConfig.ValidationError.self) { try c.validate() }
    }

    @Test func mediaResolutionEncodesEnumString() throws {
        var c = GeminiRunConfig(); c.mediaResolution = .high
        let g = try genConfig(try pass1(c))
        #expect(g["mediaResolution"] as? String == "MEDIA_RESOLUTION_HIGH")
    }

    @Test func thinkingEncodesCorrectField() throws {
        var c = GeminiRunConfig(); c.pass1Thinking = .level(.low)
        let t = try #require(try genConfig(try pass1(c))["thinkingConfig"] as? [String: Any])
        #expect(t["thinkingLevel"] as? String == "low")
        #expect(t["thinkingBudget"] == nil)

        var b = GeminiRunConfig(); b.modelID = "gemini-2.5-flash"; b.pass1Thinking = .budget(2048); b.pass2Thinking = .budget(0)
        let tb = try #require(try genConfig(try pass1(b))["thinkingConfig"] as? [String: Any])
        #expect(tb["thinkingBudget"] as? Int == 2048)
        #expect(tb["thinkingLevel"] == nil)
        let t2 = try #require(try genConfig(try pass2(b))["thinkingConfig"] as? [String: Any])
        #expect(t2["thinkingBudget"] as? Int == 0)

        var u = GeminiRunConfig(); u.pass1Thinking = .unset
        #expect(try genConfig(try pass1(u))["thinkingConfig"] == nil)
    }

    @Test func pass2UsesPass2Thinking() throws {
        let t = try #require(try genConfig(try pass2())["thinkingConfig"] as? [String: Any])
        #expect(t["thinkingLevel"] as? String == "low")
    }

    @Test func temperatureOmittedByDefault() throws {
        #expect(try genConfig(try pass1())["temperature"] == nil)
        #expect(try genConfig(try pass2())["temperature"] == nil)
        var c = GeminiRunConfig(); c.temperature = 0.2
        #expect(try genConfig(try pass1(c))["temperature"] as? Double == 0.2)
    }

    @Test func mediaResolutionOmittedByDefault() throws {
        #expect(try genConfig(try pass1())["mediaResolution"] == nil)
    }

    @Test func toolsOmittedWhenEmpty() throws {
        #expect(try pass1()["tools"] == nil)
        #expect(try pass2()["tools"] == nil)
    }

    @Test func toolsEncodedWhenPresent() throws {
        var c = GeminiRunConfig()
        c.tools = [.object(["googleSearch": .object([:])])]
        let tools = try #require(try pass1(c)["tools"] as? [[String: Any]])
        #expect(tools.count == 1)
        #expect(tools[0]["googleSearch"] is [String: Any])
    }

    @Test func usesResponseJsonSchemaNotResponseSchema() throws {
        for root in [try pass1(), try pass2()] {
            let g = try genConfig(root)
            #expect(g["responseMimeType"] as? String == "application/json")
            #expect(g["responseJsonSchema"] != nil)
            #expect(g["responseSchema"] == nil)
        }
        let s2 = try #require(try genConfig(try pass2())["responseJsonSchema"] as? [String: Any])
        let props = try #require(s2["properties"] as? [String: Any])
        let box = try #require(props["box_2d"] as? [String: Any])
        #expect(box["type"] as? [String] == ["array", "null"])
        let items = try #require(box["items"] as? [String: Any])
        #expect(items["type"] as? String == "integer")
        let required = try #require(s2["required"] as? [String])
        #expect(required.contains("found"))
        #expect((props["found"] as? [String: Any])?["type"] as? String == "boolean")
    }

    @Test func pass1SchemaMatchesSpec() throws {
        let s = try #require(try genConfig(try pass1())["responseJsonSchema"] as? [String: Any])
        let top = try #require(s["properties"] as? [String: Any])
        let findings = try #require(top["findings"] as? [String: Any])
        #expect(findings["type"] as? String == "array")
        let item = try #require(findings["items"] as? [String: Any])
        let props = try #require(item["properties"] as? [String: Any])
        for key in ["id", "component", "severity", "category", "timestamp_seconds", "measured_value",
                    "dtc_codes", "tech_transcript", "customer_summary", "visual_target_hint"] {
            #expect(props[key] != nil, "missing \(key)")
        }
        #expect((props["measured_value"] as? [String: Any])?["type"] as? [String] == ["string", "null"])
        let dtc = try #require(props["dtc_codes"] as? [String: Any])
        #expect(dtc["type"] as? String == "array")
        #expect((dtc["items"] as? [String: Any])?["type"] as? String == "string")
        #expect((props["severity"] as? [String: Any])?["enum"] as? [String] == ["red", "yellow", "green"])
        #expect((props["category"] as? [String: Any])?["enum"] as? [String] == ["safety", "reliability", "maintenance"])
        #expect((props["timestamp_seconds"] as? [String: Any])?["type"] as? String == "number")
        let required = try #require(item["required"] as? [String])
        #expect(required.contains("measured_value"))
        #expect(required.contains("severity"))
    }

    @Test func pass1AsksForTheMileageOnlyIfSpoken() throws {
        let s = try #require(try genConfig(try pass1())["responseJsonSchema"] as? [String: Any])
        let top = try #require(s["properties"] as? [String: Any])
        #expect((top["odometer"] as? [String: Any])?["type"] as? [String] == ["string", "null"])
        #expect((s["required"] as? [String])?.contains("odometer") == true)
        let prompt = PromptBuilder.pass1TaskPrompt
        #expect(prompt.contains("only if the mechanic says it aloud"))
        #expect((top["odometer_shown"] as? [String: Any])?["type"] as? [String] == ["string", "null"])
        #expect((top["odometer_timestamp_seconds"] as? [String: Any])?["type"] as? [String] == ["number", "null"])
        let required = s["required"] as? [String] ?? []
        #expect(required.contains("odometer_shown") && required.contains("odometer_timestamp_seconds"))
        #expect(prompt.contains("never a trip meter"))
    }

    @Test func systemInstructionIsSentAndContainsRules() throws {
        let si = try #require(try pass1()["systemInstruction"] as? [String: Any])
        let text = try #require((si["parts"] as? [[String: Any]])?[0]["text"] as? String)
        #expect(text.contains("3 mm or less"))
        #expect(text.contains("resting (engine-off)"))
        #expect(text == DefaultSystemInstruction.text)
        #expect(text.hasPrefix("You are a scribe for an independent auto mechanic."))
        #expect(text.hasSuffix("return `{\"findings\": []}`."))
    }

    @Test func defaultInstructionStatesTheCosmeticVersusBodyRustRule() throws {
        let text = DefaultSystemInstruction.text
        for phrase in [
            "defaults for when the mechanic gives no judgment of their own",
            "an explicit judgment by the mechanic still wins (precedence rule 1)",
            "applies only to the three threshold items above, not to these",
            "Rust on painted body panels (body panels only) is yellow",
            "leak or perforation",
            "rust on brakes, brake lines, frame or subframe, suspension or exhaust is not covered here and follows the normal rules",
            "light surface scratches",
            "rust or wear on a badge, logo or emblem",
            "road tar or glue",
            "as the mechanic describes it, goes through the paint to bare metal or shows rust is yellow",
            "exception to the green-findings rule below",
            "is still reported, as green, even though they did not call it fine",
            "Category stays `maintenance`",
        ] {
            #expect(text.contains(phrase), "missing: \(phrase)")
        }
        // The explicit-judgment precedence and the more-severe-of rule are unchanged.
        #expect(text.contains("use the MORE severe of the two"))
    }

    /// Task 17 B2: a spoken measurement in the green range ("front tread is 8/32") is reported without
    /// the words "good" or "fine"; the closing paragraph must not contradict the threshold rules.
    @Test func greenFindingsRuleCoversSpokenGreenMeasurementsAndCosmeticItems() throws {
        let text = DefaultSystemInstruction.text
        for phrase in [
            "Include green findings only when the mechanic explicitly says an item is good or fine, speaks a measurement for brake pads, tire tread or resting (engine-off) battery voltage that lands in the green range, or narrates a cosmetic item (the exception above).",
            "If the video contains no inspection findings, return `{\"findings\": []}`.",
        ] {
            #expect(text.contains(phrase), "missing: \(phrase)")
        }
        #expect(!text.contains("only when the mechanic explicitly mentions the item as good or fine"))
        #expect(text.hasSuffix("return `{\"findings\": []}`."))
    }

    @Test func specSection8QuotesTheDefaultInstructionVerbatim() throws {
        // Tests/MechViewKitTests/<file> -> repo root is four levels up.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let spec = try String(contentsOf: root.appendingPathComponent("docs/SPEC.md"), encoding: .utf8)
        let quoted = DefaultSystemInstruction.text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? ">" : "> \($0)" }
            .joined(separator: "\n")
        #expect(spec.contains(quoted))
    }

    @Test func customSystemInstructionIsUsed() throws {
        var c = GeminiRunConfig(); c.systemInstruction = "custom rules"
        let si = try #require(try pass1(c)["systemInstruction"] as? [String: Any])
        #expect((si["parts"] as? [[String: Any]])?[0]["text"] as? String == "custom rules")
    }

    @Test func configRoundTripsThroughCodable() throws {
        var c = GeminiRunConfig()
        c.temperature = 0.5; c.mediaResolution = .low; c.pass1Thinking = .budget(10)
        c.tools = [.object(["googleSearch": .object([:])])]
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(GeminiRunConfig.self, from: data) == c)
    }

    @Test func jsonValueRoundTrips() throws {
        let v: JSONValue = .object(["a": .array([.null, .bool(true), .number(1.5), .string("x")])])
        let data = try JSONEncoder().encode(v)
        #expect(try JSONDecoder().decode(JSONValue.self, from: data) == v)
    }
}
