import Dispatch

/// Runs work that waits (a process, the answer of an app) and hands over its result. Not in a plain `Task`: Swift has one
/// thread per core for all of them, and a few that wait stop the rest.
func blocking<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: work()) }
    }
}
