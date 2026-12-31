/// Runs one background refresh and reports its outcome exactly once, either when
/// the operation ends or when the system says time is up.
@MainActor
final class BackgroundRefreshRun {
    private var complete: (@MainActor (Bool) -> Void)?
    private var work: Task<Void, Never>?

    init(operation: @escaping @MainActor () async -> Bool, complete: @escaping @MainActor (Bool) -> Void) {
        self.complete = complete
        work = Task { await finish(operation()) }
    }

    /// Reports failure at once: a cancelled operation may take longer to return
    /// than the system allows. Safe to call from any queue.
    nonisolated func expire() {
        Task { @MainActor in
            work?.cancel()
            finish(false)
        }
    }

    /// Waits for the operation itself to return.
    func finished() async {
        await work?.value
    }

    private func finish(_ success: Bool) {
        complete?(success)
        complete = nil
    }
}
