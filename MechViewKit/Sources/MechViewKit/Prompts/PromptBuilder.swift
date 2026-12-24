import Foundation

/// Builds `generateContent` request bodies (camelCase REST JSON) for Pass 1 and Pass 2.
public enum PromptBuilder {
    /// Pass 2 part order: `true` puts the text part before the image (owner's convention,
    /// SPEC section 6.4). Flip this one constant to compare the other order.
    public static let pass2TextFirst = true

    public static let pass1TaskPrompt = """
    Watch the whole video and listen to the mechanic. Return one finding for each component or issue \
    the mechanic discusses, following the system instruction and the required JSON schema. \
    Return {"findings": []} if there are no inspection findings. Also return `odometer`: the vehicle's \
    mileage only if the mechanic says it aloud, as digits with the unit they said; otherwise null. Never \
    read it from the picture or estimate it. Separately, and only for these two fields, look at the \
    dashboard: if the total odometer is readable, return `odometer_shown` (the digits and unit exactly as \
    displayed, never a trip meter) and `odometer_timestamp_seconds` (the clearest moment it is readable). \
    If it is not clearly readable, return null for both.
    """

    public static func pass2TaskPrompt(component: String, visualTargetHint: String) -> String {
        """
        This image is a still frame from an auto inspection video.
        Component: \(component)
        Visual target: \(visualTargetHint)
        Locate that part in the image. Return JSON with found, box_2d and label. \
        Return box_2d as [ymin, xmin, ymax, xmax] integers normalized 0-1000. \
        If the part is not visible in this frame, return found=false with box_2d null.
        """
    }

    // MARK: Schemas (SPEC section 7)

    static let pass1Schema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "findings": .object([
                "type": .string("array"),
                "items": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                        "component": .object(["type": .string("string")]),
                        "severity": .object([
                            "type": .string("string"),
                            "enum": .array([.string("red"), .string("yellow"), .string("green")]),
                        ]),
                        "category": .object([
                            "type": .string("string"),
                            "enum": .array([.string("safety"), .string("reliability"), .string("maintenance")]),
                        ]),
                        "timestamp_seconds": .object(["type": .string("number")]),
                        "measured_value": .object(["type": .array([.string("string"), .string("null")])]),
                        "dtc_codes": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("string")]),
                        ]),
                        "tech_transcript": .object(["type": .string("string")]),
                        "customer_summary": .object(["type": .string("string")]),
                        "visual_target_hint": .object(["type": .string("string")]),
                    ]),
                    "required": .array([
                        "id", "component", "severity", "category", "timestamp_seconds", "measured_value",
                        "dtc_codes", "tech_transcript", "customer_summary", "visual_target_hint",
                    ].map(JSONValue.string)),
                ]),
            ]),
            "odometer": .object(["type": .array([.string("string"), .string("null")])]),
            "odometer_shown": .object(["type": .array([.string("string"), .string("null")])]),
            "odometer_timestamp_seconds": .object(["type": .array([.string("number"), .string("null")])]),
        ]),
        "required": .array(["findings", "odometer", "odometer_shown", "odometer_timestamp_seconds"]
            .map(JSONValue.string)),
    ])

    static let pass2Schema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "found": .object(["type": .string("boolean")]),
            "box_2d": .object([
                "type": .array([.string("array"), .string("null")]),
                "items": .object(["type": .string("integer")]),
            ]),
            "label": .object(["type": .string("string")]),
        ]),
        "required": .array([.string("found"), .string("box_2d")]),
    ])

    // MARK: Bodies

    public static func pass1Body(config: GeminiRunConfig, fileURI: String, mimeType: String) throws -> Data {
        try config.validate()
        let videoPart: JSONValue = .object([
            "fileData": .object(["fileUri": .string(fileURI), "mimeType": .string(mimeType)]),
            "videoMetadata": .object(["fps": .number(config.fps)]),
        ])
        let textPart: JSONValue = .object(["text": .string(pass1TaskPrompt)])
        return try encode(
            config: config, parts: [videoPart, textPart],
            thinking: config.pass1Thinking, schema: pass1Schema, includeSystemInstruction: true)
    }

    public static func pass2Body(config: GeminiRunConfig, component: String, visualTargetHint: String, jpeg: Data) throws -> Data {
        try config.validate()
        let textPart: JSONValue = .object(["text": .string(pass2TaskPrompt(component: component, visualTargetHint: visualTargetHint))])
        let imagePart: JSONValue = .object([
            "inlineData": .object(["mimeType": .string("image/jpeg"), "data": .string(jpeg.base64EncodedString())]),
        ])
        return try encode(
            config: config, parts: pass2TextFirst ? [textPart, imagePart] : [imagePart, textPart],
            thinking: config.pass2Thinking, schema: pass2Schema, includeSystemInstruction: false)
    }

    private static func encode(
        config: GeminiRunConfig, parts: [JSONValue], thinking: ThinkingConfig,
        schema: JSONValue, includeSystemInstruction: Bool
    ) throws -> Data {
        var generation: [String: JSONValue] = [
            "responseMimeType": .string("application/json"),
            "responseJsonSchema": schema,
        ]
        switch thinking {
        case .level(let l): generation["thinkingConfig"] = .object(["thinkingLevel": .string(l.rawValue)])
        case .budget(let b): generation["thinkingConfig"] = .object(["thinkingBudget": .number(Double(b))])
        case .unset: break
        }
        if let t = config.temperature { generation["temperature"] = .number(t) }
        if let r = config.mediaResolution { generation["mediaResolution"] = .string(r.rawValue) }

        var root: [String: JSONValue] = [
            "contents": .array([.object(["role": .string("user"), "parts": .array(parts)])]),
            "generationConfig": .object(generation),
        ]
        if includeSystemInstruction, !config.systemInstruction.isEmpty {
            root["systemInstruction"] = .object(["parts": .array([.object(["text": .string(config.systemInstruction)])])])
        }
        if !config.tools.isEmpty { root["tools"] = .array(config.tools) }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(JSONValue.object(root))
    }
}
