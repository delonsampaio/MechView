import Testing
import Foundation
@testable import MechViewKit

struct UploadPolicyTests {
    private let uploadedAt = Date(timeIntervalSince1970: 1_000_000)

    private func record() -> UploadRecord {
        UploadRecord(
            name: "files/abc123",
            uri: "https://generativelanguage.googleapis.com/v1beta/files/abc123",
            mimeType: "video/mp4",
            uploadedAt: uploadedAt,
            isActive: true
        )
    }

    @Test func staleAfterIs47Hours() {
        #expect(UploadPolicy.staleAfter == 47 * 3600)
    }

    @Test func uploadPolicy() {
        let r = record()
        let fresh = uploadedAt.addingTimeInterval(46 * 3600 + 59 * 60)
        let stale = uploadedAt.addingTimeInterval(47 * 3600 + 1)
        #expect(UploadPolicy.isFresh(r, now: fresh))
        #expect(!UploadPolicy.isFresh(r, now: stale))
        #expect(UploadPolicy.isFresh(r, now: uploadedAt))
    }
}
