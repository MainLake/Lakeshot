import Foundation

/// Runs a system call that may never answer and fails with `LakeshotError.captureFailed` after `limit`.
///
/// ScreenCaptureKit can drop its reply when the capture service is busy or restarts, which would leave the
/// app waiting forever. A task group cannot be used here, because it waits for the stuck child too.
public func withDeadline<Value>(
    _ limit: Duration,
    _ operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    let race = DeadlineRace<Value>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            race.start(continuation)
            let work = Task {
                do { race.finish(.success(try await operation())) } catch { race.finish(.failure(error)) }
            }
            let timer = Task {
                try await Task.sleep(for: limit)
                race.finish(.failure(LakeshotError.captureFailed(reason: "macOS did not respond in time. Try again.")))
            }
            race.track(work, timer)
        }.value
    } onCancel: {
        race.finish(.failure(CancellationError()))
    }
}

/// The value is handed over exactly once, from the operation to the caller.
private struct Handoff<Value>: @unchecked Sendable {
    let value: Value
}

/// First result wins; later ones are dropped.
private final class DeadlineRace<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Handoff<Value>, Error>?
    private var result: Result<Value, Error>?
    private var cancelAll: (() -> Void)?

    func start(_ continuation: CheckedContinuation<Handoff<Value>, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
        resumeIfReady()
    }

    func track(_ work: Task<Void, Never>, _ timer: Task<Void, Error>) {
        lock.lock()
        let finished = result != nil
        if !finished { cancelAll = { work.cancel(); timer.cancel() } }
        lock.unlock()
        if finished { work.cancel(); timer.cancel() }
    }

    func finish(_ newResult: Result<Value, Error>) {
        lock.lock()
        guard result == nil else { return lock.unlock() }
        result = newResult
        let cancel = cancelAll
        cancelAll = nil
        lock.unlock()
        cancel?()
        resumeIfReady()
    }

    private func resumeIfReady() {
        lock.lock()
        guard let result, let continuation else { return lock.unlock() }
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result.map(Handoff.init))
    }
}
