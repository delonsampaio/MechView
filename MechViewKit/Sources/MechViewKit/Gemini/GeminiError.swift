import Foundation

/// Errors from the Gemini client. Descriptions are written for people and
/// never contain the API key (the client never sees it after authorizing).
public enum GeminiError: Error, Equatable, LocalizedError {
    case missingKey
    case unauthorized
    case quotaExhausted
    case http(Int, String)
    case fileFailed(String)
    /// A 403 or 404 the client recognised as being about the uploaded file (gone, or owned by
    /// another key), not about the key or the model. The service drops its upload record on this.
    case fileUnavailable(Int, String)
    case malformedResponse
    case timedOut
    /// Gemini answered but gave no usable text: the prompt was blocked (`promptFeedback.blockReason`)
    /// or generation stopped early (`finishReason` other than STOP). Carries the reason code only.
    case blocked(String)

    public var errorDescription: String? {
        switch self {
        case .missingKey:
            return "No Gemini API key is set. Add one in Secrets.xcconfig and rebuild."
        case .unauthorized:
            return "Gemini rejected the API key (HTTP 401/403). Check that the key is valid and has access."
        case .quotaExhausted:
            return "Gemini quota is exhausted (HTTP 429 after retries). Wait a while or check the project's rate limits in AI Studio."
        case .http(let status, let message):
            return message.isEmpty
                ? "Gemini returned HTTP \(status)."
                : "Gemini returned HTTP \(status): \(message)"
        case .fileUnavailable(let status, let message):
            return message.isEmpty
                ? "Gemini returned HTTP \(status)."
                : "Gemini returned HTTP \(status): \(message)"
        case .fileFailed(let detail):
            return "Gemini could not process the uploaded video (\(detail))."
        case .malformedResponse:
            return "Gemini sent a response the app could not understand."
        case .timedOut:
            return "The request to Gemini timed out."
        case .blocked(let reason):
            return reason == "MAX_TOKENS"
                ? "Gemini ran out of output room before it finished (MAX_TOKENS). Try a lower thinking level."
                : "Gemini did not return an answer (\(reason)). Try again, or adjust the video or prompt."
        }
    }
}
