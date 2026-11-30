import LiveKit

/// "Họp trực tuyến": sharing the iPhone's own screen. iOS starts this
/// ReplayKit broadcast extension from the system picker; LiveKit's handler
/// forwards the frames to the app (shared App Group socket), which publishes
/// them as the meeting's screen share.
final class SampleHandler: LKSampleHandler, @unchecked Sendable {}
