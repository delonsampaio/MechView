import Foundation

enum MediaError: Error, Equatable {
    case noVideoTrack
    case unreadableDuration
    case exportSessionUnavailable
    case orientationNotUpright(expected: CGSize, actual: CGSize)
    case jpegEncodingFailed
}
