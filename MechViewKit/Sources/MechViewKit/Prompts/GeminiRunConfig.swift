import Foundation

public enum ThinkingLevel: String, Codable, Sendable {
    case minimal, low, medium, high, xhigh
}

public enum MediaResolution: String, Codable, Sendable {
    case low = "MEDIA_RESOLUTION_LOW"
    case medium = "MEDIA_RESOLUTION_MEDIUM"
    case high = "MEDIA_RESOLUTION_HIGH"
}

/// Which thinking-control rules apply, derived from the model ID.
public enum ModelFamily: Sendable {
    case gemini4, gemini3, gemini25, unknown

    public init(modelID: String) {
        let id = modelID.lowercased()
        if id.contains("gemini-4") { self = .gemini4 }
        else if id.contains("gemini-3") { self = .gemini3 }
        else if id.contains("gemini-2.5") { self = .gemini25 }
        else { self = .unknown }
    }
}

/// Either a thinking level or a token budget, never both (SPEC section 6.2).
public enum ThinkingConfig: Codable, Sendable, Equatable {
    case level(ThinkingLevel)
    case budget(Int)
    case unset
}

/// Everything the Playground can change about a Gemini run (SPEC section 6.2).
public struct GeminiRunConfig: Codable, Sendable, Equatable {
    public var modelID: String
    public var fps: Double
    public var pass1Thinking: ThinkingConfig
    public var pass2Thinking: ThinkingConfig
    public var temperature: Double?
    public var mediaResolution: MediaResolution?
    public var pass2Concurrency: Int
    public var systemInstruction: String
    /// M4 hook: optional tools (for example File Search). Empty means the key is omitted.
    public var tools: [JSONValue]

    public init(
        modelID: String = "gemini-4-hydrogen",
        fps: Double = 1.0,
        pass1Thinking: ThinkingConfig = .level(.medium),
        pass2Thinking: ThinkingConfig = .level(.low),
        temperature: Double? = nil,
        mediaResolution: MediaResolution? = nil,
        pass2Concurrency: Int = 2,
        systemInstruction: String = DefaultSystemInstruction.text,
        tools: [JSONValue] = []
    ) {
        self.modelID = modelID
        self.fps = fps
        self.pass1Thinking = pass1Thinking
        self.pass2Thinking = pass2Thinking
        self.temperature = temperature
        self.mediaResolution = mediaResolution
        self.pass2Concurrency = pass2Concurrency
        self.systemInstruction = systemInstruction
        self.tools = tools
    }

    public enum ValidationError: Error, Sendable, Equatable, CustomStringConvertible {
        case fpsOutOfRange(Double)
        case invalidConcurrency(Int)
        case invalidThinking(model: String, thinking: ThinkingConfig)

        public var description: String {
            switch self {
            case .fpsOutOfRange(let v): "fps must be greater than 0 and at most 24 (got \(v))"
            case .invalidConcurrency(let v): "pass 2 concurrency must be at least 1 (got \(v))"
            case .invalidThinking(let m, let t): "thinking setting \(t) is not valid for model \(m)"
            }
        }
    }

    public func validate() throws {
        guard fps.isFinite, fps > 0, fps <= 24 else { throw ValidationError.fpsOutOfRange(fps) }
        guard pass2Concurrency >= 1 else { throw ValidationError.invalidConcurrency(pass2Concurrency) }
        for t in [pass1Thinking, pass2Thinking] {
            try Self.validate(thinking: t, modelID: modelID)
        }
    }

    private static func validate(thinking: ThinkingConfig, modelID: String) throws {
        let ok: Bool
        switch (ModelFamily(modelID: modelID), thinking) {
        case (_, .unset): ok = true
        case (.gemini4, .level(let l)): ok = l != .minimal
        case (.gemini4, .budget): ok = false
        case (.gemini3, .level(let l)): ok = l != .xhigh
        case (.gemini3, .budget): ok = false
        case (.gemini25, .level): ok = false
        case (.gemini25, .budget): ok = true
        case (.unknown, _): ok = true
        }
        if !ok { throw ValidationError.invalidThinking(model: modelID, thinking: thinking) }
    }
}
