import Foundation
import MechViewKit
import Observation

/// Gives a report screen its `VINScanViewModel`, built from the run's ORIGINAL video (`RunFile.original`, never
/// `compressed.mp4`) and duration, which come from the run's state in the store.
///
/// A failed state read does not leave the model without video for good: the model is still built (photo and
/// camera scans work without a video), and the next `resolve()` (the report's `.task` running again, or the
/// sheet being opened) reads the state again and rebuilds the model once it succeeds. A model that is busy, shows
/// candidates or holds a verify note is never replaced.
@MainActor @Observable
final class RunScanSource {
    private(set) var scan: VINScanViewModel?
    /// The state was read, so the video info in `scan` is final.
    private(set) var isResolved = false

    @ObservationIgnored private let runID: UUID
    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let makeScanModel: @MainActor (URL?, Double?) -> VINScanViewModel
    /// A read in flight, so two callers do not read twice at once.
    @ObservationIgnored private var resolving = false

    init(
        runID: UUID, store: any InspectionStore,
        makeScanModel: @escaping @MainActor (URL?, Double?) -> VINScanViewModel
    ) {
        self.runID = runID
        self.store = store
        self.makeScanModel = makeScanModel
    }

    func resolve() async {
        guard !isResolved, !resolving else { return }
        resolving = true
        defer { resolving = false }
        let state = try? await store.state(for: runID)
        if let state {
            // Only an untouched model is replaced: never one that is busy, shows candidates, or holds a verify note
            // (an unchecked VIN may still be in the field). It is rebuilt on a later resolve once it is clear.
            if let scan, scan.isBusy || !scan.candidates.isEmpty || scan.verifyNote != nil { return }
            scan = makeScanModel(store.url(for: .original(state.originalFileName), run: runID), state.durationSeconds)
            isResolved = true
        } else if scan == nil {
            scan = makeScanModel(nil, nil)
        }
    }
}
