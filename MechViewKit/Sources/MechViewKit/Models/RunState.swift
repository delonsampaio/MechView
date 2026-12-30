import Foundation

/// Where a run stands in the pipeline (SPEC section 5.2). Frames are extracted
/// lazily inside Pass 2, so there is no `framesExtracted` stage.
public enum RunStage: String, Codable, Sendable {
    case saved, compressed, uploading, uploaded, pass1Done, pass2Done, rendered, failed
}

/// The Files API upload for a run, recorded in `state.json` as soon as the
/// upload finalizes so a crash mid-poll resumes polling instead of re-uploading.
public struct UploadRecord: Codable, Sendable, Equatable {
    public var name: String
    public var uri: String
    public var mimeType: String
    public var uploadedAt: Date
    public var isActive: Bool

    public init(name: String, uri: String, mimeType: String, uploadedAt: Date, isActive: Bool) {
        self.name = name
        self.uri = uri
        self.mimeType = mimeType
        self.uploadedAt = uploadedAt
        self.isActive = isActive
    }
}

/// The single source of truth for one run, stored as `state.json`.
public struct RunState: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var id: UUID
    public var createdAt: Date
    public var originalFileName: String
    public var durationSeconds: Double?
    public var stage: RunStage
    public var upload: UploadRecord?
    public var revision: Int
    public var failedStage: RunStage?
    public var failureMessage: String?
    /// Summary fields for the Home list.
    public var findingCount: Int?
    public var worstSeverity: Severity?
    /// Enterprise scoping (SPEC section 15). Nil means local, single device. Not populated in M1.
    public var scope: InspectionScope?
    /// Business lifecycle, independent of `stage` (which is the pipeline only). Nil means draft. Not stamped or read in M1.
    public var status: InspectionStatus?
    /// Audit timestamp for the lifecycle layer. Not stamped in M1.
    public var updatedAt: Date?
    /// Typed by the mechanic when sharing, for the repair order.
    public var odometer: String?
    /// The mileage heard in the video, offered when sharing until the mechanic accepts or types one.
    public var spokenOdometer: String?
    /// The mileage read off the dashboard, and when it was on screen (for the still in the PDF).
    public var shownOdometer: String?
    public var odometerSeconds: Double?
    /// The mechanic turned the dashboard still off for this report's PDF.
    public var omitsOdometerPhoto: Bool?
    /// The names on this report when it was shared, so a shared phone never relabels it.
    public var shopName: String?
    public var technician: String?

    public init(
        schemaVersion: Int = 1,
        id: UUID,
        createdAt: Date,
        originalFileName: String,
        durationSeconds: Double? = nil,
        stage: RunStage,
        upload: UploadRecord? = nil,
        revision: Int = 0,
        failedStage: RunStage? = nil,
        failureMessage: String? = nil,
        findingCount: Int? = nil,
        worstSeverity: Severity? = nil,
        scope: InspectionScope? = nil,
        status: InspectionStatus? = nil,
        updatedAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.createdAt = createdAt
        self.originalFileName = originalFileName
        self.durationSeconds = durationSeconds
        self.stage = stage
        self.upload = upload
        self.revision = revision
        self.failedStage = failedStage
        self.failureMessage = failureMessage
        self.findingCount = findingCount
        self.worstSeverity = worstSeverity
        self.scope = scope
        self.status = status
        self.updatedAt = updatedAt
    }
}

/// A file inside a run folder. Finding ids are sanitized so a path can never
/// leave the run folder.
public enum RunFile: Sendable, Equatable {
    case original(String)
    case compressed
    case config(Int)
    case pass1(Int)
    /// The redacted log of the Pass 1 generate call (Prompt Playground).
    case pass1Call(Int)
    case frame(Int, String)
    case pass2(Int, String)
    case annotated(Int, String)
    case report(Int)
    /// The mechanic's changes to one revision's report.
    case edits(Int)
    /// A redrawn picture for an edited finding. The name encodes colour and box, so a change
    /// never reuses a stale file.
    case editedAnnotated(Int, String, Severity, [Int], Int?, Bool)
    /// The frame the mechanic picked, named by its time in milliseconds.
    case editedFrame(Int, String, Int)
    /// The vehicle for the whole inspection (VIN, decode, recalls). One per run, not per revision.
    case vehicle

    /// Path relative to the run folder.
    public var relativePath: String {
        switch self {
        case .original(let name): return Self.safeFileName(name)
        case .compressed: return "compressed.mp4"
        case .config(let r): return "r\(r)/config.json"
        case .pass1(let r): return "r\(r)/pass1.json"
        case .pass1Call(let r): return "r\(r)/pass1.call.json"
        case .frame(let r, let id): return "r\(r)/frames/\(Self.safeID(id)).jpg"
        case .pass2(let r, let id): return "r\(r)/pass2/\(Self.safeID(id)).json"
        case .annotated(let r, let id): return "r\(r)/annotated/\(Self.safeID(id)).jpg"
        case .report(let r): return "r\(r)/report.json"
        case .edits(let r): return "r\(r)/edits.json"
        case .editedFrame(let r, let id, let milliseconds):
            return "r\(r)/edits/frames/\(Self.safeID(id))-\(milliseconds).jpg"
        case .editedAnnotated(let r, let id, let severity, let box, let milliseconds, let exact):
            var parts = [severity.rawValue] + box.map(String.init)
            if let milliseconds { parts.append("t\(milliseconds)") }
            if exact { parts.append("exact") }
            let suffix = parts.joined(separator: "-")
            return "r\(r)/edits/annotated/\(Self.safeID(id))-\(suffix).jpg"
        case .vehicle: return "vehicle.json"
        }
    }

    /// Keeps `[A-Za-z0-9_-]`. Anything else is dropped to separators, leading
    /// separators are trimmed, and a changed id gets an `f_` prefix
    /// (`"../evil"` becomes `"f_evil"`). Normal ids (`f1`, `f12`) pass through.
    static func safeID(_ id: String) -> String {
        let allowed: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        let mapped = String(id.map { allowed($0) ? $0 : "_" })
        if mapped == id, !id.isEmpty { return id }
        let trimmed = mapped.drop(while: { $0 == "_" })
        return "f_" + trimmed
    }

    /// A single path component: never empty, `.`, `..`, or containing a separator.
    static func safeFileName(_ name: String) -> String {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" || $0 == ":" }).last.map(String.init) ?? ""
        if last.isEmpty || last == "." || last == ".." { return "original" }
        return last
    }
}
