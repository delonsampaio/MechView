import Testing
import Foundation
@testable import MechViewKit

struct SupportTests {
    @Test func secretsLoaderRejectsBadValues() {
        let bad: [[String: Any]] = [
            [:],
            ["GEMINI_API_KEY": ""],
            ["GEMINI_API_KEY": "  \n\t "],
            ["GEMINI_API_KEY": "YOUR_KEY_HERE"],
            ["GEMINI_API_KEY": " YOUR_KEY_HERE "],
            ["GEMINI_API_KEY": "$(GEMINI_API_KEY)"],
            ["GEMINI_API_KEY": 42],
        ]
        for info in bad {
            #expect(throws: GeminiError.missingKey) { try SecretsLoader.apiKey(from: info) }
        }
    }

    @Test func secretsLoaderReturnsTrimmedKey() throws {
        #expect(try SecretsLoader.apiKey(from: ["GEMINI_API_KEY": "  AIzaSyExample \n"]) == "AIzaSyExample")
    }

    @Test func redactorMasksKeyEverywhere() throws {
        let headers = Redactor.redact(headers: [
            "x-goog-api-key": "secret1",
            "X-Goog-Api-Key": "secret2",
            "Content-Type": "application/json",
        ])
        #expect(headers["x-goog-api-key"] == "***")
        #expect(headers["X-Goog-Api-Key"] == "***")
        #expect(headers["Content-Type"] == "application/json")

        let url = try #require(URL(string: "https://example.com/v1beta/files/a?key=abc&alt=json"))
        let masked = Redactor.redact(url: url)
        let comps = try #require(URLComponents(url: masked, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["key"] == "***")
        #expect(items["alt"] == "json")
        #expect(masked.path == "/v1beta/files/a")
        #expect(!masked.absoluteString.contains("abc"))
    }

    @Test func redactorMasksKeyQueryNameCaseInsensitively() throws {
        for name in ["Key", "KEY", "kEy"] {
            let url = try #require(URL(string: "https://example.com/a?\(name)=abc&alt=json"))
            let masked = Redactor.redact(url: url)
            #expect(!masked.absoluteString.contains("abc"), "\(name)")
            #expect(masked.absoluteString.contains("alt=json"))
        }
    }

    @Test func redactorMasksKeysInFreeText() {
        let key = "AIzaSyA-bcdefghijklmnopqrstuvwxyz012345"
        let samples = [
            "GET https://x.test/a?key=\(key)&alt=json failed",
            "bare \(key) in text",
            "x-goog-api-key: \(key)",
            #"{"x-goog-api-key":"\#(key)"}"#,
            "Authorization: Bearer abc.def-123",
        ]
        for sample in samples {
            let masked = Redactor.redact(text: sample)
            #expect(!masked.contains(key), "\(sample)")
            #expect(!masked.contains("abc.def-123"), "\(sample)")
            #expect(masked.contains("***"), "\(sample)")
        }
        #expect(Redactor.redact(text: "key=abc&alt=json") == "key=***&alt=json")
        #expect(Redactor.redact(text: "nothing secret here, 500 mm") == "nothing secret here, 500 mm")
    }

    @Test func redactorMasksApiKeyParameters() throws {
        let secret = "s3cr3t-value-123"
        let samples = [
            "GET /v1/files?api_key=\(secret)&alt=json",
            "https://x.test/a?alt=json&API_KEY=\(secret)",
            "https://x.test/a?apikey=\(secret)",
            "api-key=\(secret)",
            #"{"api_key": "\#(secret)", "other": 1}"#,
            "api_key: \(secret)",
        ]
        for sample in samples {
            let masked = Redactor.redact(text: sample)
            #expect(!masked.contains(secret), "\(sample)")
            #expect(masked.contains("***"), "\(sample)")
        }
        #expect(Redactor.redact(text: "api_key=abc&alt=json") == "api_key=***&alt=json")
        #expect(Redactor.redact(text: #"{"api_key": "abc", "n": 1}"#) == #"{"api_key": "***", "n": 1}"#)
        // Prose about keys is left alone.
        #expect(Redactor.redact(text: "API key not valid. Please pass a valid API key.")
                == "API key not valid. Please pass a valid API key.")

        let url = try #require(URL(string: "https://x.test/a?api_key=\(secret)&alt=json"))
        let masked = Redactor.redact(url: url)
        #expect(!masked.absoluteString.contains(secret))
        #expect(masked.absoluteString.contains("alt=json"))
    }

    @Test func redactorLeavesKeylessURLsAlone() throws {
        let url = try #require(URL(string: "https://example.com/a?alt=json"))
        #expect(Redactor.redact(url: url) == url)
        let plain = try #require(URL(string: "https://example.com/a"))
        #expect(Redactor.redact(url: plain) == plain)
    }

    @Test func redactorMasksTheLoadedKeyWhateverItLooksLike() {
        let key = "not-a-google-shaped-key-9d8c7b6a"
        let text = "Request to https://x.test failed: token \(key) rejected; again \(key)."
        let masked = Redactor.redact(text: text, secrets: [key])
        #expect(!masked.contains(key))
        #expect(masked == "Request to https://x.test failed: token *** rejected; again ***.")
        // The pattern rules still apply, and empty secrets do nothing (an empty needle would match everywhere).
        #expect(Redactor.redact(text: "key=abc", secrets: ["", "  "]) == "key=***")
        #expect(Redactor.redact(text: "plain text", secrets: [""]) == "plain text")
    }
}
