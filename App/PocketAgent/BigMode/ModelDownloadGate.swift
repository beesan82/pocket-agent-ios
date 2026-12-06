import Foundation

/// Shared record of which model stores are downloading (ADR-055). The big-mode
/// set (20 GB) must not download alongside the MLX or PLaMo models, and they
/// must not start while it runs. Each store checks the others here before
/// starting, and marks its own download from start until its task has ended.
@MainActor
final class ModelDownloadGate {
    enum Kind: Hashable, Sendable {
        case mlx
        case plamo
        case big
    }

    static let shared = ModelDownloadGate()

    private var active: Set<Kind> = []

    init() {}

    func isActive(_ kind: Kind) -> Bool {
        active.contains(kind)
    }

    func begin(_ kind: Kind) {
        active.insert(kind)
    }

    func end(_ kind: Kind) {
        active.remove(kind)
    }
}
