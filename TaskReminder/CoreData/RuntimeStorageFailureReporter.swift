import Foundation

/// Bridges runtime persistence failures into the existing passive Dashboard health surface.
/// Reporting is asynchronous so legacy stores that are not actor-annotated can still fail safely
/// without presenting alerts or crossing MainActor synchronously.
enum RuntimeStorageFailureReporter {
    static func report(_ error: Error) {
        let message = "Local changes could not be saved: \(error.localizedDescription)"
        Task { @MainActor in
            let health = AppHealthState.shared
            health.setStorage(
                .degraded(message: message, lastSuccess: health.storage.lastSuccess)
            )
        }
    }
}
