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

    @Test func redactorLeavesKeylessURLsAlone() throws {
        let url = try #require(URL(string: "https://example.com/a?alt=json"))
        #expect(Redactor.redact(url: url) == url)
        let plain = try #require(URL(string: "https://example.com/a"))
        #expect(Redactor.redact(url: plain) == plain)
    }
}
