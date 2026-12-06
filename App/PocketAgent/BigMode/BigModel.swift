import Foundation

/// The big-mode streaming-MoE model set, pinned to one revision and one profile
/// of its `moved-store.json` (ADR-055).
struct BigModel: Sendable, Equatable {
    let repoID: String
    let revision: String
    /// Key under `profiles` in `moved-store.json`; only that profile's parts are fetched.
    let profileName: String
    /// Sum of the profile's part sizes (used for the free-space rule).
    let totalBytes: Int64
    let displayName: String
    let license: String

    static let phoneSmall = BigModel(
        repoID: "jalenluorion/Qwen3.6-35B-A3B-prefetchable-store",
        revision: "acfd3ab70092e5479842714a9c74934f4c0919bd",
        profileName: "phone-small",
        totalBytes: 20_352_447_020,
        displayName: "Qwen3.6-35B-A3B（大物モード、phone-small）",
        license: "Apache-2.0")
}
